import SwiftUI

/// Vertical rhythm of the conversation: consecutive message bubbles share one
/// uniform gap regardless of whether the speaker changed, while adjacent tool
/// groups stay compact. The scroll stack contributes `Space.xs`, so these
/// values are the extra distance on top of it.
enum ChatTimelineRhythm {
    static func leadingGap(
        before index: Int,
        in items: [ConversationTimelineItem]
    ) -> CGFloat {
        guard index > 0, index < items.count else { return 0 }
        let prev = items[index - 1]
        let curr = items[index]
        switch (prev, curr) {
        case (.message, .message), (.message, .turnFold), (.toolGroup, .turnFold):
            return Space.sm
        case (.toolGroup, .toolGroup):
            return 0
        default:
            return Space.xs
        }
    }
}

/// Inputs of the question card; also the Mac table's row value for it.
struct ChatPromptsCardState: Equatable {
    var prompts: [SessionPrompt]
    var isConnected: Bool
    var isSending: Bool
    var showsBlockedHint: Bool
    var submissionState: NativeQuestionSubmissionState?
}

struct ChatView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.sessionTextScale) private var sessionTextScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Bindable var store: ConversationStore
    var runtimeID: String? = nil
    var sessionTitle = ""
    /// Retained native text network from the Mac pane cache (nil outside Mac
    /// panes, where the selection modifier owns a private document).
    #if os(macOS)
    @Environment(\.macConversationTextDocument) private var textDocument
    @Environment(\.macPaneLifetime) private var paneLifetime
    /// Native tables need exact row heights. Cold open paints a fast bottom
    /// viewport slice on frame 0 and incrementally prepares older headroom
    /// rows across all in-memory history (serial across panes and cancelable
    /// on switch) so the scrollbar settles to its true length without
    /// stalling the main thread or jumping backward during upward scroll.
    @State private var macHistoryStartID: String?
    @State private var macPreparedCount = 5
    @State private var macPreparedToTimelineStart = false
    private let macFastOpenItemCount = 5
    private let macFastOpenByteBudget = 2_400
    private let macPrepStepItems = 2
    private let macPrepStepByteBudget = 3_072
    private let macAutoPrepItemLimit = 400
    private let macLoadPageItemCount = 80
    private let macLoadPageByteBudget = 256 * 1024

    private var displayTimelineItems: [ConversationTimelineItem] {
        ConversationMessagePolicy.visibleTimelineItems(
            from: store.timelineItems,
            showAgentActivity: showAgentActivity,
            autoCollapseCompletedTurns: autoCollapseCompletedTurns,
            expandedTurnKeys: store.expandedTurnKeys,
            isAssistantWorking: store.isAssistantWorking || sessionMarker == .working,
            hasPendingPrompts: !store.prompts.isEmpty
        )
    }

    private var macVisibleItems: [ConversationTimelineItem] {
        let items = displayTimelineItems
        if let id = macHistoryStartID, let start = items.firstIndex(where: { $0.id == id }) {
            return Array(items[start...])
        }
        let targetStart = max(0, items.count - macAutoPrepItemLimit)
        if macPreparedToTimelineStart {
            return Array(items[targetStart...])
        }
        let fastStart = macPageStart(in: items, before: items.count,
                                     maxItems: macFastOpenItemCount, maxBytes: macFastOpenByteBudget)
        let currentStart: Int
        if macPreparedCount <= macFastOpenItemCount {
            currentStart = fastStart
        } else {
            let extra = macPreparedCount - macFastOpenItemCount
            currentStart = max(targetStart, fastStart - extra)
        }
        return Array(items[currentStart...])
    }

    private func macPageStart(
        in items: [ConversationTimelineItem],
        before end: Int,
        maxItems: Int? = nil,
        maxBytes: Int? = nil
    ) -> Int {
        // A few very long replies cost more than many short messages. Bound
        // both row count and text work for initial paint and upward reading.
        let itemLimit = maxItems ?? macLoadPageItemCount
        let byteLimit = maxBytes ?? macLoadPageByteBudget
        var start = end
        var bytes = 0
        for index in (0..<end).reversed().prefix(itemLimit) {
            let cost: Int
            if case .message(let message, _) = items[index] {
                cost = message.text?.utf8.count ?? 0
            } else {
                cost = 256
            }
            if start < end - 1, bytes + cost > byteLimit { break }
            bytes += cost
            start = index
        }
        return start
    }

    private var macHasHiddenHistory: Bool {
        macVisibleItems.count < displayTimelineItems.count
    }

    private func macLoadEarlier() async -> Bool {
        let items = displayTimelineItems
        if let first = macVisibleItems.first, let start = items.firstIndex(where: { $0.id == first.id }), start > 0 {
            let nextStart = start <= macLoadPageItemCount ? 0 : macPageStart(in: items, before: start)
            macHistoryStartID = items[nextStart].id
            return true
        }
        let firstID = macVisibleItems.first?.id
        let oldest = store.oldestSequence
        await store.loadEarlier()
        let updated = displayTimelineItems
        if let firstID, let start = updated.firstIndex(where: { $0.id == firstID }) {
            let nextStart = start <= macLoadPageItemCount ? 0 : macPageStart(in: updated, before: start)
            macHistoryStartID = updated[nextStart].id
        }
        return store.oldestSequence < oldest
    }
    #else
    private var displayTimelineItems: [ConversationTimelineItem] {
        ConversationMessagePolicy.visibleTimelineItems(
            from: store.timelineItems,
            showAgentActivity: showAgentActivity,
            autoCollapseCompletedTurns: autoCollapseCompletedTurns,
            expandedTurnKeys: store.expandedTurnKeys,
            isAssistantWorking: store.isAssistantWorking || sessionMarker == .working,
            hasPendingPrompts: !store.prompts.isEmpty
        )
    }
    #endif
    /// Host-decided activity dot (waiting/working/recent); the activity footer
    /// follows it. Red unread is an independent overlay and never passed here.
    var sessionMarker: SessionPresentation.StatusMarker? = nil
    var isConnected = true
    var isSending = false
    var scrollToLatestRequest = 0
    /// 下拉进度（0..1）：ChatScrollView 经 Binding 回传，header 进度环用。
    /// nil = 未触碰（只显示箭头）；加载中由 isLoading 接管，不叠进度环。
    @Binding var loadEarlierPullProgress: Double?
    @State private var historyRequested = false
    @State private var promptSubmission = 0
    /// Outside jump requests (Your prompts) may target rows not loaded yet.
    @Binding var scrollToMessageID: String?
    /// Request that refused a composer send: its card shows the quiet hint.
    var blockedQuestionRequestID: String? = nil
    var showAgentActivity: Bool = ChatDisplayPreferences.showAgentActivityDefault
    var autoCollapseCompletedTurns: Bool = ChatDisplayPreferences.autoCollapseCompletedTurnsDefault
    /// The same request once its row is loaded; the scroll view consumes it.
    @State private var revealedMessageID: String?
    #if os(iOS)
    private struct ExpandedMessageTarget: Identifiable, Equatable {
        let seq: Int
        let snapshot: RichMessage
        var id: Int { seq }
    }
    @State private var expandedMessageTarget: ExpandedMessageTarget?
    @State private var pendingExpandedFileOpen: (seq: Int, link: ChatFileLink)?
    @State private var pendingExpandedDiagram: ChatDiagramInspection?
    @Environment(\.chatFileLoader) private var fileLoader
    #endif
    var onQuestionSubmit: ((String, [NativeQuestionAnswer]) -> Void)?
    var onRetryMessage: ((RichMessage) -> Void)?

    /// Identity of the retained Mac text network, for row equality. Nil
    /// outside Mac panes (and on iOS), where rows have no shared network.
    private var textDocumentID: ObjectIdentifier? {
#if os(macOS)
        textDocument.map(ObjectIdentifier.init)
#else
        nil
#endif
    }

    init(
        store: ConversationStore,
        runtimeID: String? = nil,
        sessionTitle: String = "",
        sessionMarker: SessionPresentation.StatusMarker? = nil,
        isConnected: Bool = true,
        isSending: Bool = false,
        scrollToLatestRequest: Int = 0,
        loadEarlierPullProgress: Binding<Double?> = .constant(nil),
        scrollToMessageID: Binding<String?> = .constant(nil),
        blockedQuestionRequestID: String? = nil,
        showAgentActivity: Bool = ChatDisplayPreferences.showAgentActivityDefault,
        autoCollapseCompletedTurns: Bool = ChatDisplayPreferences.autoCollapseCompletedTurnsDefault,
        onQuestionSubmit: ((String, [NativeQuestionAnswer]) -> Void)? = nil,
        onRetryMessage: ((RichMessage) -> Void)? = nil
    ) {
        self.store = store
        self.runtimeID = runtimeID
        self.sessionTitle = sessionTitle
        self.sessionMarker = sessionMarker
        self.isConnected = isConnected
        self.isSending = isSending
        self.scrollToLatestRequest = scrollToLatestRequest
        self._loadEarlierPullProgress = loadEarlierPullProgress
        self._scrollToMessageID = scrollToMessageID
        self.blockedQuestionRequestID = blockedQuestionRequestID
        self.showAgentActivity = showAgentActivity
        self.autoCollapseCompletedTurns = autoCollapseCompletedTurns
        self.onQuestionSubmit = onQuestionSubmit
        self.onRetryMessage = onRetryMessage
    }

    var body: some View {
        conversationBody
            .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
            .background { SessionIdentityBackground(title: sessionTitle) }
            .background(Palette.pageCanvas)
            .task(id: historyRequested) {
                guard historyRequested else { return }
                await store.loadEarlier()
                historyRequested = false
            }
            .onDisappear { historyRequested = false }
            .onChange(of: scrollToMessageID, initial: true) { _, messageID in
                guard let messageID else { return }
                scrollToMessageID = nil
                Task { await reveal(messageID) }
            }
            #if os(iOS)
            .fullScreenCover(item: $expandedMessageTarget, onDismiss: {
                if let fileOpen = pendingExpandedFileOpen {
                    pendingExpandedFileOpen = nil
                    fileLoader?.open(seq: fileOpen.seq, link: fileOpen.link)
                }
                if let diagram = pendingExpandedDiagram {
                    pendingExpandedDiagram = nil
                    imageLoader?.diagrams.inspection = diagram
                }
            }) { target in
                let liveMessage = store.visibleMessages.first(where: { $0.seq == target.seq }) ?? target.snapshot
                FullScreenMessageView(
                    message: liveMessage,
                    runtimeID: runtimeID,
                    onDismiss: { expandedMessageTarget = nil },
                    onOpenFileLink: { seq, link in
                        pendingExpandedFileOpen = (seq, link)
                        expandedMessageTarget = nil
                    },
                    onOpenDiagramInspection: { inspection in
                        pendingExpandedDiagram = inspection
                        expandedMessageTarget = nil
                    }
                )
                .environment(\.sessionTextScale, sessionTextScale)
                .environment(\.chatImageLoader, imageLoader)
                .environment(\.chatFileLoader, fileLoader)
            }
            #endif
            #if os(macOS)
            .task(id: ObjectIdentifier(store)) {
                let textsToPreparse = store.timelineItems
                    .suffix(macAutoPrepItemLimit)
                    .reversed()
                    .compactMap { item -> String? in
                        guard case .message(let message, _) = item,
                              let body = message.chatBodyText, !body.isEmpty else { return nil }
                        return body
                    }
                let preParseTask = Task.detached(priority: .utility) {
                    for text in textsToPreparse {
                        if Task.isCancelled { break }
                        _ = ChatMarkdown.attributed(text)
                    }
                }
                defer { preParseTask.cancel() }

                let jobID = UUID()
                let lifetime = paneLifetime
                await MacConversationPrepScheduler.shared.run(id: jobID) {
                    guard !Task.isCancelled,
                          macHistoryStartID == nil,
                          !macPreparedToTimelineStart,
                          lifetime?.isPresented ?? true else { return false }
                    let items = displayTimelineItems
                    guard !items.isEmpty else { return false }
                    let fastStart = macPageStart(in: items, before: items.count,
                                                 maxItems: macFastOpenItemCount, maxBytes: macFastOpenByteBudget)
                    let targetStart = max(0, items.count - macAutoPrepItemLimit)
                    let targetExtra = max(0, fastStart - targetStart)
                    let currentExtra = max(0, macPreparedCount - macFastOpenItemCount)
                    guard currentExtra < targetExtra else {
                        macPreparedToTimelineStart = true
                        return false
                    }
                    let currentStart = max(targetStart, fastStart - currentExtra)
                    let budgetedStart = macPageStart(in: items, before: currentStart,
                                                     maxItems: macPrepStepItems, maxBytes: macPrepStepByteBudget)
                    let step = max(2, currentStart - budgetedStart)
                    let nextExtra = min(targetExtra, currentExtra + step)
                    macPreparedCount = macFastOpenItemCount + nextExtra
                    if nextExtra >= targetExtra {
                        macPreparedToTimelineStart = true
                        return false
                    }
                    return true
                }
            }
            .onChange(of: showAgentActivity) { _, _ in
                if let id = macHistoryStartID, !displayTimelineItems.contains(where: { $0.id == id }) {
                    macHistoryStartID = nil
                }
            }
            .onChange(of: autoCollapseCompletedTurns) { _, _ in
                if let id = macHistoryStartID, !displayTimelineItems.contains(where: { $0.id == id }) {
                    macHistoryStartID = nil
                }
            }
            #endif
    }

    /// Pages earlier until a requested message is loaded, then scrolls to it.
    private func reveal(_ messageID: String) async {
        let prefix = "message-"
        if !store.timelineItems.contains(where: { $0.id == messageID }),
           messageID.hasPrefix(prefix),
           let seq = Int(messageID.dropFirst(prefix.count)), seq > 0 {
            await store.loadEarlier(through: seq)
        }
        // If target message is inside a collapsed turn fold, expand that turn so it becomes visible.
        if messageID.hasPrefix(prefix),
           let seq = Int(messageID.dropFirst(prefix.count)), seq > 0 {
            for item in displayTimelineItems {
                if case .turnFold(let summary, let isExpanded) = item,
                   !isExpanded,
                   summary.sourceSeqs.contains(seq) {
                    store.expandedTurnKeys.insert(summary.turnKey)
                    break
                }
            }
        }
        #if os(macOS)
        // Only widen the window: trimming rows above an already visible target
        // moves the reader once before the jump lands (a two-step jump).
        let items = displayTimelineItems
        if let index = items.firstIndex(where: { $0.id == messageID }),
           let first = macVisibleItems.first,
           let start = items.firstIndex(where: { $0.id == first.id }),
           index - 1 < start {
            macHistoryStartID = items[max(0, index - 1)].id
        }
        #endif
        revealedMessageID = messageID
    }

    @ViewBuilder
    private var conversationBody: some View {
        Group {
            if let loadError = store.loadError, store.visibleMessages.isEmpty {
                ContentUnavailableView {
                    Label("chat.load_failed.title", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("action.retry") {
                        Task { await store.retry() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.accent)
                }
                .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isLoading, store.visibleMessages.isEmpty {
                ZStack {
                    ProgressView()
                }
                .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("chat.loading")
            } else if displayTimelineItems.isEmpty,
                      store.prompts.isEmpty,
                      !store.hasMoreHistory,
                      (store.timelineItems.isEmpty || activityState == nil) {
                ContentUnavailableView {
                    Label("chat.empty.title", systemImage: "bubble.left")
                }
                .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                messageList
            }
        }
    }

    private var messageList: some View {
        let allItems = displayTimelineItems
        #if os(macOS)
        let items = macVisibleItems
        #else
        let items = allItems
        #endif
        var localCalendar = calendar
        localCalendar.timeZone = timeZone
        let timeSeparators = ConversationTimePolicy.separators(
            for: allItems, messages: store.visibleMessages, calendar: localCalendar
        )
        let activity = activityState
        #if os(macOS)
        var revisionsBySeq: [Int: Int] = [:]
        var referencesBySeq: [Int: [ChatImageReference]] = [:]
        revisionsBySeq.reserveCapacity(items.count)
        referencesBySeq.reserveCapacity(items.count)
        for item in items {
            guard case .message(let message, _) = item else { continue }
            let refs = message.text.map(ChatImageReferenceCache.references(in:)) ?? []
            if !refs.isEmpty { referencesBySeq[message.seq] = refs }
            revisionsBySeq[message.seq] = mediaRevision(message: message, references: refs)
        }
        return macConversation(
            items: items,
            separators: timeSeparators,
            activity: activity,
            mediaRevisions: revisionsBySeq,
            imageReferences: referencesBySeq
        )
            .modifier(MacConversationTextSelection(
                identity: ObjectIdentifier(store),
                messages: items.compactMap { item in
                    if case .message(let message, _) = item { return message }
                    return nil
                },
                documentOverride: textDocument,
                renderText: { text, seq in
                    imageLoader?.rendered(text: text, dark: colorScheme == .dark, seq: seq) ?? ChatMarkdown.attributed(text)
                },
                mediaRevisions: revisionsBySeq
            ))
        #else
        // The activity cue renders below the question card, so it is the true bottom.
        let latestID: String? = activity != nil
            ? "activity"
            : (store.prompts.isEmpty ? items.last?.id : "prompts")
        return ChatScrollView(
            scrollToLatestRequest: scrollToLatestRequest + promptSubmission,
            latestID: latestID,
            scrollToMessageID: $revealedMessageID,
            onPullToLoadEarlier: store.hasMoreHistory ? {
                let oldest = store.oldestSequence
                await store.loadEarlier()
                return store.oldestSequence < oldest
            } : nil,
            pullProgress: $loadEarlierPullProgress,
            header: {
                if let loadError = store.loadError {
                    loadErrorLabel(loadError)
                }
                if store.hasMoreHistory {
                    ChatLoadEarlierButton(
                        pullProgress: loadEarlierPullProgress,
                        isLoading: store.isLoadingHistory
                    ) {
                        historyRequested = true
                    }
                }
            }
        ) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                timelineRow(item, separator: timeSeparators[item.id],
                            gap: ChatTimelineRhythm.leadingGap(before: index, in: items))
                    .id(item.id)
            }

            if !store.prompts.isEmpty {
                promptsCard(promptsState)
                    .id("prompts")
            }

            // 运行中跳动小点：只在有正文时间线底部出现，loading/空态不长条；顶栏不再重复运行状态。
            if let activity {
                activityRow(activity)
                    .id("activity")
            }
        }
        #endif
    }

    private func loadErrorLabel(_ loadError: String) -> some View {
        Label(loadError, systemImage: "exclamationmark.triangle")
            .interfaceFont(.footnote)
            .foregroundStyle(.secondary)
            .interfaceFrame(maxWidth: .infinity)
    }

    @Environment(\.chatImageLoader) private var imageLoader

    private func mediaRevision(_ item: ConversationTimelineItem) -> Int {
        guard case .message(let message, _) = item else { return 0 }
        let refs = message.text.map(ChatImageReferenceCache.references(in:)) ?? []
        return mediaRevision(message: message, references: refs)
    }

    private func mediaRevision(message: RichMessage, references: [ChatImageReference]) -> Int {
        guard let text = message.text else { return 0 }
        let diagrams = imageLoader?.diagrams.revision(text: text, dark: colorScheme == .dark) ?? 0
        // Only messages with explicit images need to re-render when a preview
        // arrives; mention-only messages observe mentionRevision so resolving a
        // real mentioned image upgrades only that row out of pure-AppKit mode.
        var hasExplicit = text.contains("![") || text.contains("<img")
            || (message.seq > 0 && imageLoader?.hasTrackedInlineImages(seq: message.seq) == true)
        var hasMention = false
        for ref in references {
            switch ref.kind {
            case .explicit: hasExplicit = true
            case .mention: hasMention = true
            }
        }
        var rev = diagrams
        let hasUserAttachments = message.role.lowercased() == "user"
            && HostPasteAttachment.hasAttachments(in: text)
        let hasResolvedMention = hasMention && message.seq > 0
            && imageLoader?.hasResolvedMentionImage(seq: message.seq, references: references) == true
        if hasExplicit || hasUserAttachments || hasMention {
            rev = rev &+ (imageLoader != nil ? 1 : 0)
            rev = rev &+ (imageLoader?.isAvailable == true ? 2 : 0)
            rev = rev &+ ((imageLoader?.clientGeneration ?? 0) &* 31)
        }
        if hasExplicit || hasUserAttachments || hasResolvedMention {
            rev = rev &+ (imageLoader?.revision ?? 0)
        }
        if hasMention { rev = rev &+ ((imageLoader?.mentionRevision ?? 0) &* 131) }
        return rev
    }

    private func timelineRow(_ item: ConversationTimelineItem, separator: Date?, gap: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let separator {
                ChatTimeSeparator(date: separator)
            }
            switch item {
            case .message(let message, _):
                MessageBubbleView(
                    message: message,
                    runtimeID: runtimeID,
                    // An attachment-only send has no text to resend: a retry
                    // tap would rebuild nothing, so the bubble shows the cause
                    // without a dead button.
                    onRetry: message.text?.isEmpty == false
                        ? { onRetryMessage?(message) } : nil,
                    onExpand: {
                        #if os(iOS)
                        guard message.role.lowercased() != "user" else { return nil }
                        return { expandedMessageTarget = ExpandedMessageTarget(seq: message.seq, snapshot: message) }
                        #else
                        return nil
                        #endif
                    }(),
                    interfaceScale: interfaceScale,
                    sessionTextScale: sessionTextScale,
                    colorScheme: colorScheme,
                    bubbleTextCap: MessageBubbleLayout.defaultBubbleCap,
                    selectionDocumentID: textDocumentID,
                    mediaRevision: mediaRevision(item)
                )
            case .toolGroup(_, let sourceSeqs, let tools, _):
                ToolActivityView(
                    tools: tools,
                    sourceSeqs: sourceSeqs,
                    runtimeID: runtimeID,
                    onNeedDetails: { await store.fetchToolDetails(sourceSeqs: $0) },
                    detailSourceID: ObjectIdentifier(store),
                    interfaceScale: interfaceScale,
                    sessionTextScale: sessionTextScale,
                    colorScheme: colorScheme
                )
            case .turnFold(let summary, let isExpanded):
                TurnFoldToggleView(
                    summary: summary,
                    isExpanded: isExpanded,
                    onToggle: { store.toggleTurnFold(summary.turnKey) },
                    interfaceScale: interfaceScale,
                    sessionTextScale: sessionTextScale,
                    colorScheme: colorScheme
                )
            case .turnFoldCollapse(let summary):
                TurnFoldCollapseButtonView(
                    turnKey: summary.turnKey,
                    onCollapse: { store.toggleTurnFold(summary.turnKey) },
                    interfaceScale: interfaceScale,
                    sessionTextScale: sessionTextScale,
                    colorScheme: colorScheme
                )
            }
        }
        .interfacePadding(.top, gap)
    }

    private var promptsState: ChatPromptsCardState {
        ChatPromptsCardState(
            prompts: store.prompts, isConnected: isConnected, isSending: isSending,
            showsBlockedHint: showsBlockedHint, submissionState: store.questionSubmissionState
        )
    }

    private func promptsCard(_ state: ChatPromptsCardState) -> some View {
        AnswerOptionsView(
            prompts: state.prompts,
            isConnected: state.isConnected,
            isBusy: state.isSending,
            showsBlockedHint: state.showsBlockedHint,
            submissionState: state.submissionState,
            onSubmit: submitQuestion
        )
    }

    private func activityRow(_ activity: ChatActivityState) -> some View {
        ChatActivityFooter(state: activity)
            .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            .interfacePadding(.top, Space.xs)
    }

    #if os(macOS)
    /// Rows in reading order, with every input that changes their rendering.
    private func macRows(
        items: [ConversationTimelineItem],
        separators: [String: Date],
        activity: ChatActivityState?,
        mediaRevisions: [Int: Int],
        imageReferences: [Int: [ChatImageReference]]
    ) -> [MacConversationRow] {
        var rows: [MacConversationRow] = []
        rows.reserveCapacity(items.count + 4)
        if let loadError = store.loadError {
            rows.append(MacConversationRow(id: "load-error", value: .loadError(loadError)))
        }
        if macHasHiddenHistory || store.hasMoreHistory {
            // Owner correction 2026-10-11: no Load earlier control on the Mac.
            // Reaching the top loads by itself; the reserved row only shows
            // progress and keeps its height so nothing shifts.
            rows.append(MacConversationRow(id: "earlier-history",
                                           value: .earlierHistory(isLoading: store.isLoadingHistory)))
        }
        var localCalendar = calendar
        localCalendar.timeZone = timeZone
        for (index, item) in items.enumerated() {
            let revision: Int
            let gap = ChatTimelineRhythm.leadingGap(before: index, in: items)
            let separator = separators[item.id]
            let nativeMessage: MacNativeMessageDescriptor?
            if case .message(let message, _) = item {
                revision = mediaRevisions[message.seq] ?? 0
                nativeMessage = nativeMessageDescriptor(
                    for: message,
                    references: imageReferences[message.seq] ?? [],
                    separator: separator,
                    gap: gap,
                    calendar: localCalendar
                )
            } else {
                revision = 0
                nativeMessage = nil
            }
            rows.append(MacConversationRow(
                id: item.id,
                value: .timeline(item, separator: separator, gap: gap),
                mediaRevision: revision,
                nativeMessage: nativeMessage
            ))
        }
        if !store.prompts.isEmpty {
            rows.append(MacConversationRow(id: "prompts", value: .prompts(promptsState)))
        }
        if let activity {
            rows.append(MacConversationRow(id: "activity", value: .activity(activity)))
        }
        return rows
    }

    @ViewBuilder
    private func macRowContent(_ row: MacConversationRow) -> some View {
        switch row.value {
        case .loadError(let message):
            loadErrorLabel(message)
        case .earlierHistory(let isLoading):
            ChatEarlierHistoryProgress(isLoading: isLoading)
        case .timeline(let item, let separator, let gap):
            timelineRow(item, separator: separator, gap: gap)
        case .prompts(let state):
            promptsCard(state)
        case .activity(let activity):
            activityRow(activity)
        }
    }

    private func nativeMessageDescriptor(
        for message: RichMessage,
        references: [ChatImageReference],
        separator: Date?,
        gap: CGFloat,
        calendar localCalendar: Calendar
    ) -> MacNativeMessageDescriptor? {
        guard let body = message.chatBodyText, !body.allSatisfy(\.isWhitespace) else { return nil }
        let isUser = message.role.lowercased() == "user"
        let isFailedUser = isUser && (message.delivery == .failed || message.delivery == .needsReview)
        guard !isFailedUser, !message.hasLocalImages, message.localFiles.isEmpty else { return nil }
        // Native text cells prepare media from copySource, which intentionally
        // omits the host paths. Mount the tile row with the raw message instead.
        if isUser, HostPasteAttachment.hasAttachments(in: message.text) { return nil }
        if message.seq > 0,
           references.contains(where: { $0.kind == .mention }),
           imageLoader?.hasResolvedMentionImage(seq: message.seq, references: references) == true {
            return nil
        }
        let sepLabel = separator.map {
            ConversationTimePolicy.label(
                for: $0, now: CalendarDayClock.shared.today,
                locale: locale, calendar: localCalendar, timeZone: timeZone
            )
        }
        let sepA11y = separator.map {
            $0.formatted(.dateTime.year().month().day().hour().minute())
        }
        return MacNativeMessageDescriptor(
            seq: message.seq,
            isUser: isUser,
            copySource: body,
            separatorLabel: sepLabel,
            separatorAccessibilityLabel: sepA11y,
            gap: gap,
            isStreaming: message.isStreaming,
            copyAlwaysVisible: MessageCopyInspection.alwaysVisible
        )
    }

    private func macConversation(
        items: [ConversationTimelineItem],
        separators: [String: Date],
        activity: ChatActivityState?,
        mediaRevisions: [Int: Int],
        imageReferences: [Int: [ChatImageReference]]
    ) -> some View {
        let loader = imageLoader
        let isDark = colorScheme == .dark
        return MacConversationScroller(
            rows: macRows(
                items: items,
                separators: separators,
                activity: activity,
                mediaRevisions: mediaRevisions,
                imageReferences: imageReferences
            ),
            renderKey: MacConversationRenderKey(
                interfaceScale: interfaceScale, sessionTextScale: sessionTextScale,
                colorScheme: colorScheme, runtimeID: runtimeID, document: textDocumentID,
                imageLoader: imageLoader.map(ObjectIdentifier.init),
                mediaAvailable: imageLoader?.isAvailable == true,
                mediaGeneration: imageLoader?.clientGeneration ?? 0
            ),
            rowContent: { AnyView(macRowContent($0)) },
            prepSettled: macPreparedToTimelineStart,
            scrollToLatestRequest: scrollToLatestRequest + promptSubmission,
            scrollToMessageID: $revealedMessageID,
            onLoadEarlier: macHasHiddenHistory || store.hasMoreHistory ? {
                await macLoadEarlier()
            } : nil,
            onFollowChange: { follows in
                if !follows, macHistoryStartID == nil {
                    macHistoryStartID = macVisibleItems.first?.id
                }
            },
            onPrepareMedia: loader == nil ? nil : { seq, body in
                Task { @MainActor in
                    await loader?.diagrams.prepare(text: body, dark: isDark)
                    if seq > 0 {
                        await loader?.prepareImages(in: body, seq: seq)
                        await loader?.prepareMentionImages(in: body, seq: seq)
                    }
                }
            }
        )
    }
    #endif

    /// 对话流底部的安静提示。loading 与空态走别的分支，这里只处理 messageList。
    private var activityState: ChatActivityState? {
        ChatActivityState.resolve(store: store, connected: isConnected, marker: sessionMarker)
    }

    /// The refused send targets the currently open request; any other value
    /// (including a cleared request) hides the hint without extra state.
    private var showsBlockedHint: Bool {
        guard let blocked = blockedQuestionRequestID,
              let current = store.prompts.first?.requestID
        else { return false }
        return blocked == current
    }

    private func submitQuestion(_ requestID: String, answers: [NativeQuestionAnswer]) {
        guard isConnected, !isSending else { return }
        promptSubmission += 1
        if let onQuestionSubmit {
            onQuestionSubmit(requestID, answers)
        } else {
            Task { await store.submitQuestion(requestID: requestID, answers: answers) }
        }
    }
}

/// Quiet text control. Must not use the accent-tinted bordered capsule — that
/// reads as another user bubble and collides with the first message.
/// A stable icon slot avoids jumps; minimum height still permits Dynamic Type.
#if os(macOS)
/// Serializes incremental older-row preparation across all open Mac panes so
/// multi-pane cold opens prepare 2 offscreen rows per turn instead of piling
/// up simultaneous bulk reloads on the main actor.
@MainActor
private final class MacConversationPrepScheduler {
    static let shared = MacConversationPrepScheduler()

    private struct Job {
        let id: UUID
        let step: () -> Bool
        let finish: () -> Void
    }

    private var queue: [Job] = []
    private var draining = false

    func run(id: UUID, step: @escaping () -> Bool) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.append(Job(id: id, step: step, finish: { continuation.resume() }))
                startDrainIfNeeded()
            }
        } onCancel: {
            Task { @MainActor in
                self.cancel(id: id)
            }
        }
    }

    private func cancel(id: UUID) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            let job = queue.remove(at: index)
            job.finish()
        }
    }

    private func startDrainIfNeeded() {
        guard !draining else { return }
        draining = true
        Task { @MainActor in
            // Let the initial switch frame display cleanly before preparing offscreen rows.
            try? await Task.sleep(for: .milliseconds(32))
            while !queue.isEmpty {
                let job = queue.removeFirst()
                let hasMore = job.step()
                if hasMore {
                    queue.append(job)
                } else {
                    job.finish()
                }
                // Give the run loop one frame slice between 2-row offscreen batches
                // so clicks, scrolling, and display commits stay responsive.
                try? await Task.sleep(for: .milliseconds(16))
            }
            draining = false
        }
    }
}

/// Top row of a conversation with older history: empty at rest, a small
/// progress indicator while the next page loads.
private struct ChatEarlierHistoryProgress: View {
    var isLoading: Bool

    var body: some View {
        ZStack {
            if isLoading {
                ProgressView()
                    .interfaceControlSize(.small)
                    .transition(.opacity)
            }
        }
        .interfaceFrame(maxWidth: .infinity)
        .interfaceFrame(height: ChatLoadEarlierLayout.height)
        .accessibilityElement()
        .accessibilityLabel(isLoading ? Text("chat.loading_earlier") : Text(""))
        .accessibilityHidden(!isLoading)
    }
}
#endif

private struct ChatLoadEarlierButton: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 = idle, 1 = release-to-load. Driven by the pull gesture; nil = tap button.
    var pullProgress: Double? = nil
    var isLoading: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xs * interfaceScale) {
                loadIndicator
                    .interfaceFrame(width: 20, height: 20)
                    .animation(reduceMotion ? nil : .easeOut(duration: Motion.pressDuration), value: isLoading)
                    .accessibilityHidden(true)
                Text("chat.load_earlier")
                    .interfaceFont(.subheadline.weight(.medium))
            }
            .interfaceFrame(maxWidth: .infinity)
            .interfaceFrame(minHeight: ChatLoadEarlierLayout.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(.secondary)
        .tint(.secondary)
        .disabled(isLoading)
        .accessibilityIdentifier("chat.load_earlier")
        .accessibilityValue(isLoading ? Text("chat.loading_earlier") : Text(""))

    }

    @ViewBuilder
    private var loadIndicator: some View {
        if isLoading {
            ProgressView()
                .interfaceControlSize(.small)
                .transition(.opacity)
        } else if let progress = pullProgress, progress > 0 {
            ZStack {
                Circle().stroke(.secondary.opacity(0.2), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .interfacePadding(2)
            .transition(.opacity)
        } else {
            Image(systemName: "arrow.up")
                .interfaceFont(.subheadline.weight(.medium))
                .transition(.opacity)
        }
    }
}

/// Minimum hit area; the label may grow with accessibility text.
enum ChatLoadEarlierLayout {
    static let height: CGFloat = 44
}
