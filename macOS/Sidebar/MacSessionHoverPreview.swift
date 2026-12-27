import AppKit
import SwiftUI

/// Data rendered inside the sidebar session hover preview card.
/// Focuses exclusively on the hovered session: full title, full workspace path,
/// explicit non-idle status, and opening user prompt + recent multi-turn progress.
struct MacSessionHoverItem: Equatable {
    let session: SessionSummary
    let interfaceScale: CGFloat

    var key: String { session.key }
}

/// Extracted multi-turn digest for a hovered session.
struct MacSessionHoverDigest: Equatable {
    struct Entry: Equatable, Identifiable {
        let id: String
        let isUser: Bool
        /// 1-based human prompt ordinal when known from `session.userPrompts`.
        let promptIndex: Int?
        let text: String
    }

    /// The very first human prompt of the session, shown as a top anchor when
    /// distinct from the recent entries below.
    let openingPrompt: String?
    /// Whether there are omitted turns between `openingPrompt` and `recentEntries`.
    let hasOmittedMiddle: Bool
    /// Chronological recent turns (oldest → newest), ending with the latest progress.
    let recentEntries: [Entry]
    /// Total human prompts in the session when known.
    let totalPrompts: Int?
    /// Formatted model name + reasoning effort (e.g. `claude-opus-4-6 · high`) when reported by the host.
    let modelDisplay: String?

    static func fallback(from session: SessionSummary) -> MacSessionHoverDigest {
        let user = HoverExcerptFormatter.clean(session.lastUser)
        let agent = HoverExcerptFormatter.clean(session.lastAgent)
        var entries: [Entry] = []
        if !user.isEmpty {
            entries.append(Entry(id: "fallback-u", isUser: true, promptIndex: nil, text: user))
        }
        if !agent.isEmpty {
            entries.append(Entry(id: "fallback-a", isUser: false, promptIndex: nil, text: agent))
        }
        return MacSessionHoverDigest(
            openingPrompt: nil,
            hasOmittedMiddle: false,
            recentEntries: entries,
            totalPrompts: nil,
            modelDisplay: nil
        )
    }

    static func build(
        session: SessionSummary,
        recentMessages: [RichMessage],
        userPrompts: [RichMessage],
        localMessages: [RichMessage] = [],
        model: String? = nil,
        reasoningLevel: String? = nil
    ) -> MacSessionHoverDigest {
        let modelDisplay = ComposerModelFormatter.displayText(
            model: model,
            reasoningLevel: reasoningLevel
        )
        // Reconcile host messages with unconfirmed local optimistic/queued turns
        // through the single shared reconciler so newly sent prompts appear
        // immediately and converge without duplication once flushed to disk.
        let mergedMessages = ConversationMessageMerge.combining(recentMessages, with: localMessages)
        let mergedPrompts = ConversationMessagePolicy.userPrompts(
            loaded: mergedMessages,
            session: userPrompts
        )

        // Map user message seq (both positive host seqs and negative local seqs) → 1-based ordinal.
        var promptOrderBySeq: [Int: Int] = [:]
        for (idx, prompt) in mergedPrompts.enumerated() {
            promptOrderBySeq[prompt.seq] = idx + 1
        }
        let totalPrompts = mergedPrompts.isEmpty ? nil : mergedPrompts.count

        // Collect recent meaningful text entries (skip empty tool-only assistant messages).
        struct RawTurn {
            let seq: Int
            let isUser: Bool
            let promptIndex: Int?
            let text: String
        }

        var turns: [RawTurn] = []
        for msg in mergedMessages where msg.seq != 0 {
            let role = msg.role.lowercased()
            guard role == "user" || role == "assistant" else { continue }
            let isUser = (role == "user")
            if isUser {
                if !promptOrderBySeq.isEmpty {
                    guard promptOrderBySeq[msg.seq] != nil else { continue }
                } else if ConversationMessagePolicy.userPrompts(from: [msg]).isEmpty {
                    continue
                }
            }
            let raw = msg.chatBodyText ?? msg.text ?? ""
            let cleaned = HoverExcerptFormatter.clean(raw, maxChars: 520)
            guard !cleaned.isEmpty else { continue }
            // Merge consecutive assistant prose bubbles into one progress block.
            if !isUser, let last = turns.last, !last.isUser {
                let merged = last.text + " " + cleaned
                turns[turns.count - 1] = RawTurn(
                    seq: msg.seq,
                    isUser: false,
                    promptIndex: nil,
                    text: String(merged.prefix(520))
                )
            } else {
                turns.append(RawTurn(
                    seq: msg.seq,
                    isUser: isUser,
                    promptIndex: isUser ? promptOrderBySeq[msg.seq] : nil,
                    text: cleaned
                ))
            }
        }

        // Defense-in-depth for older hosts or tool-heavy caches where `recentMessages`
        // only captured trailing assistant prose after many tool calls: splice in the
        // latest human prompt from `mergedPrompts` at its chronological position
        // so the card still shows the recent turn instead of pairing #1 with the last reply.
        if !turns.isEmpty,
           mergedPrompts.count >= 2,
           let latestPrompt = mergedPrompts.last,
           latestPrompt.seq != mergedPrompts.first?.seq,
           !turns.contains(where: { $0.isUser && $0.seq == latestPrompt.seq }) {
            let latestText = HoverExcerptFormatter.clean(
                latestPrompt.chatBodyText ?? latestPrompt.text ?? "",
                maxChars: 520
            )
            if !latestText.isEmpty {
                let insertIdx: Int
                if latestPrompt.seq > 0 {
                    insertIdx = turns.firstIndex(where: { $0.seq > 0 && $0.seq > latestPrompt.seq }) ?? turns.count
                } else if let anchorSeq = latestPrompt.localAfterSeq, anchorSeq > 0,
                          let lastAnchorIdx = turns.lastIndex(where: { $0.seq > 0 && $0.seq <= anchorSeq }) {
                    insertIdx = lastAnchorIdx + 1
                } else {
                    insertIdx = turns.count
                }
                turns.insert(
                    RawTurn(
                        seq: latestPrompt.seq,
                        isUser: true,
                        promptIndex: promptOrderBySeq[latestPrompt.seq],
                        text: latestText
                    ),
                    at: insertIdx
                )
            }
        }

        // If recentMessages yielded nothing, fall back to SessionSummary fields.
        guard !turns.isEmpty else {
            let fallback = Self.fallback(from: session)
            let firstPromptText = mergedPrompts.first.flatMap {
                HoverExcerptFormatter.clean($0.chatBodyText ?? $0.text ?? "", maxChars: 360)
            }
            if let first = firstPromptText, !first.isEmpty,
               fallback.recentEntries.first(where: \.isUser)?.text != first {
                return MacSessionHoverDigest(
                    openingPrompt: first,
                    hasOmittedMiddle: (totalPrompts ?? 0) > 2,
                    recentEntries: fallback.recentEntries,
                    totalPrompts: totalPrompts,
                    modelDisplay: modelDisplay
                )
            }
            return MacSessionHoverDigest(
                openingPrompt: fallback.openingPrompt,
                hasOmittedMiddle: fallback.hasOmittedMiddle,
                recentEntries: fallback.recentEntries,
                totalPrompts: totalPrompts,
                modelDisplay: modelDisplay
            )
        }

        // Take the last 4 entries (roughly 2 recent Q&A rounds) so the card stays scannable.
        let tailSlice = Array(turns.suffix(4))

        // Determine the opening prompt (#1) from `mergedPrompts`, or from `turns`
        // when we already have the start of the conversation.
        let firstPromptMsg = mergedPrompts.first
        let firstPromptSeq = firstPromptMsg?.seq
        let firstPromptText: String? = {
            if let first = firstPromptMsg {
                let cleaned = HoverExcerptFormatter.clean(first.chatBodyText ?? first.text ?? "", maxChars: 360)
                return cleaned.isEmpty ? nil : cleaned
            }
            if let firstUser = turns.first(where: \.isUser),
               let firstInTail = tailSlice.first,
               firstUser.seq < firstInTail.seq {
                return firstUser.text
            }
            return nil
        }()

        // Show the dedicated #1 opening anchor only when it is NOT already inside tailSlice.
        let tailContainsOpening: Bool = {
            if let firstSeq = firstPromptSeq {
                return tailSlice.contains { $0.isUser && $0.seq == firstSeq }
            }
            if let firstText = firstPromptText {
                return tailSlice.contains { $0.isUser && $0.text == firstText }
            }
            return false
        }()

        let openingPrompt = tailContainsOpening ? nil : firstPromptText
        let hasOmittedMiddle: Bool = {
            guard openingPrompt != nil else { return false }
            if let firstSeq = firstPromptSeq,
               let openingIdx = turns.firstIndex(where: { $0.isUser && $0.seq == firstSeq }) {
                let tailStartIdx = turns.count - tailSlice.count
                return tailStartIdx > openingIdx + 1
            }
            if let firstTailUserIndex = tailSlice.first(where: \.isUser)?.promptIndex {
                if firstTailUserIndex > 2 {
                    return true
                }
                if firstTailUserIndex == 2 {
                    return tailSlice.first?.isUser == true
                }
                return false
            }
            if let totalPrompts, totalPrompts > 1 {
                return true
            }
            return turns.count > tailSlice.count + 1
        }()

        let recentEntries = tailSlice.enumerated().map { idx, turn in
            Entry(
                id: "\(turn.seq)-\(idx)",
                isUser: turn.isUser,
                promptIndex: turn.promptIndex,
                text: turn.text
            )
        }

        return MacSessionHoverDigest(
            openingPrompt: openingPrompt,
            hasOmittedMiddle: hasOmittedMiddle,
            recentEntries: recentEntries,
            totalPrompts: totalPrompts,
            modelDisplay: modelDisplay
        )
    }
}

// MARK: - Plain-text Excerpt Helper

private enum HoverExcerptFormatter {
    private static let boldEmphasisRegex: NSRegularExpression = {
        do {
            return try NSRegularExpression(pattern: #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#)
        } catch {
            preconditionFailure("Invalid boldEmphasisRegex: \(error)")
        }
    }()

    /// Strips inline Markdown syntax and collapses whitespace for compact preview lines.
    static func clean(_ raw: String, maxChars: Int = 480) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let excerpt = String(trimmed.prefix(maxChars))
        let normalized: String
        if excerpt.contains("**") {
            let range = NSRange(excerpt.startIndex..<excerpt.endIndex, in: excerpt)
            normalized = boldEmphasisRegex.stringByReplacingMatches(in: excerpt, range: range, withTemplate: "$1")
        } else {
            normalized = excerpt
        }
        let parsed = try? AttributedString(
            markdown: normalized,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
        let plain = parsed.map { String($0.characters) } ?? normalized
        return plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

// MARK: - Hover Preview Card View

struct MacSessionHoverCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let item: MacSessionHoverItem
    let digest: MacSessionHoverDigest

    private var scale: CGFloat { item.interfaceScale }

    var body: some View {
        let title = SessionPresentation.displayTitle(for: item.session)
        let fullPath = SessionPresentation.fullWorkspacePath(from: item.session)
        let status = primaryStatus
        let hasBody = digest.openingPrompt != nil || !digest.recentEntries.isEmpty

        VStack(alignment: .leading, spacing: 12 * scale) {
            // 1. Full title + optional non-idle status + full workspace path
            VStack(alignment: .leading, spacing: 6 * scale) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm * scale) {
                    Text(verbatim: title)
                        .font(.system(size: 14 * scale, weight: .semibold))
                        .foregroundStyle(Palette.inkHeading)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                    if let status {
                        Spacer(minLength: Space.xs * scale)
                        HStack(spacing: 5 * scale) {
                            Circle()
                                .fill(status.color)
                                .frame(width: 6.5 * scale, height: 6.5 * scale)
                            Text(status.label)
                                .font(.system(size: 11 * scale, weight: .medium))
                                .foregroundStyle(Palette.inkSecondary)
                        }
                        .fixedSize()
                    }
                }

                let runtimeAndModel = [
                    Palette.runtimeDisplayName(item.session.runtime),
                    digest.modelDisplay ?? "",
                ]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")

                if !fullPath.isEmpty || !runtimeAndModel.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm * scale) {
                        if !fullPath.isEmpty {
                            Text(verbatim: fullPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if !runtimeAndModel.isEmpty {
                            if !fullPath.isEmpty {
                                Spacer(minLength: Space.xs * scale)
                            }
                            Text(verbatim: runtimeAndModel)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)
                        }
                    }
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(Palette.inkSecondary)
                }
            }

            // 2. Structured session outline: opening prompt (#1) + recent progress timeline
            if hasBody {
                Divider()
                    .opacity(0.32)

                VStack(alignment: .leading, spacing: 10 * scale) {
                    if let opening = digest.openingPrompt {
                        openingPromptBlock(opening)
                    }

                    if digest.hasOmittedMiddle {
                        HStack(spacing: 6 * scale) {
                            Text(verbatim: "···")
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .foregroundStyle(Palette.inkTertiary)
                                .tracking(1.5)
                            Rectangle()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                                .frame(height: 0.5)
                        }
                        .padding(.vertical, 3 * scale)
                    }

                    if !digest.recentEntries.isEmpty {
                        recentTimeline(digest.recentEntries)
                    }
                }
            }
        }
        .padding(.horizontal, 18 * scale)
        .padding(.vertical, 16 * scale)
        .frame(width: 396 * scale, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
            shape
                .fill(
                    reduceTransparency
                        ? Palette.elevatedCanvas
                        : (colorScheme == .dark
                            ? Palette.elevatedCanvas.opacity(0.68)
                            : Color.white.opacity(0.86))
                )
                .glassEffect(reduceTransparency ? .identity : .regular, in: shape)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.16), Color.white.opacity(0.06)]
                            : [Color.white.opacity(0.90), Palette.inkPrimary.opacity(0.085)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14 * scale, style: .continuous))
    }

    /// Opening prompt (#1) using the exact same full-width inline typography as recent prompts.
    private func openingPromptBlock(_ text: String) -> some View {
        userPromptRow(marker: "#1", text: text, lineLimit: 2)
    }

    /// Full-width typographic multi-turn timeline (zero wasted left gutter column).
    private func recentTimeline(_ entries: [MacSessionHoverDigest.Entry]) -> some View {
        let lastIndex = entries.count - 1

        return VStack(alignment: .leading, spacing: 6 * scale) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let isLatest = (index == lastIndex)
                if entry.isUser {
                    userPromptRow(
                        marker: entry.promptIndex.map { "#\($0)" } ?? "›",
                        text: entry.text,
                        lineLimit: isLatest ? 3 : 2
                    )
                    .padding(.top, index > 0 ? 8 * scale : 0)
                } else {
                    Text(verbatim: entry.text)
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(Palette.inkPrimary)
                        .lineSpacing(3.5 * scale)
                        .lineLimit(isLatest ? (entries.count <= 2 ? 5 : 4) : 2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func userPromptRow(marker: String, text: String, lineLimit: Int) -> some View {
        let userGreen = Palette.sessionProject(selected: false)
        var prefix = AttributedString("\(marker) ")
        prefix.font = .system(size: 11 * scale, weight: .semibold, design: .monospaced)
        prefix.foregroundColor = userGreen.opacity(0.75)

        var body = AttributedString(text)
        body.font = .system(size: 12 * scale, weight: .medium)
        body.foregroundColor = userGreen

        return Text(prefix + body)
            .lineSpacing(3.5 * scale)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var primaryStatus: (color: Color, label: LocalizedStringKey)? {
        if let marker = SessionPresentation.activityMarker(for: item.session) {
            return (MacSidebarMetrics.color(for: marker), MacSidebarMetrics.label(for: marker))
        }
        if SessionPresentation.hasUnread(for: item.session) {
            return (MacSidebarMetrics.color(for: .unread), MacSidebarMetrics.label(for: .unread))
        }
        return nil
    }
}

// MARK: - Single-Panel Floating Controller

@MainActor
final class MacSessionHoverPreviewController: NSResponder {
    /// UserDefaults key controlling whether hovering a sidebar session opens the quick-preview panel.
    static let enabledPreferenceKey = "corral.mac.sessionHoverPreviewEnabled"
    /// Disabled by default (owner decision, 2026-12-27): clicking opens the session directly.
    static let defaultEnabled = false
    /// Cold open delay: fast enough to feel crisp, slow enough to ignore pointer sweeps.
    static let coldOpenDelay: Duration = .milliseconds(300)
    /// Warm switch delay when scanning across adjacent rows while already open.
    static let warmSwitchDelay: Duration = .milliseconds(60)
    /// Debounce before sending speculative hover RPCs on a cold pointer entry so
    /// sweeping the cursor across sidebar rows never floods the host or spawns orphan responses.
    static let coldPrefetchDebounce: Duration = .milliseconds(120)
    /// Shorter debounce when switching rows with an already-open hover popover.
    static let warmPrefetchDebounce: Duration = .milliseconds(45)
    /// Grace period after leaving a row so crossing row separators never flickers.
    static let closeGraceDelay: Duration = .milliseconds(120)
    /// Window after closing during which re-entering a row stays in warm mode.
    static let warmWindowSeconds: TimeInterval = 0.35
    /// Cooldown after scrolling before hover triggers resume and re-sync.
    static let scrollCooldownSeconds: TimeInterval = 0.22

    private struct CachedDigest {
        let mtime: Double
        let localSignature: String
        let recentMessages: [RichMessage]
        let userPrompts: [RichMessage]
        let model: String?
        let reasoningLevel: String?
        let digest: MacSessionHoverDigest
    }

    private var panel: NSPanel?
    private var hostingView: NSHostingView<MacSessionHoverCardView>?
    private weak var attachedParentWindow: NSWindow?
    private weak var observedScrollView: NSScrollView?
    private var listTrackingArea: NSTrackingArea?
    private weak var observedWindow: NSWindow?
    private weak var activeAnchorView: HoverAnchorView?

    /// Weak registry of currently mounted sidebar row anchors for reliable hit-testing
    /// across AppKit `NSTableView` cell reuse and momentum scrolling.
    private let mountedAnchors = NSHashTable<HoverAnchorView>.weakObjects()

    private var currentItem: MacSessionHoverItem?
    private var currentDigest: MacSessionHoverDigest?
    private var pendingKey: String?
    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var fetchTask: Task<Void, Never>?
    private var inFlightFetchSignature: String?
    private var scrollResyncTask: Task<Void, Never>?
    private var lastClosedAt: TimeInterval = 0
    private var suppressedUntil: TimeInterval = 0

    private var digestCache: [String: CachedDigest] = [:]
    private var digestCacheOrder: [String] = []
    private static let maxCachedDigests = 64

    /// Host context injected by `MacSidebar` so hover can prefetch `session.userPrompts`
    /// and recent `session.messages` without coupling the controller to `AppModel`.
    var hostIDProvider: (() -> String)?
    var clientProvider: (() -> RemoteClient?)?

    private var pointerMonitor: Any?
    private var dismissMonitor: Any?
    private var notificationTokens: [NSObjectProtocol] = []
    private(set) var isEnabled: Bool = MacSessionHoverPreviewController.defaultEnabled

    var hasActivePointerMonitor: Bool { pointerMonitor != nil }
    var isPanelVisible: Bool { panel?.isVisible == true }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if !enabled {
            activeAnchorView = nil
            tearDown()
        } else {
            for anchor in mountedAnchors.allObjects {
                if let window = anchor.window {
                    attachSidebarObserversIfNeeded(for: anchor, window: window)
                    break
                }
            }
        }
    }

    isolated deinit {
        showTask?.cancel()
        hideTask?.cancel()
        fetchTask?.cancel()
        scrollResyncTask?.cancel()
        if let listTrackingArea {
            observedScrollView?.removeTrackingArea(listTrackingArea)
        }
        if let monitor = pointerMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = dismissMonitor {
            NSEvent.removeMonitor(monitor)
        }
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Anchor Registration

    func register(anchor: HoverAnchorView) {
        mountedAnchors.add(anchor)
        guard isEnabled else { return }
        if let window = anchor.window {
            attachSidebarObserversIfNeeded(for: anchor, window: window)
        }
        if currentItem?.key == anchor.item.key, panel?.isVisible == true {
            activeAnchorView = anchor
            prefetchDigestIfNeeded(for: anchor.item, anchorView: anchor, debounce: .zero)
            updateContentIfNeeded(
                item: anchor.item,
                digest: resolvedDigest(for: anchor.item),
                anchorView: anchor,
                animateFrame: false
            )
        }
    }

    func unregister(anchor: HoverAnchorView) {
        mountedAnchors.remove(anchor)
        if activeAnchorView === anchor {
            activeAnchorView = nil
            rowExited(key: anchor.item.key)
        }
    }

    func anchorMovedToWindow(_ anchor: HoverAnchorView) {
        guard isEnabled else {
            if anchor.window == nil, activeAnchorView === anchor {
                activeAnchorView = nil
            }
            return
        }
        if let window = anchor.window {
            attachSidebarObserversIfNeeded(for: anchor, window: window)
        } else if activeAnchorView === anchor {
            activeAnchorView = nil
            rowExited(key: anchor.item.key)
        }
    }

    // MARK: - Hover State Transitions

    func rowEntered(item: MacSessionHoverItem, anchorView: HoverAnchorView) {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= suppressedUntil else { return }
        guard let window = anchorView.window, window.isKeyWindow, window.isVisible else { return }

        hideTask?.cancel()
        hideTask = nil
        activeAnchorView = anchorView
        attachSidebarObserversIfNeeded(for: anchorView, window: window)

        if let panel, panel.isVisible, currentItem?.key == item.key {
            // Pointer moved inside the already-visible row: only fetch if stale/uncached
            // (deduplicated by `inFlightFetchSignature` so 120 Hz mouseMoved never churns RPCs).
            prefetchDigestIfNeeded(for: item, anchorView: anchorView, debounce: .zero)
            updateContentIfNeeded(
                item: item,
                digest: resolvedDigest(for: item),
                anchorView: anchorView,
                animateFrame: false
            )
            return
        }

        if pendingKey == item.key, showTask != nil {
            return
        }

        let isWarm = (panel?.isVisible == true) || ((now - lastClosedAt) <= Self.warmWindowSeconds)
        let delay = isWarm ? Self.warmSwitchDelay : Self.coldOpenDelay

        // Debounce speculative digest fetch so rapid mouse sweeps across sidebar rows
        // send zero cancelled RPCs, while steady hovers still hydrate before the popover opens.
        prefetchDigestIfNeeded(
            for: item,
            anchorView: anchorView,
            debounce: isWarm ? Self.warmPrefetchDebounce : Self.coldPrefetchDebounce
        )

        pendingKey = item.key
        showTask?.cancel()
        showTask = Task { [weak self, weak anchorView] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let anchorView else { return }
            guard self.isEnabled else {
                self.pendingKey = nil
                return
            }
            guard self.pendingKey == item.key else { return }
            guard ProcessInfo.processInfo.systemUptime >= self.suppressedUntil else { return }
            guard let window = anchorView.window, window.isKeyWindow, window.isVisible else { return }
            // Verify pointer is still over this anchor before showing.
            guard self.hitTestAnchor(atScreenPoint: NSEvent.mouseLocation, in: window)?.item.key == item.key else {
                self.pendingKey = nil
                return
            }
            self.present(
                item: anchorView.item,
                digest: self.resolvedDigest(for: anchorView.item),
                anchorView: anchorView,
                in: window
            )
        }
    }

    func rowExited(key: String) {
        if pendingKey == key {
            pendingKey = nil
            showTask?.cancel()
            showTask = nil
            if inFlightFetchSignature?.hasPrefix("\(key)|") == true {
                fetchTask?.cancel()
                fetchTask = nil
                inFlightFetchSignature = nil
            }
        }
        guard currentItem?.key == key || pendingKey == nil else { return }
        scheduleHide()
    }

    func suppressForScroll() {
        suppressedUntil = max(suppressedUntil, ProcessInfo.processInfo.systemUptime + Self.scrollCooldownSeconds)
        dismissImmediately()
        schedulePostScrollResync()
    }

    func suppressForInteraction(cooldown: TimeInterval = 0.15) {
        if cooldown > 0 {
            suppressedUntil = max(suppressedUntil, ProcessInfo.processInfo.systemUptime + cooldown)
        }
        scrollResyncTask?.cancel()
        scrollResyncTask = nil
        dismissImmediately()
    }

    func dismissImmediately() {
        showTask?.cancel()
        showTask = nil
        hideTask?.cancel()
        hideTask = nil
        fetchTask?.cancel()
        fetchTask = nil
        inFlightFetchSignature = nil
        pendingKey = nil

        guard let panel else {
            removeDismissMonitor()
            return
        }
        if panel.isVisible {
            lastClosedAt = ProcessInfo.processInfo.systemUptime
            if let parent = attachedParentWindow {
                parent.removeChildWindow(panel)
            }
            panel.orderOut(nil)
        }
        attachedParentWindow = nil
        currentItem = nil
        currentDigest = nil
        removeDismissMonitor()
    }

    func tearDown() {
        scrollResyncTask?.cancel()
        scrollResyncTask = nil
        dismissImmediately()
        removePointerMonitor()
        removeListTrackingArea()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        observedScrollView = nil
        observedWindow = nil
    }

    // MARK: - Pointer Hit-Testing (Scroll & Cell-Reuse Safe)

    override func mouseExited(with event: NSEvent) {
        guard let listTrackingArea, event.trackingArea === listTrackingArea else { return }
        dismissImmediately()
    }

    private func handlePointerMoved(in eventWindow: NSWindow?, locationInWindow: NSPoint) {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= suppressedUntil else { return }
        guard let scrollView = observedScrollView,
              let window = scrollView.window,
              window.isKeyWindow,
              window.isVisible else { return }

        // Fast-path exit when pointer is outside the sidebar scroll view.
        let pointInWindow: NSPoint
        if eventWindow === window {
            pointInWindow = locationInWindow
        } else {
            pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        }
        guard containsListPoint(pointInWindow, in: scrollView) else {
            dismissImmediately()
            return
        }

        if let anchor = hitTestAnchor(atWindowPoint: pointInWindow, in: window) {
            rowEntered(item: anchor.item, anchorView: anchor)
        } else if let key = pendingKey ?? currentItem?.key {
            rowExited(key: key)
        }
    }

    private func hitTestAnchor(atScreenPoint screenPoint: NSPoint, in window: NSWindow) -> HoverAnchorView? {
        let pointInWindow = window.convertPoint(fromScreen: screenPoint)
        return hitTestAnchor(atWindowPoint: pointInWindow, in: window)
    }

    private func containsListPoint(_ pointInWindow: NSPoint, in scrollView: NSScrollView) -> Bool {
        // SwiftUI's safe-area bar sits over the scroll view and reserves a content inset.
        let frame = scrollView.convert(scrollView.visibleRect, to: nil)
        let insets = scrollView.contentInsets
        return NSRect(
            x: frame.minX + insets.left,
            y: frame.minY + insets.bottom,
            width: max(0, frame.width - insets.left - insets.right),
            height: max(0, frame.height - insets.top - insets.bottom)
        ).contains(pointInWindow)
    }

    private func hitTestAnchor(atWindowPoint pointInWindow: NSPoint, in window: NSWindow) -> HoverAnchorView? {
        guard let scrollView = observedScrollView, scrollView.window === window,
              containsListPoint(pointInWindow, in: scrollView) else { return nil }

        for anchor in mountedAnchors.allObjects {
            guard anchor.window === window, !anchor.isHiddenOrHasHiddenAncestor else { continue }
            let visible = anchor.visibleRect
            guard !visible.isEmpty else { continue }
            let localPoint = anchor.convert(pointInWindow, from: nil)
            if visible.contains(localPoint) {
                return anchor
            }
        }
        return nil
    }

    /// After scrolling settles, re-evaluate whichever row now sits under a stationary cursor.
    private func schedulePostScrollResync() {
        guard isEnabled else { return }
        scrollResyncTask?.cancel()
        scrollResyncTask = Task { [weak self] in
            let waitMs = Int((Self.scrollCooldownSeconds * 1000).rounded(.up)) + 20
            try? await Task.sleep(for: .milliseconds(waitMs))
            guard !Task.isCancelled, let self, self.isEnabled else { return }
            guard ProcessInfo.processInfo.systemUptime >= self.suppressedUntil else { return }
            guard let window = self.observedScrollView?.window, window.isKeyWindow, window.isVisible else { return }
            if let anchor = self.hitTestAnchor(atScreenPoint: NSEvent.mouseLocation, in: window) {
                self.rowEntered(item: anchor.item, anchorView: anchor)
            }
        }
    }

    // MARK: - Digest Cache & Speculative Fetch

    private func localPendingMessages(for key: String) -> [RichMessage] {
        guard let hostID = hostIDProvider?(), !hostID.isEmpty,
              let tail = ConversationTailCache.load(hostID: hostID, sessionKey: key) else {
            return []
        }
        return tail.messages.filter { $0.seq < 0 }
    }

    private static func localSignature(for messages: [RichMessage]) -> String {
        guard !messages.isEmpty else { return "" }
        return messages
            .map { "\($0.seq)|\($0.delivery.rawValue)|\($0.localAfterSeq ?? 0)|\($0.text ?? "")" }
            .joined(separator: "\u{1E}")
    }

    private func resolvedDigest(for item: MacSessionHoverItem) -> MacSessionHoverDigest {
        let locals = localPendingMessages(for: item.key)
        let localSig = Self.localSignature(for: locals)

        if let cached = digestCache[item.key] {
            if cached.localSignature == localSig {
                return cached.digest
            }
            // Offline-first frame-0 projection: a new local prompt was staged while
            // the host hasn't flushed it yet — recompute immediately over the cached
            // host transcript without waiting for another RPC round-trip.
            let updated = MacSessionHoverDigest.build(
                session: item.session,
                recentMessages: cached.recentMessages,
                userPrompts: cached.userPrompts,
                localMessages: locals,
                model: cached.model,
                reasoningLevel: cached.reasoningLevel
            )
            cacheDigest(
                updated,
                for: item.key,
                mtime: cached.mtime,
                localSignature: localSig,
                recentMessages: cached.recentMessages,
                userPrompts: cached.userPrompts,
                model: cached.model,
                reasoningLevel: cached.reasoningLevel
            )
            return updated
        }
        if let hostID = hostIDProvider?(),
           let tail = ConversationTailCache.load(hostID: hostID, sessionKey: item.key),
           !tail.messages.isEmpty {
            let prompts = ConversationMessagePolicy.userPrompts(from: tail.messages)
            return MacSessionHoverDigest.build(
                session: item.session,
                recentMessages: tail.messages,
                userPrompts: tail.hasMoreHistory ? [] : prompts
            )
        }
        return MacSessionHoverDigest.fallback(from: item.session)
    }

    private func cacheDigest(
        _ digest: MacSessionHoverDigest,
        for key: String,
        mtime: Double,
        localSignature: String,
        recentMessages: [RichMessage],
        userPrompts: [RichMessage],
        model: String?,
        reasoningLevel: String?
    ) {
        digestCache[key] = CachedDigest(
            mtime: mtime,
            localSignature: localSignature,
            recentMessages: recentMessages,
            userPrompts: userPrompts,
            model: model,
            reasoningLevel: reasoningLevel,
            digest: digest
        )
        digestCacheOrder.removeAll { $0 == key }
        digestCacheOrder.append(key)
        while digestCacheOrder.count > Self.maxCachedDigests {
            let evicted = digestCacheOrder.removeFirst()
            digestCache.removeValue(forKey: evicted)
        }
    }

    private func prefetchDigestIfNeeded(
        for item: MacSessionHoverItem,
        anchorView: HoverAnchorView,
        debounce: Duration
    ) {
        guard isEnabled else { return }
        let initialLocals = localPendingMessages(for: item.key)
        let initialLocalSig = Self.localSignature(for: initialLocals)
        if let cached = digestCache[item.key],
           cached.mtime == item.session.mtime,
           cached.localSignature == initialLocalSig {
            return
        }
        let fetchSignature = "\(item.key)|\(item.session.mtime)|\(initialLocalSig)"
        if inFlightFetchSignature == fetchSignature, fetchTask != nil {
            return
        }
        guard let client = clientProvider?(), client.isUsable else { return }

        let key = item.key
        let mtime = item.session.mtime
        let supportsUserPrompts = client.supportsUserPrompts

        fetchTask?.cancel()
        inFlightFetchSignature = fetchSignature
        fetchTask = Task { [weak self, weak anchorView, weak client] in
            defer {
                if let self, self.inFlightFetchSignature == fetchSignature {
                    self.inFlightFetchSignature = nil
                }
            }
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
            }
            guard !Task.isCancelled, let self, let client, client.isUsable else { return }
            guard self.inFlightFetchSignature == fetchSignature else { return }

            async let messagesResp: SessionMessagesResponse? = try? await client.call(
                WireProtocol.mSessionMessages,
                params: ["key": key, "limit": 32, "text_only": true],
                as: SessionMessagesResponse.self
            )
            async let promptsResp: SessionUserPromptsResponse? = supportsUserPrompts
                ? (try? await client.call(
                    WireProtocol.mSessionUserPrompts,
                    params: ["key": key],
                    as: SessionUserPromptsResponse.self
                ))
                : nil

            let (msgResult, promptResult) = await (messagesResp, promptsResp)
            guard !Task.isCancelled else { return }

            let recent = msgResult?.messages ?? []
            let prompts = promptResult?.prompts ?? []
            let latestLocals = self.localPendingMessages(for: key)
            let latestLocalSig = Self.localSignature(for: latestLocals)
            guard !recent.isEmpty || !prompts.isEmpty || !latestLocals.isEmpty else { return }

            let built = MacSessionHoverDigest.build(
                session: item.session,
                recentMessages: recent,
                userPrompts: prompts,
                localMessages: latestLocals,
                model: msgResult?.model,
                reasoningLevel: msgResult?.reasoningLevel
            )
            self.cacheDigest(
                built,
                for: key,
                mtime: mtime,
                localSignature: latestLocalSig,
                recentMessages: recent,
                userPrompts: prompts,
                model: msgResult?.model,
                reasoningLevel: msgResult?.reasoningLevel
            )

            if self.isEnabled,
               self.panel?.isVisible == true,
               self.currentItem?.key == key,
               let anchorView = anchorView ?? self.activeAnchorView {
                self.updateContentIfNeeded(item: item, digest: built, anchorView: anchorView, animateFrame: true)
            }
        }
    }

    // MARK: - Private Presentation

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.closeGraceDelay)
            guard !Task.isCancelled, let self else { return }
            guard self.pendingKey == nil else { return }
            self.dismissImmediately()
        }
    }

    private func present(
        item: MacSessionHoverItem,
        digest: MacSessionHoverDigest,
        anchorView: HoverAnchorView,
        in parentWindow: NSWindow
    ) {
        guard isEnabled else { return }
        let wasVisible = panel?.isVisible == true
        let panel = ensurePanel(initialItem: item, initialDigest: digest)
        panel.appearance = parentWindow.effectiveAppearance

        if currentItem != item || currentDigest != digest {
            hostingView?.rootView = MacSessionHoverCardView(item: item, digest: digest)
            currentItem = item
            currentDigest = digest
        }

        let targetFrame = computeFrame(for: anchorView, in: parentWindow)
        guard targetFrame.width > 0, targetFrame.height > 0 else { return }

        if attachedParentWindow !== parentWindow {
            if let oldParent = attachedParentWindow {
                oldParent.removeChildWindow(panel)
            }
            parentWindow.addChildWindow(panel, ordered: .above)
            attachedParentWindow = parentWindow
        }

        installDismissMonitor()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if wasVisible {
            if reduceMotion {
                panel.setFrame(targetFrame, display: true)
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.11
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    panel.animator().setFrame(targetFrame, display: true)
                }
            }
        } else {
            let startFrame = reduceMotion
                ? targetFrame
                : targetFrame.offsetBy(dx: -4, dy: 0)
            panel.setFrame(startFrame, display: true)
            panel.alphaValue = reduceMotion ? 1 : 0
            panel.orderFront(nil)

            if !reduceMotion {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1
                    panel.animator().setFrame(targetFrame, display: true)
                }
            }
        }
    }

    private func updateContentIfNeeded(
        item: MacSessionHoverItem,
        digest: MacSessionHoverDigest,
        anchorView: HoverAnchorView,
        animateFrame: Bool
    ) {
        guard let panel, panel.isVisible, let window = anchorView.window else { return }
        if currentItem != item || currentDigest != digest {
            hostingView?.rootView = MacSessionHoverCardView(item: item, digest: digest)
            currentItem = item
            currentDigest = digest
        }
        let targetFrame = computeFrame(for: anchorView, in: window)
        guard targetFrame.width > 0, targetFrame.height > 0 else { return }
        if animateFrame && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func ensurePanel(
        initialItem: MacSessionHoverItem,
        initialDigest: MacSessionHoverDigest
    ) -> NSPanel {
        if let panel { return panel }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 396, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]

        let hosting = NSHostingView(rootView: MacSessionHoverCardView(item: initialItem, digest: initialDigest))
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting
        return panel
    }

    private func computeFrame(for anchorView: NSView, in parentWindow: NSWindow) -> NSRect {
        guard let hostingView else { return .zero }
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let width = max(280, ceil(fitting.width))
        let height = min(500 * (currentItem?.interfaceScale ?? 1), max(64, ceil(fitting.height)))

        let rowInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let rowOnScreen = parentWindow.convertToScreen(rowInWindow)

        let sidebarRightX: CGFloat
        if let scrollView = anchorView.enclosingScrollView {
            let svInWindow = scrollView.convert(scrollView.bounds, to: nil)
            sidebarRightX = parentWindow.convertToScreen(svInWindow).maxX
        } else {
            sidebarRightX = rowOnScreen.maxX
        }

        let screenFrame = parentWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parentWindow.frame
        let gap: CGFloat = 8
        var originX = sidebarRightX + gap
        if originX + width > screenFrame.maxX - 8 {
            let leftEdge: CGFloat
            if let scrollView = anchorView.enclosingScrollView {
                let svInWindow = scrollView.convert(scrollView.bounds, to: nil)
                leftEdge = parentWindow.convertToScreen(svInWindow).minX
            } else {
                leftEdge = rowOnScreen.minX
            }
            originX = max(screenFrame.minX + 8, leftEdge - width - gap)
        }

        var originY = rowOnScreen.maxY - height + 6
        let minY = max(parentWindow.frame.minY + 12, screenFrame.minY + 12)
        let maxY = min(parentWindow.frame.maxY - 52, screenFrame.maxY - 12) - height
        if maxY >= minY {
            originY = min(max(originY, minY), maxY)
        } else {
            originY = max(screenFrame.minY + 12, min(originY, screenFrame.maxY - height - 12))
        }

        return NSRect(x: round(originX), y: round(originY), width: width, height: height)
    }

    // MARK: - Sidebar Observers & Event Monitors

    private func attachSidebarObserversIfNeeded(for anchorView: NSView, window: NSWindow) {
        let scrollView = anchorView.enclosingScrollView
        installPointerMonitorIfNeeded()

        if observedScrollView === scrollView && observedWindow === window && !notificationTokens.isEmpty {
            return
        }
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        removeListTrackingArea()
        observedScrollView = scrollView
        observedWindow = window

        let center = NotificationCenter.default
        if let scrollView {
            // The local mouse-move monitor does not receive moves outside the app window.
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            listTrackingArea = area
            scrollView.addTrackingArea(area)
            notificationTokens.append(
                center.addObserver(
                    forName: NSScrollView.willStartLiveScrollNotification,
                    object: scrollView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.suppressForScroll()
                    }
                }
            )
            notificationTokens.append(
                center.addObserver(
                    forName: NSScrollView.didLiveScrollNotification,
                    object: scrollView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.suppressForScroll()
                    }
                }
            )
            notificationTokens.append(
                center.addObserver(
                    forName: NSScrollView.didEndLiveScrollNotification,
                    object: scrollView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.schedulePostScrollResync()
                    }
                }
            )
        }

        notificationTokens.append(
            center.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.dismissImmediately()
                }
            }
        )

        notificationTokens.append(
            center.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.tearDown()
                }
            }
        )
    }

    private func removeListTrackingArea() {
        if let listTrackingArea {
            observedScrollView?.removeTrackingArea(listTrackingArea)
            self.listTrackingArea = nil
        }
    }

    private func installPointerMonitorIfNeeded() {
        guard pointerMonitor == nil else { return }
        pointerMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .scrollWheel]
        ) { [weak self] event in
            let eventType = event.type
            let eventWindow = event.window
            let loc = event.locationInWindow
            // AppKit delivers local monitors on the main thread. Keep exit and move events ordered.
            MainActor.assumeIsolated {
                guard let self else { return }
                if eventType == .scrollWheel {
                    // Only suppress when scrolling inside our sidebar scroll view.
                    if let scrollView = self.observedScrollView,
                       let window = scrollView.window,
                       eventWindow === window {
                        let pt = scrollView.convert(loc, from: nil)
                        if scrollView.bounds.contains(pt) {
                            self.suppressForScroll()
                        }
                    }
                } else {
                    self.handlePointerMoved(in: eventWindow, locationInWindow: loc)
                }
            }
            return event
        }
    }

    private func removePointerMonitor() {
        if let monitor = pointerMonitor {
            NSEvent.removeMonitor(monitor)
            pointerMonitor = nil
        }
    }

    private func installDismissMonitor() {
        guard dismissMonitor == nil else { return }
        dismissMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            Task { @MainActor in
                self?.suppressForInteraction(cooldown: 0.15)
            }
            return event
        }
    }

    private func removeDismissMonitor() {
        if let monitor = dismissMonitor {
            NSEvent.removeMonitor(monitor)
            dismissMonitor = nil
        }
    }
}

// MARK: - Row Hover Anchor (Mounted Row Registry)

struct MacSessionRowHoverAnchor: NSViewRepresentable {
    let item: MacSessionHoverItem
    let controller: MacSessionHoverPreviewController

    func makeNSView(context: Context) -> HoverAnchorView {
        HoverAnchorView(item: item, controller: controller)
    }

    func updateNSView(_ nsView: HoverAnchorView, context: Context) {
        nsView.update(item: item, controller: controller)
    }

    static func dismantleNSView(_ nsView: HoverAnchorView, coordinator: ()) {
        nsView.detach()
    }
}

final class HoverAnchorView: NSView {
    private(set) var item: MacSessionHoverItem
    private weak var controller: MacSessionHoverPreviewController?

    init(item: MacSessionHoverItem, controller: MacSessionHoverPreviewController) {
        self.item = item
        self.controller = controller
        super.init(frame: .zero)
        controller.register(anchor: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(item: MacSessionHoverItem, controller: MacSessionHoverPreviewController) {
        if self.item == item, self.controller === controller {
            return
        }
        self.item = item
        self.controller = controller
        controller.register(anchor: self)
    }

    func detach() {
        controller?.unregister(anchor: self)
        controller = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        controller?.anchorMovedToWindow(self)
    }
}
