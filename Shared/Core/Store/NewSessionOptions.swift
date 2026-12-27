import Foundation
import Observation

nonisolated struct ProjectEntry: Codable, Identifiable, Sendable {
    let path: String
    let name: String?
    var id: String { path }

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return path.isEmpty ? "—" : (path as NSString).lastPathComponent
    }

    /// A folder chosen through this Mac's native panel is not in the host
    /// catalog; keep it beside the catalog until the host records it.
    static func catalog(_ projects: [ProjectEntry], including custom: ProjectEntry?) -> [ProjectEntry] {
        guard let custom, !custom.path.isEmpty,
              !projects.contains(where: { $0.path == custom.path }) else { return projects }
        return [custom] + projects
    }

    /// New Session project search: case-insensitive on the shown name or the path.
    static func matching(_ projects: [ProjectEntry], query: String) -> [ProjectEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return projects }
        return projects.filter {
            $0.displayName.localizedCaseInsensitiveContains(needle)
                || $0.path.localizedCaseInsensitiveContains(needle)
        }
    }
}

nonisolated struct RuntimeEntry: Codable, Identifiable, Sendable, Equatable {
    let id: String
    let name: String?
    var available: Bool? = nil
    var baseRuntime: String? = nil
    var model: String? = nil
    var effort: String? = nil
    var extraArgs: [String]? = nil
    var custom: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case available
        case baseRuntime = "base_runtime"
        case model
        case effort
        case extraArgs = "extra_args"
        case custom
    }

    var isUsable: Bool { available != false }
    var isCustom: Bool { custom == true }
    var effectiveBaseRuntimeID: String {
        if let base = baseRuntime?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            return base.lowercased()
        }
        return id.lowercased()
    }
    static func builtinDisplayName(_ id: String?) -> String {
        let raw = (id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw.lowercased() {
        case "antigravity": return "Antigravity"
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "cursor": return "Cursor"
        case "kimi": return "Kimi"
        case "opencode": return "OpenCode"
        case "pi": return "Pi"
        case "": return ""
        default: return raw
        }
    }

    var displayName: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return Self.builtinDisplayName(id)
    }
    var modelSummary: String? {
        guard let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else {
            return nil
        }
        let baseName = Self.builtinDisplayName(effectiveBaseRuntimeID)
        let prefix = baseName.isEmpty ? effectiveBaseRuntimeID : baseName
        if let eff = effort?.trimmingCharacters(in: .whitespacesAndNewlines), !eff.isEmpty {
            return "\(prefix) · \(model) (\(eff))"
        }
        return "\(prefix) · \(model)"
    }
    /// Corral 产品侧活跃运行时 allowlist；dormant 兼容（如 kimi）保留于服务端但不在手机 UI 中出现。
    static let activeIDs: Set<String> = ["claude", "codex", "opencode", "cursor", "pi", "antigravity"]
    /// Catalog membership stays a strict allowlist: unknown ids must never be
    /// listed, auto-selected, or creatable in new-session/handoff pickers.
    var isActive: Bool {
        if isCustom {
            return Self.activeIDs.contains(effectiveBaseRuntimeID)
        }
        return Self.activeIDs.contains(id.lowercased())
    }
    var isInstalled: Bool { isActive && isUsable }
}

/// Phone-wide session-history visibility. Known dormant identities keep stored
/// history but must not appear in any list, search hit, cache snapshot, or
/// routable detail. Either signal hides: a dormant runtime, or a dormant
/// canonical key prefix (runtime is optional in wire/history shapes, so a kimi
/// identity key with missing metadata still hides). Anything else — the five
/// active assistants, unknown future ids, or a missing/empty runtime on a
/// non-dormant key — stays visible (unknown-compatibility fallback).
/// Client-side isolation registry for Coco personal-agent sessions so they never
/// appear in Corral's coding-session sidebar, Smart groups, quick filters, or search
/// — even when connected to an older daemon that does not yet filter `scope: "coco"`.
nonisolated enum CocoSessionIsolation {
    private static let defaultsKey = "corral.coco.isolatedSessionKeys"
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cachedKeys: Set<String>? = nil

    private static func loadLocked() -> Set<String> {
        if let cached = cachedKeys { return cached }
        var set = Set(UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [])
        // Include any per-host saved Coco session key for backward compatibility.
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() {
            if k.hasPrefix("corral.coco.sessionKey."), let sk = v as? String, !sk.isEmpty {
                set.insert(sk)
            }
        }
        cachedKeys = set
        return set
    }

    static func register(sessionKey: String) {
        let trimmed = sessionKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        var set = loadLocked()
        let inserted = set.insert(trimmed).inserted
        cachedKeys = set
        let snapshot = Array(set)
        lock.unlock()
        if inserted {
            UserDefaults.standard.set(snapshot, forKey: defaultsKey)
        }
    }

    private static let cocoLongMarker: [UInt8] = Array("/.local/state/corral/coco".utf8)
    private static let cocoShortMarker: [UInt8] = Array("/.corral/coco".utf8)

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// Zero-allocation UTF-8 segment scan matching `/.local/state/corral/coco`
    /// or `/.corral/coco` at the end of the path or followed by `/`.
    private static func matchesCocoMarker(_ bytes: UnsafeBufferPointer<UInt8>, marker: [UInt8]) -> Bool {
        let mLen = marker.count
        let n = bytes.count
        guard n >= mLen else { return false }
        let lastStart = n - mLen
        var i = 0
        while i <= lastStart {
            if bytes[i] == 0x2F { // '/'
                var matched = true
                for j in 1..<mLen where bytes[i + j] != marker[j] {
                    matched = false
                    break
                }
                if matched {
                    let after = i + mLen
                    if after == n || bytes[after] == 0x2F {
                        return true
                    }
                }
            }
            i += 1
        }
        return false
    }

    private static func isCocoUTF8(_ raw: String) -> Bool {
        var copy = raw
        if let matched = copy.withUTF8({ bytes -> Bool? in
            var start = 0
            var end = bytes.count
            while start < end && isASCIIWhitespace(bytes[start]) { start += 1 }
            while end > start && isASCIIWhitespace(bytes[end - 1]) { end -= 1 }
            guard start < end else { return false }
            // Defer to Foundation trimming only for non-ASCII leading/trailing bytes.
            if bytes[start] >= 0x80 || bytes[end - 1] >= 0x80 {
                return nil
            }
            while end - start > 1 && bytes[end - 1] == 0x2F { end -= 1 }
            let slice = UnsafeBufferPointer(rebasing: bytes[start..<end])
            return matchesCocoMarker(slice, marker: cocoLongMarker)
                || matchesCocoMarker(slice, marker: cocoShortMarker)
        }) {
            return matched
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var fallback = trimmed
        return fallback.withUTF8 { bytes -> Bool in
            var end = bytes.count
            while end > 1 && bytes[end - 1] == 0x2F { end -= 1 }
            let slice = UnsafeBufferPointer(rebasing: bytes[0..<end])
            return matchesCocoMarker(slice, marker: cocoLongMarker)
                || matchesCocoMarker(slice, marker: cocoShortMarker)
        }
    }

    static func isCocoCwd(_ cwd: String?) -> Bool {
        guard let raw = cwd, !raw.isEmpty else { return false }
        return isCocoUTF8(raw)
    }

    static func isIsolated(key: String, cwd: String? = nil, scope: String? = nil) -> Bool {
        if key.lowercased().hasPrefix("coco:") {
            return true
        }
        if let scope, scope.caseInsensitiveCompare("coco") == .orderedSame {
            return true
        }
        if isCocoCwd(cwd) {
            return true
        }
        guard !key.isEmpty else { return false }
        lock.lock()
        let set = loadLocked()
        lock.unlock()
        return set.contains(key)
    }

    static func isIsolated(_ session: SessionSummary) -> Bool {
        isIsolated(key: session.key, cwd: session.cwd, scope: session.scope)
    }
}

nonisolated enum ActiveRuntimeVisibility {
    /// Dormant ids per the root AGENTS 运行时支持 policy (compat preserved,
    /// no maintenance, no UI entrypoint).
    static let dormantIDs: Set<String> = ["kimi"]
    static func isDormant(runtime: String?, key: String?) -> Bool {
        if let runtime, !runtime.isEmpty, dormantIDs.contains(runtime.lowercased()) {
            return true
        }
        if let key,
           let prefix = key.split(separator: ":", maxSplits: 1).first,
           dormantIDs.contains(prefix.lowercased()) {
            return true
        }
        return false
    }
    static func isListVisible(_ session: SessionSummary) -> Bool {
        !isDormant(runtime: session.runtime, key: session.key)
            && !CocoSessionIsolation.isIsolated(session)
    }

    static func isListVisible(_ session: SessionSummary, installedIDs: Set<String>?) -> Bool {
        guard !CocoSessionIsolation.isIsolated(session) else { return false }
        return isListVisible(runtime: session.runtime, key: session.key, installedIDs: installedIDs)
    }

    static func isListVisible(runtime: String?, key: String, installedIDs: Set<String>?) -> Bool {
        guard !isDormant(runtime: runtime, key: key) else { return false }
        guard !CocoSessionIsolation.isIsolated(key: key) else { return false }
        guard let installedIDs else { return true }
        let prefix = key.split(separator: ":", maxSplits: 1).first.map(String.init)
        let value = runtime.flatMap { $0.isEmpty ? nil : $0 } ?? prefix
        guard let id = value?.lowercased() else { return false }
        return id == "shell" || installedIDs.contains(id)
    }
}

/// Owns catalog readiness separately from creation and its errors.
@MainActor @Observable
final class NewSessionOptions {
    private(set) var runtimes: [RuntimeEntry] = []
    private(set) var projects: [ProjectEntry] = []
    private(set) var isLoading = false
    private(set) var isReady = false
    private(set) var errorMessage: String?
    var selectedRuntime = ""
    var selectedProject = ""

    var canCreate: Bool {
        isReady && !isLoading
            && runtimes.contains { $0.id == selectedRuntime && $0.isUsable }
            && projects.contains { $0.path == selectedProject }
    }

    func load(call: (String) async throws -> Any) async {
        guard !isLoading else { return }
        isLoading = true
        isReady = false
        errorMessage = nil
        defer { isLoading = false }
        do {
            let runtimeData = try await call(WireProtocol.mRuntimesList)
            guard let items = (runtimeData as? [String: Any])?["runtimes"] as? [[String: Any]] else {
                throw InvalidResponse()
            }
            runtimes = items.compactMap { item in
                guard let entry = try? RemoteJSONDecoder.decode(RuntimeEntry.self, from: item),
                      !entry.id.isEmpty,
                      entry.isInstalled else { return nil }
                return entry
            }
            if !runtimes.contains(where: { $0.id == selectedRuntime && $0.isUsable }) {
                selectedRuntime = runtimes.first(where: \.isUsable)?.id ?? ""
            }
            let projectData = try await call(WireProtocol.mProjectsList)
            guard let items = (projectData as? [String: Any])?["projects"] as? [[String: Any]] else {
                throw InvalidResponse()
            }
            let decoded: [ProjectEntry] = items.compactMap { item in
                // Empty is an explicit no-project choice; a missing path is malformed.
                guard let path = (item["path"] as? String) ?? (item["cwd"] as? String) else { return nil }
                return ProjectEntry(path: path, name: (item["name"] as? String) ?? (item["label"] as? String))
            }
            guard !decoded.isEmpty else { throw InvalidResponse() }
            let hadSelection = projects.contains { $0.path == selectedProject }
            projects = decoded
            if !hadSelection || !projects.contains(where: { $0.path == selectedProject }) {
                selectedProject = projects.first(where: { !$0.path.isEmpty })?.path ?? projects[0].path
            }
            isReady = true
        } catch is CancellationError {
            // Dismissing the sheet cancels loading; reopening starts a fresh attempt.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    #if DEBUG
    func seedForInspection(
        runtimes: [RuntimeEntry],
        projects: [ProjectEntry],
        selectedRuntime: String,
        selectedProject: String
    ) {
        self.runtimes = runtimes
        self.projects = projects
        self.selectedRuntime = selectedRuntime
        self.selectedProject = selectedProject
        self.isLoading = false
        self.errorMessage = nil
        self.isReady = true
    }
    #endif

    func reloadRuntimes(selecting preferredID: String? = nil, call: (String) async throws -> Any) async {
        do {
            let runtimeData = try await call(WireProtocol.mRuntimesList)
            guard let items = (runtimeData as? [String: Any])?["runtimes"] as? [[String: Any]] else {
                return
            }
            let updated = items.compactMap { item -> RuntimeEntry? in
                guard let entry = try? RemoteJSONDecoder.decode(RuntimeEntry.self, from: item),
                      !entry.id.isEmpty,
                      entry.isInstalled else { return nil }
                return entry
            }
            runtimes = updated
            if let preferredID,
               updated.contains(where: { $0.id.caseInsensitiveCompare(preferredID) == .orderedSame }) {
                if let match = updated.first(where: { $0.id.caseInsensitiveCompare(preferredID) == .orderedSame }) {
                    selectedRuntime = match.id
                }
            } else if !updated.contains(where: { $0.id == selectedRuntime && $0.isUsable }) {
                selectedRuntime = updated.first(where: \.isUsable)?.id ?? ""
            }
        } catch {
            // Keep existing catalog if refresh fails transiently.
        }
    }

    private struct InvalidResponse: LocalizedError {
        var errorDescription: String? { String(localized: "session.new.bad_response") }
    }
}
