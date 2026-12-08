import AppKit
import SwiftUI

/// Data rendered inside the sidebar session hover preview card.
/// Focuses exclusively on the hovered session: full title, full workspace path,
/// explicit non-idle status, opening user prompt + recent multi-turn progress,
/// and optional attached workflow progress.
struct MacSessionHoverItem: Equatable {
    let session: SessionSummary
    let attachedWorkflow: WorkflowRunSummary?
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
        model: String? = nil,
        reasoningLevel: String? = nil
    ) -> MacSessionHoverDigest {
        let modelDisplay = ComposerModelFormatter.displayText(
            model: model,
            reasoningLevel: reasoningLevel
        )
        // Map user message seq → 1-based ordinal from the full prompt list.
        var promptOrderBySeq: [Int: Int] = [:]
        for (idx, prompt) in userPrompts.enumerated() {
            promptOrderBySeq[prompt.seq] = idx + 1
        }
        let totalPrompts = userPrompts.isEmpty ? nil : userPrompts.count

        // Collect recent meaningful text entries (skip empty tool-only assistant messages).
        struct RawTurn {
            let seq: Int
            let isUser: Bool
            let promptIndex: Int?
            let text: String
        }

        var turns: [RawTurn] = []
        for msg in recentMessages where msg.seq > 0 {
            let role = msg.role.lowercased()
            guard role == "user" || role == "assistant" else { continue }
            let raw = msg.chatBodyText ?? msg.text ?? ""
            let cleaned = HoverExcerptFormatter.clean(raw, maxChars: 520)
            guard !cleaned.isEmpty else { continue }
            let isUser = (role == "user")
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

        // If recentMessages yielded nothing, fall back to SessionSummary fields.
        guard !turns.isEmpty else {
            let fallback = Self.fallback(from: session)
            let firstPromptText = userPrompts.first.flatMap {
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

        // Determine the opening prompt (#1) from `session.userPrompts`, or from `turns`
        // when we already have the start of the conversation.
        let firstPromptMsg = userPrompts.first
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
            if let firstTailUserIndex = tailSlice.first(where: \.isUser)?.promptIndex {
                return firstTailUserIndex > 2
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

        VStack(alignment: .leading, spacing: 10 * scale) {
            // 1. Full title + optional non-idle status + full workspace path
            VStack(alignment: .leading, spacing: 3 * scale) {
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

                if !fullPath.isEmpty || digest.modelDisplay != nil {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm * scale) {
                        if !fullPath.isEmpty {
                            Text(verbatim: fullPath)
                                .font(.system(size: 11 * scale))
                                .foregroundStyle(Palette.inkTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if let modelDisplay = digest.modelDisplay {
                            if !fullPath.isEmpty {
                                Spacer(minLength: Space.xs * scale)
                            }
                            Text(verbatim: modelDisplay)
                                .font(.system(size: 11 * scale, weight: .medium))
                                .foregroundStyle(Palette.inkSecondary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
            }

            // 2. Structured session outline: opening prompt (#1) + recent progress timeline
            if hasBody {
                Divider()
                    .opacity(0.42)

                VStack(alignment: .leading, spacing: 8 * scale) {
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
                        .padding(.vertical, 1 * scale)
                    }

                    if !digest.recentEntries.isEmpty {
                        recentTimeline(digest.recentEntries)
                    }
                }
            }

            // 3. Optional attached workflow progress (only when present)
            if let wf = item.attachedWorkflow {
                Divider()
                    .opacity(0.42)

                workflowStrip(wf)
            }
        }
        .padding(.horizontal, 15 * scale)
        .padding(.vertical, 13 * scale)
        .frame(width: 380 * scale, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
            shape
                .fill(
                    reduceTransparency
                        ? Palette.elevatedCanvas
                        : Palette.elevatedCanvas.opacity(colorScheme == .dark ? 0.62 : 0.78)
                )
                .glassEffect(reduceTransparency ? .identity : .regular, in: shape)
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

        return VStack(alignment: .leading, spacing: 4 * scale) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let isLatest = (index == lastIndex)
                if entry.isUser {
                    userPromptRow(
                        marker: entry.promptIndex.map { "#\($0)" } ?? "›",
                        text: entry.text,
                        lineLimit: isLatest ? 3 : 2
                    )
                    .padding(.top, index > 0 ? 5 * scale : 0)
                } else {
                    Text(verbatim: entry.text)
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(Palette.inkPrimary)
                        .lineSpacing(2.5 * scale)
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
            .lineSpacing(2.5 * scale)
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

    private func workflowStrip(_ wf: WorkflowRunSummary) -> some View {
        let total = max(1, wf.counts.total)
        let ratio = min(1, max(0, CGFloat(wf.counts.completed) / CGFloat(total)))
        let tint = wf.isActive || wf.isProblem
            ? MacWorkflowFormatting.statusColor(wf.status, counts: wf.counts)
            : Palette.accent

        return VStack(alignment: .leading, spacing: 5 * scale) {
            HStack(spacing: Space.xs * scale) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 10.5 * scale, weight: .medium))
                    .foregroundStyle(tint)
                Text(verbatim: wf.name)
                    .font(.system(size: 11.5 * scale, weight: .medium))
                    .foregroundStyle(Palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Space.xs * scale)
                Text(verbatim: "\(wf.counts.completed)/\(wf.counts.total)")
                    .font(.system(size: 11 * scale).monospacedDigit())
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(ratio > 0 ? 4 : 0, geo.size.width * ratio))
                }
            }
            .frame(height: 3.5 * scale)
        }
    }
}

// MARK: - Single-Panel Floating Controller (Cold 300ms / Warm 60ms / Close 120ms)

@MainActor
final class MacSessionHoverPreviewController {
    /// Cold open delay: fast enough to feel crisp, slow enough to ignore pointer sweeps.
    static let coldOpenDelay: Duration = .milliseconds(300)
    /// Warm switch delay when scanning across adjacent rows while already open.
    static let warmSwitchDelay: Duration = .milliseconds(60)
    /// Grace period after leaving a row so crossing row separators never flickers.
    static let closeGraceDelay: Duration = .milliseconds(120)
    /// Window after closing during which re-entering a row stays in warm mode.
    static let warmWindowSeconds: TimeInterval = 0.35
    /// Cooldown after live scrolling before hover triggers are re-enabled.
    static let scrollCooldownSeconds: TimeInterval = 0.22

    private struct CachedDigest {
        let mtime: Double
        let digest: MacSessionHoverDigest
    }

    private var panel: NSPanel?
    private var hostingView: NSHostingView<MacSessionHoverCardView>?
    private weak var attachedParentWindow: NSWindow?
    private weak var observedScrollView: NSScrollView?
    private weak var activeAnchorView: NSView?

    private var currentItem: MacSessionHoverItem?
    private var currentDigest: MacSessionHoverDigest?
    private var pendingKey: String?
    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var fetchTask: Task<Void, Never>?
    private var lastClosedAt: TimeInterval = 0
    private var suppressedUntil: TimeInterval = 0

    private var digestCache: [String: CachedDigest] = [:]
    private var digestCacheOrder: [String] = []
    private static let maxCachedDigests = 64

    /// Host context injected by `MacSidebar` so hover can prefetch `session.userPrompts`
    /// and recent `session.messages` without coupling the controller to `AppModel`.
    var hostIDProvider: (() -> String)?
    var clientProvider: (() -> RemoteClient?)?

    private var localEventMonitor: Any?
    private var notificationTokens: [NSObjectProtocol] = []

    isolated deinit {
        showTask?.cancel()
        hideTask?.cancel()
        fetchTask?.cancel()
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func rowEntered(item: MacSessionHoverItem, anchorView: NSView) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= suppressedUntil else { return }
        guard let window = anchorView.window, window.isKeyWindow, window.isVisible else { return }

        hideTask?.cancel()
        hideTask = nil
        activeAnchorView = anchorView
        observeEnvironment(for: anchorView, window: window)

        // Start speculative digest fetch immediately during the 300ms hover delay so
        // the opening prompt (#1) and multi-turn timeline are ready on frame 1.
        prefetchDigestIfNeeded(for: item, anchorView: anchorView)

        if let panel, panel.isVisible, currentItem?.key == item.key {
            updateContentIfNeeded(item: item, digest: resolvedDigest(for: item), anchorView: anchorView, animateFrame: false)
            return
        }

        let isWarm = (panel?.isVisible == true) || ((now - lastClosedAt) <= Self.warmWindowSeconds)
        let delay = isWarm ? Self.warmSwitchDelay : Self.coldOpenDelay

        pendingKey = item.key
        showTask?.cancel()
        showTask = Task { [weak self, weak anchorView] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let anchorView else { return }
            guard self.pendingKey == item.key else { return }
            guard ProcessInfo.processInfo.systemUptime >= self.suppressedUntil else { return }
            guard let window = anchorView.window, window.isKeyWindow, window.isVisible else { return }
            self.present(item: item, digest: self.resolvedDigest(for: item), anchorView: anchorView, in: window)
        }
    }

    func rowUpdated(item: MacSessionHoverItem, anchorView: NSView) {
        guard currentItem?.key == item.key, panel?.isVisible == true else { return }
        activeAnchorView = anchorView
        prefetchDigestIfNeeded(for: item, anchorView: anchorView)
        updateContentIfNeeded(item: item, digest: resolvedDigest(for: item), anchorView: anchorView, animateFrame: false)
    }

    func rowExited(key: String) {
        if pendingKey == key {
            pendingKey = nil
            showTask?.cancel()
            showTask = nil
        }
        guard currentItem?.key == key || pendingKey == nil else { return }
        scheduleHide()
    }

    func suppressForInteraction(cooldown: TimeInterval = 0) {
        if cooldown > 0 {
            suppressedUntil = max(suppressedUntil, ProcessInfo.processInfo.systemUptime + cooldown)
        }
        dismissImmediately()
    }

    func dismissImmediately() {
        showTask?.cancel()
        showTask = nil
        hideTask?.cancel()
        hideTask = nil
        fetchTask?.cancel()
        fetchTask = nil
        pendingKey = nil

        guard let panel else {
            removeEventMonitor()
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
        removeEventMonitor()
    }

    func tearDown() {
        dismissImmediately()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        observedScrollView = nil
    }

    // MARK: - Digest Cache & Speculative Fetch

    private func resolvedDigest(for item: MacSessionHoverItem) -> MacSessionHoverDigest {
        if let cached = digestCache[item.key] {
            return cached.digest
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

    private func cacheDigest(_ digest: MacSessionHoverDigest, for key: String, mtime: Double) {
        digestCache[key] = CachedDigest(mtime: mtime, digest: digest)
        digestCacheOrder.removeAll { $0 == key }
        digestCacheOrder.append(key)
        while digestCacheOrder.count > Self.maxCachedDigests {
            let evicted = digestCacheOrder.removeFirst()
            digestCache.removeValue(forKey: evicted)
        }
    }

    private func prefetchDigestIfNeeded(for item: MacSessionHoverItem, anchorView: NSView) {
        if let cached = digestCache[item.key], cached.mtime == item.session.mtime {
            return
        }
        guard let client = clientProvider?(), client.isUsable else { return }

        let key = item.key
        let mtime = item.session.mtime
        let supportsUserPrompts = client.supportsUserPrompts

        fetchTask?.cancel()
        fetchTask = Task { [weak self, weak anchorView, weak client] in
            guard let self, let client, client.isUsable else { return }

            async let messagesResp: SessionMessagesResponse? = try? await client.call(
                WireProtocol.mSessionMessages,
                params: ["key": key, "limit": 20],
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
            guard !recent.isEmpty || !prompts.isEmpty else { return }

            let built = MacSessionHoverDigest.build(
                session: item.session,
                recentMessages: recent,
                userPrompts: prompts,
                model: msgResult?.model,
                reasoningLevel: msgResult?.reasoningLevel
            )
            self.cacheDigest(built, for: key, mtime: mtime)

            // If this session's panel is already visible, smoothly upgrade its content and height.
            if self.panel?.isVisible == true,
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
        anchorView: NSView,
        in parentWindow: NSWindow
    ) {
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

        installEventMonitor()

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
        anchorView: NSView,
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
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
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
        let height = min(460 * (currentItem?.interfaceScale ?? 1), max(64, ceil(fitting.height)))

        let rowInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let rowOnScreen = parentWindow.convertToScreen(rowInWindow)

        // Anchor to the trailing edge of the sidebar's scroll view so the card floats
        // cleanly outside the sidebar and never covers adjacent session rows.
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

        // Align the card's top near the hovered row's top, clamped to the window/screen vertical bounds.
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

    // MARK: - Scroll & Input Suppression

    private func observeEnvironment(for anchorView: NSView, window: NSWindow) {
        let scrollView = anchorView.enclosingScrollView
        if observedScrollView === scrollView && attachedParentWindow === window && !notificationTokens.isEmpty {
            return
        }
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        observedScrollView = scrollView

        let center = NotificationCenter.default
        if let scrollView {
            notificationTokens.append(
                center.addObserver(
                    forName: NSScrollView.willStartLiveScrollNotification,
                    object: scrollView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.suppressForInteraction(cooldown: Self.scrollCooldownSeconds)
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
                        self?.suppressForInteraction(cooldown: Self.scrollCooldownSeconds)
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
                    self?.dismissImmediately()
                }
            }
        )
    }

    private func installEventMonitor() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        ) { [weak self] event in
            Task { @MainActor in
                let cooldown = event.type == .scrollWheel ? Self.scrollCooldownSeconds : 0.15
                self?.suppressForInteraction(cooldown: cooldown)
            }
            return event
        }
    }

    private func removeEventMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }
}

// MARK: - Row Hover Anchor (AppKit NSTrackingArea)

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

    final class HoverAnchorView: NSView {
        private var item: MacSessionHoverItem
        private weak var controller: MacSessionHoverPreviewController?
        private var trackingArea: NSTrackingArea?
        private var isPointerInside = false

        init(item: MacSessionHoverItem, controller: MacSessionHoverPreviewController) {
            self.item = item
            self.controller = controller
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func update(item: MacSessionHoverItem, controller: MacSessionHoverPreviewController) {
            let keyChanged = self.item.key != item.key
            let oldKey = self.item.key
            self.item = item
            self.controller = controller

            if isPointerInside {
                if keyChanged {
                    controller.rowExited(key: oldKey)
                    controller.rowEntered(item: item, anchorView: self)
                } else {
                    controller.rowUpdated(item: item, anchorView: self)
                }
            }
        }

        func detach() {
            if isPointerInside {
                isPointerInside = false
                controller?.rowExited(key: item.key)
            }
            if let trackingArea {
                removeTrackingArea(trackingArea)
                self.trackingArea = nil
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            isPointerInside = true
            controller?.rowEntered(item: item, anchorView: self)
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            isPointerInside = false
            controller?.rowExited(key: item.key)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil && isPointerInside {
                isPointerInside = false
                controller?.rowExited(key: item.key)
            }
        }
    }
}
