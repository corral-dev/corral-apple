import Foundation
import Observation

/// Remembered presentation on this Mac. Neither a choice nor an automatic
/// pane presentation is part of the host's shared split layout.
@MainActor
final class MacSessionPresentationPreferences {
    enum Mode: String { case chat, terminal }

    static let newSessionModeKey = "corral.mac.newSessionMode"
    static let promptsCardWidthKey = "corral.mac.promptsCardWidth"
    static let promptsCardHeightKey = "corral.mac.promptsCardHeight"
    static let promptsCardMinWidth: CGFloat = 220
    static let promptsCardMaxWidth: CGFloat = 640
    static let promptsCardMinHeight: CGFloat = 160
    static let promptsCardMaxHeight: CGFloat = 1200

    private let defaults: UserDefaults
    private let writes: Bool
    private let modes: Choices<Mode, String>
    private let prompts: Choices<Bool, Bool>
    private let promptsCardWidthCell: MacSessionChoiceValue<CGFloat>
    private let promptsCardHeightCell: MacSessionChoiceValue<CGFloat>

    init(defaults: UserDefaults = .standard, persists: Bool? = nil, limit: Int = 500) {
        self.defaults = defaults
        let writes = persists ?? Self.writesAllowed
        self.writes = writes
        modes = Choices(defaults: defaults, writes: writes, key: "corral.mac.paneModes", limit: limit,
                        decode: Mode.init(rawValue:), encode: { $0.rawValue })
        prompts = Choices(defaults: defaults, writes: writes, key: "corral.mac.promptsCardOpen", limit: limit,
                          decode: { $0 }, encode: { $0 })
        promptsCardWidthCell = MacSessionChoiceValue(
            Self.loadSize(defaults, key: Self.promptsCardWidthKey, min: Self.promptsCardMinWidth, max: Self.promptsCardMaxWidth)
        )
        promptsCardHeightCell = MacSessionChoiceValue(
            Self.loadSize(defaults, key: Self.promptsCardHeightKey, min: Self.promptsCardMinHeight, max: Self.promptsCardMaxHeight)
        )
    }

    private static var writesAllowed: Bool {
        #if DEBUG
        // Debug and Release share a defaults domain. Inspection must not
        // overwrite choices made by the person in the installed app.
        let process = ProcessInfo.processInfo
        return !process.arguments.contains { $0.hasPrefix("-CorralInspect") }
            && !process.environment.keys.contains { $0.hasPrefix("CORRAL_INSPECTION_") }
        #else
        true
        #endif
    }

    var defaultMode: Mode {
        defaults.string(forKey: Self.newSessionModeKey).flatMap(Mode.init(rawValue:)) ?? .chat
    }

    var promptsCardWidth: CGFloat? { promptsCardWidthCell.value }
    var promptsCardHeight: CGFloat? { promptsCardHeightCell.value }

    func setPromptsCardWidth(_ width: CGFloat?) {
        let clamped = width.flatMap { Self.clampSize($0, min: Self.promptsCardMinWidth, max: Self.promptsCardMaxWidth) }
        guard promptsCardWidthCell.value != clamped else { return }
        promptsCardWidthCell.value = clamped
        guard writes else { return }
        if let clamped {
            defaults.set(Double(clamped), forKey: Self.promptsCardWidthKey)
        } else {
            defaults.removeObject(forKey: Self.promptsCardWidthKey)
        }
    }

    func setPromptsCardHeight(_ height: CGFloat?) {
        let clamped = height.flatMap { Self.clampSize($0, min: Self.promptsCardMinHeight, max: Self.promptsCardMaxHeight) }
        guard promptsCardHeightCell.value != clamped else { return }
        promptsCardHeightCell.value = clamped
        guard writes else { return }
        if let clamped {
            defaults.set(Double(clamped), forKey: Self.promptsCardHeightKey)
        } else {
            defaults.removeObject(forKey: Self.promptsCardHeightKey)
        }
    }

    private static func loadSize(_ defaults: UserDefaults, key: String, min minValue: CGFloat, max maxValue: CGFloat) -> CGFloat? {
        guard let object = defaults.object(forKey: key) else { return nil }
        let raw: Double?
        if let number = object as? NSNumber {
            raw = number.doubleValue
        } else if let text = object as? String {
            raw = Double(text)
        } else {
            raw = nil
        }
        guard let raw else { return nil }
        return clampSize(CGFloat(raw), min: minValue, max: maxValue)
    }

    private static func clampSize(_ value: CGFloat, min minValue: CGFloat, max maxValue: CGFloat) -> CGFloat? {
        guard value.isFinite else { return nil }
        return Swift.min(Swift.max(value.rounded(), minValue), maxValue)
    }

    func mode(for key: String, host: String?) -> Mode? { modes.value(for: Self.prefix(host) + key) }
    func promptsOpen(for key: String, host: String?) -> Bool? { prompts.value(for: Self.prefix(host) + key) }

    func setMode(_ mode: Mode, for key: String, host: String?) { modes.set(mode, for: key, prefix: Self.prefix(host)) }
    func setPromptsOpen(_ open: Bool, for key: String, host: String?) { prompts.set(open, for: key, prefix: Self.prefix(host)) }

    func promote(_ old: String, to canonical: String, host: String?) {
        let prefix = Self.prefix(host)
        modes.rekey(prefix: prefix, pairs: [(old, canonical)])
        prompts.rekey(prefix: prefix, pairs: [(old, canonical)])
    }

    /// A cached list can already know the alias before the first layout pass,
    /// without ever delivering the promotion event to this window.
    func reconcileAliases(host: String?, resolve: (String) -> String) {
        let prefix = Self.prefix(host)
        modes.reconcileAliases(prefix: prefix, resolve: resolve)
        prompts.reconcileAliases(prefix: prefix, resolve: resolve)
    }

    /// Readers for the old host leave with its panes. Keep saved choices, but
    /// release the observation cells browsed there that never saved a choice.
    func discardEmptyEntries() {
        modes.discardEmptyEntries()
        prompts.discardEmptyEntries()
    }

    private static func prefix(_ host: String?) -> String { "\(host ?? ""):" }

    #if DEBUG
    func promptsSnapshot() -> [String: Bool] { prompts.snapshot() }
    func restorePrompts(_ snapshot: [String: Bool]) { prompts.restore(snapshot) }
    #endif

    /// One typed value per observed session and field. Changing or evicting a
    /// value notifies its readers without a global dictionary/revision update.
    /// Persisted entries stay as raw value dictionaries until a session is
    /// actually observed, avoiding ~1,000 eager `@Observable` allocations at launch.
    private final class Choices<Value: Equatable, Stored> {
        private typealias Entry = MacSessionChoiceValue<Value>
        private var storedValues: [String: Value]
        private var entries: [String: Entry] = [:]
        private var order: [String]
        private let defaults: UserDefaults
        private let writes: Bool
        private let key: String
        private let limit: Int
        private let encode: (Value) -> Stored

        init(defaults: UserDefaults, writes: Bool, key: String, limit: Int,
             decode: (Stored) -> Value?, encode: @escaping (Value) -> Stored) {
            self.defaults = defaults
            self.writes = writes
            self.key = key
            self.limit = max(limit, 0)
            self.encode = encode
            let loaded: [String: Value] = (defaults.dictionary(forKey: key) ?? [:]).compactMapValues {
                ($0 as? Stored).flatMap(decode)
            }
            storedValues = loaded
            let stored = defaults.stringArray(forKey: key + "Order") ?? []
            var seen: Set<String> = []
            seen.reserveCapacity(loaded.count)
            let recorded = stored.filter { loaded[$0] != nil && seen.insert($0).inserted }
            if seen.count == loaded.count {
                order = recorded
            } else {
                order = loaded.keys.filter { !seen.contains($0) }.sorted() + recorded
            }
        }

        func value(for key: String) -> Value? { entry(key).value }

        func set(_ value: Value, for session: String, prefix: String) {
            let key = prefix + session
            let current = entry(key)
            guard current.value != value else { return }
            current.value = value
            storedValues[key] = value
            order.removeAll { $0 == key }
            order.append(key)
            if order.count > limit {
                let oldestFirst = order.filter { !$0.hasPrefix(prefix) } + order.filter { $0.hasPrefix(prefix) }
                let victims = Set(oldestFirst.prefix(order.count - limit))
                for key in victims {
                    storedValues.removeValue(forKey: key)
                    entries[key]?.value = nil
                }
                order.removeAll { victims.contains($0) }
            }
            persist()
        }

        func reconcileAliases(prefix: String, resolve: (String) -> String) {
            // More recently chosen aliases win when no canonical choice exists.
            let pairs = order.reversed().compactMap { key -> (String, String)? in
                guard key.hasPrefix(prefix) else { return nil }
                let session = String(key.dropFirst(prefix.count))
                let canonical = resolve(session)
                return canonical == session ? nil : (session, canonical)
            }
            rekey(prefix: prefix, pairs: pairs)
        }

        func rekey(prefix: String, pairs: [(String, String)]) {
            var changed = false
            for (old, canonical) in pairs where old != canonical {
                let source = prefix + old, target = prefix + canonical
                guard let value = storedValues[source] else { continue }
                if storedValues[target] == nil {
                    storedValues[target] = value
                    entries[target]?.value = value
                    if let index = order.firstIndex(of: source) { order[index] = target }
                }
                storedValues.removeValue(forKey: source)
                entries[source]?.value = nil
                order.removeAll { $0 == source }
                changed = true
            }
            if changed { persist() }
        }

        func discardEmptyEntries() {
            guard !entries.isEmpty else { return }
            entries = entries.filter { $0.value.value != nil }
        }

        func snapshot() -> [String: Value] { storedValues }

        #if DEBUG
        func restore(_ snapshot: [String: Value]) {
            let allKeys = Set(storedValues.keys).union(entries.keys).union(snapshot.keys)
            storedValues = snapshot
            for key in allKeys {
                if let cell = entries[key], cell.value != snapshot[key] {
                    cell.value = snapshot[key]
                }
            }
            order.removeAll { snapshot[$0] == nil }
            let ordered = Set(order)
            order = snapshot.keys.filter { !ordered.contains($0) }.sorted() + order
        }
        #endif

        private func entry(_ key: String) -> Entry {
            if let cell = entries[key] { return cell }
            let cell = Entry(storedValues[key])
            entries[key] = cell
            return cell
        }

        private func persist() {
            guard writes else { return }
            defaults.set(storedValues.mapValues(encode), forKey: key)
            defaults.set(order, forKey: key + "Order")
        }
    }
}

@MainActor @Observable
private final class MacSessionChoiceValue<Value> {
    var value: Value?
    init(_ value: Value?) { self.value = value }
}
