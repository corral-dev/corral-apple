import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct SessionModeRequest: Equatable {
    let id: Int
    let mode: SessionDetailMode
}

#if os(macOS)
private struct MacSessionTextScaleOverrideKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var macSessionTextScaleOverride: CGFloat? {
        get { self[MacSessionTextScaleOverrideKey.self] }
        set { self[MacSessionTextScaleOverrideKey.self] = newValue }
    }
}
#endif

#if os(macOS)
extension EnvironmentValues {
    /// True when `MacPaneView` hosts `MacImageLightboxOverlay` above the pane's
    /// floating `Your prompts` card so the lightbox is never clipped or occluded.
    @Entry var macLightboxHostedByPane = false
}
#endif

struct SessionDetailView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    #if os(macOS)
    @Environment(\.macLightboxHostedByPane) private var macLightboxHostedByPane
    #endif
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var sessionColorScheme
    #if os(macOS)
    @Environment(\.macSessionTextScaleOverride) private var macSessionTextScaleOverride
    #endif
    #if os(iOS)
    @Environment(\.colorScheme) private var colorScheme
    #endif

    private let fallbackSession: SessionSummary
    private let sessionKey: String
    private let metadataStore: SessionListStore?

    /// Resolves through the host-scoped metadata store using per-session
    /// observation so title/status updates for this session repaint immediately
    /// without waking unrelated dormant retained panes.
    private var session: SessionSummary {
        guard let metadataStore else { return fallbackSession }
        return metadataStore.observedSession(for: sessionKey) ?? fallbackSession
    }

    init(
        session: SessionSummary,
        autoFocusComposer: Bool = false,
        initialMode: SessionDetailMode = .chat,
        modeRequest: SessionModeRequest? = nil,
        onModeChange: ((SessionDetailMode) -> Void)? = nil,
        metadataStore: SessionListStore? = nil,
        injectedStore: ConversationStore? = nil,
        injectedImageLoader: ChatImageLoader? = nil,
        composerFocusRequest: Int = 0,
        onComposerFocusChange: ((Bool) -> Void)? = nil,
        scrollRequest: ChatScrollRequest? = nil,
        composerInsertRequest: ComposerInsertRequest? = nil,
        externalScrollToLatestRequest: Int = 0,
        onDidCreateSession: ((SessionSummary) -> Void)? = nil,
        onPin: (() -> Void)? = nil,
        onStop: (() async throws -> Void)? = nil,
        onDelete: ((SessionSummary) -> Void)? = nil
    ) {
        self.injectedStore = injectedStore
        _conversationStore = State(initialValue: injectedStore)
        _imageLoader = State(initialValue: injectedImageLoader)
        self.composerFocusRequest = composerFocusRequest
        self.onComposerFocusChange = onComposerFocusChange
        self.scrollRequest = scrollRequest
        self.composerInsertRequest = composerInsertRequest
        self.externalScrollToLatestRequest = externalScrollToLatestRequest
        fallbackSession = session
        sessionKey = session.key
        self.metadataStore = metadataStore
        self.autoFocusComposer = autoFocusComposer
        self.modeRequest = modeRequest
        self.onModeChange = onModeChange
        self.onDidCreateSession = onDidCreateSession
        self.onPin = onPin
        self.onStop = onStop
        self.onDelete = onDelete
        _pane = State(initialValue: initialMode)
        _visitedTerminal = State(initialValue: initialMode == .terminal)
    }
    /// New-session path: focus the composer once after appear.
    var autoFocusComposer = false
    var modeRequest: SessionModeRequest? = nil
    var onModeChange: ((SessionDetailMode) -> Void)? = nil
    /// A conversation owned by the container (a Mac pane keeps it alive across
    /// chat/terminal switches and feeds its prompts panel). The container starts
    /// and stops it; this view only renders and sends through it.
    var injectedStore: ConversationStore? = nil
    /// Mac pane selection: non-zero moves the caret into this composer.
    var composerFocusRequest = 0
    var onComposerFocusChange: ((Bool) -> Void)? = nil
    /// Mac prompts panel: scroll the conversation to one message.
    var scrollRequest: ChatScrollRequest? = nil
    /// Mac prompts panel: insert a prompt's text into the composer draft.
    var composerInsertRequest: ComposerInsertRequest? = nil
    /// Mac prompts card's last row: an owned counter that returns the pane to
    /// the latest position. iOS keeps its chat-level button (owner 2026-10-25).
    var externalScrollToLatestRequest = 0
    /// 复制/接力成功后的新会话：列表页负责落盘并推进，详情页只上报。
    var onDidCreateSession: ((SessionSummary) -> Void)? = nil
    var onPin: (() -> Void)? = nil
    var onStop: (() async throws -> Void)? = nil
    var onDelete: ((SessionSummary) -> Void)? = nil
    @State private var pane: SessionDetailMode = .chat
    @State private var transientNotice: TransientNotice?
    @State private var transientNoticeTask: Task<Void, Never>?

    private enum TransientNotice: Equatable {
        case exporting
        case exported
        case stopping
        case stopped
        case copiedLink
        case copiedCorralID
        case copiedPath
        case copiedPrompt
        case copiedAllPrompts

        var isBusy: Bool {
            switch self {
            case .exporting, .stopping: true
            case .exported, .stopped, .copiedLink, .copiedCorralID, .copiedPath, .copiedPrompt, .copiedAllPrompts: false
            }
        }

        var titleKey: LocalizedStringKey {
            switch self {
            case .exporting: "mac.session.exporting"
            case .exported: "mac.session.exported"
            case .stopping: "sessions.status.stopping"
            case .stopped: "sessions.status.stopped"
            case .copiedLink: "session.actions.copied_link"
            case .copiedCorralID: "session.actions.copied_corral_id"
            case .copiedPath: "session.workspace.copied"
            case .copiedPrompt: "prompts.feedback.copied"
            case .copiedAllPrompts: "prompts.feedback.copied_all"
            }
        }
    }
    @State private var conversationStore: ConversationStore?
    @State private var imageLoader: ChatImageLoader?
    @State private var fileLoader: ChatFileLoader?
    @State private var visitedTerminal = false
    #if os(iOS)
    @State private var terminalSurfaceBackground: TerminalRGB?
    @State private var liveChatZoomScale: Double?
    #endif
    @State private var draft = ""
    @State private var draftAttachments: [DraftImageAttachment] = []
    @State private var draftFiles: [DraftFileAttachment] = []
    @State private var isSending = false
    @State private var isActionBusy = false
    @State private var isInterrupting = false
    @State private var restartFailed = false
    @State private var runtimeCatalog = RuntimeCatalog()
    @State private var scrollToLatestRequest = 0
    @State private var loadEarlierPullProgress: Double?
    @State private var composerError: String?
    @State private var hapticScope = HapticScope()
    @State private var showUserPrompts = false
    @State private var showProjectTerminal = false
    @State private var attachedPlans: [PlannerSummary] = []
    @State private var showPlannerSheet = false
    @State private var scrollToMessageID: String?
    /// Request whose picker refused a composer send: its card shows the hint.
    @State private var blockedQuestionRequestID: String? = nil
    /// Prompt chosen in the Your prompts sheet, applied after the sheet closes.
    @State private var pendingPromptJump: String?
    /// The tapped terminal prompt row's status; the sheet stays open while it locates.
    @State private var promptStatus: TerminalPromptRowStatus?
    @State private var terminalPromptRequest: TerminalPromptRequest?
    @State private var draftHostID = ""
    @State private var didLoadDraft = false
    @State private var followUpDispatcherToken = UUID()
    // Skills are prefetched and cached on `ConversationStore` so `/` opens immediately.
    @State private var fileCompletionResults: [ComposerFileItem] = []
    @State private var selectedCompletionIndex = 0
    @State private var dismissedCompletionToken: String? = nil
    @State private var completionFetchTask: Task<Void, Never>? = nil
    @State private var isSwitchingModel = false
    #if DEBUG
    @State private var didSeedFollowUpInspection = false
    #endif

    var body: some View {
        ChatScreen {
            detailContent
        } composer: {
            if pane == .chat || !canShowAgentTerminal { composerStack }
        }
        .background(pageBackground)
        #if os(macOS)
        .overlay(alignment: .topTrailing) {
            if let primaryPlan = attachedPlans.first {
                Button {
                    showPlannerSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Plan · \(primaryPlan.passedNodes)/\(primaryPlan.nodeCount)")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.trailing, 14)
            }
        }
        .overlay {
            if !macLightboxHostedByPane, let lightbox = imageLoader?.macLightbox {
                MacImageLightboxOverlay(item: lightbox) {
                    imageLoader?.macLightbox = nil
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.14), value: imageLoader?.macLightbox?.id)
        #endif
        .environment(\.sessionTextScale, effectiveSessionTextScale)
        #if os(iOS)
        .modifier(TerminalScrollEdgeChrome(hidden: isShowingAgentTerminal))
        .modifier(TerminalNavigationBarChrome(isActive: isShowingAgentTerminal, colorScheme: activeTerminalChromeScheme))
        .navigationTitle(SessionPresentation.displayTitle(for: session))
        .inlineNavigationTitle()
        .navigationBarBackButtonHidden(false)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    showUserPrompts = true
                } label: {
                    sessionHeaderLabel
                }
                .buttonStyle(PressableButtonStyle())
                .environment(\.colorScheme, isShowingAgentTerminal ? activeTerminalChromeScheme : colorScheme)
                .accessibilityHint(Text("session.detail.user_prompts.open_hint"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    if let primaryPlan = attachedPlans.first {
                        Button {
                            showPlannerSheet = true
                        } label: {
                            Label(
                                "\(primaryPlan.passedNodes)/\(primaryPlan.nodeCount)",
                                systemImage: "point.3.connected.trianglepath.dotted"
                            )
                            .font(.caption.weight(.medium))
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                    actionsMenu
                }
            }
        }
        .fullScreenCover(isPresented: $showProjectTerminal) {
            ProjectTerminalScreen(project: session.cwd)
        }
        // iPad menu bar ⌘E, as on the Mac (owner request 2026-11-01).
        .focusedSceneValue(\.corralToggleSessionMode, canShowAgentTerminal ? CorralCommandAction(id: sessionKey) {
            selectDisplayMode(pane.toggled)
        } : nil)
        .focusedSceneValue(\.corralFocusedSessionMode, canShowAgentTerminal ? pane : nil)
        .focusedSceneValue(\.corralToggleVoiceInput, (!isReadOnly && !isShowingAgentTerminal) ? CorralCommandAction(id: "voice-\(sessionKey)") {
            VoiceInputPluginRegistry.shared.composerToggleRequest += 1
        } : nil)
        #if DEBUG
        // `-CorralInspectProjectTerminal`: open the project terminal once the host allows it.
        .onChange(of: canOpenProjectTerminal, initial: true) { _, allowed in
            if allowed, ProcessInfo.processInfo.arguments.contains("-CorralInspectProjectTerminal") {
                showProjectTerminal = true
            }
        }
        #endif
        .sheet(isPresented: $showUserPrompts, onDismiss: {
            if promptStatus?.kind == .locating {
                promptStatus = nil
                terminalPromptRequest = nil
            }
            // Jump once the sheet is gone, so the landing is seen, not hidden behind it.
            guard let pendingPromptJump else { return }
            self.pendingPromptJump = nil
            scrollToMessageID = pendingPromptJump
        }) {
            UserPromptsView(
                prompts: userPrompts,
                status: isShowingAgentTerminal ? promptStatus : nil,
                canInsertIntoComposer: !isReadOnly,
                onSelect: selectPrompt,
                onCopy: { prompt in
                    let text = UserPromptActions.copyableText(for: prompt)
                    guard !text.isEmpty else { return }
                    PlatformPasteboard.copy(text)
                    showTransientNotice(.copiedPrompt)
                },
                onInsertIntoComposer: { prompt in
                    let text = UserPromptActions.copyableText(for: prompt)
                    guard !text.isEmpty else { return }
                    if pane == .terminal { pane = .chat }
                    insertPromptIntoDraft(text)
                },
                onCopyAll: {
                    let all = UserPromptActions.copyAllText(from: userPrompts)
                    guard !all.isEmpty else { return }
                    PlatformPasteboard.copy(all)
                    showTransientNotice(.copiedAllPrompts)
                }
            )
            .environment(\.sessionTextScale, effectiveSessionTextScale)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
            .interactiveDismissDisabled(false)
        }
        .expiringPromptStatus($promptStatus)
        #endif
        .sheet(isPresented: $showPlannerSheet, onDismiss: {
            Task { await refreshAttachedPlans() }
        }) {
            PlannerSheetView(plans: attachedPlans) { sessionRef in
                Task { await openPlannerSession(sessionRef) }
            }
        }
        .task(id: "\(session.key)-\(isHostReady)-\(conversationStore?.visibleMessages.count ?? 0)") {
            await refreshAttachedPlans()
        }
        // First frame must already show the cached tail and draft: build them
        // synchronously on appear, never behind a network call (open-jump fix).
        .onAppear {
            prepareConversationIfNeeded()
            // Red dot clears on tap; a Mac pane (injected store) does its own.
            if injectedStore == nil { metadataStore?.markReadLocally(key: sessionKey) }
            registerFollowUpDispatcher()
            syncFollowUpSnapshot()
        }
        .task {
            let conv = prepareConversationIfNeeded()
            async let readMark: Void = injectedStore == nil ? conv.markRead() : ()
            async let chatStart: Void = startIfOwned(conv)
            await chatStart
            await readMark
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectFollowUpQueue"),
               !didSeedFollowUpInspection, !effectiveHostID.isEmpty {
                didSeedFollowUpInspection = true
                appModel.followUpQueue.replaceQueueForInspection(
                    hostID: effectiveHostID,
                    sessionKey: sessionKey,
                    items: [
                        FollowUpItem(
                            id: UUID(),
                            text: "Summarize the failing tests and propose the smallest safe fix.",
                            images: [],
                            files: [],
                            createdAt: Date()
                        ),
                        FollowUpItem(
                            id: UUID(),
                            text: "Run swift test after updating Package.swift and check every warning.",
                            images: [],
                            files: [StagedSendFile(id: UUID(), name: "Package.swift", data: Data("fixture".utf8))],
                            createdAt: Date()
                        ),
                    ]
                )
            }
            await inspectDeliveryIfRequested(conv)
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectFork"),
               ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] == sessionKey {
                await copySession()
            }
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectForkSend"),
               ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] == sessionKey {
                draft = "Reply exactly FORK_SYNC_OK."
                submitDraft(draft, [], [])
            }
#endif
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectLoadEarlier"),
               let firstID = conv.timelineItems.first?.id {
                scrollToMessageID = firstID
            }
#if os(iOS) && DEBUG
            await inspectPromptJumpIfRequested()
            await inspectTerminalPromptSheetIfRequested()
#endif
        }
        .onChange(of: draft) { _, newValue in
            persistDraft(newValue)
        }
        .onChange(of: mediaClientBindingKey, initial: true) { _, _ in
            bindMediaLoaders()
        }
        .onChange(of: currentFollowUpSnapshot, initial: true) { _, snapshot in
            guard !effectiveHostID.isEmpty else { return }
            appModel.followUpQueue.updateSnapshot(snapshot, hostID: effectiveHostID, sessionKey: sessionKey)
        }
        #if os(iOS)
        .task(id: runtimeCatalogClientID) {
            // Invalidate before starting: a cancelled predecessor may still be
            // unwinding its RPC when a ready replacement task begins.
            runtimeCatalog.reset()
            await loadRuntimes()
        }
        #endif
        .task(id: scrollRequest) {
            // A request made before this view existed (terminal → chat) waits
            // one frame for the timeline to lay out.
            guard let scrollRequest else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            scrollToMessageID = scrollRequest.messageID
        }
        .task(id: composerInsertRequest) {
            guard let composerInsertRequest else { return }
            insertPromptIntoDraft(composerInsertRequest.text)
        }
        .onChange(of: pane) { oldValue, newValue in
            if newValue == .terminal {
                visitedTerminal = true
                #if os(iOS)
                liveChatZoomScale = nil
                #endif
            } else {
                promptStatus = nil
                terminalPromptRequest = nil
                if oldValue == .terminal {
                    conversationStore?.refreshModelState(force: true)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                conversationStore?.refreshModelState(force: true)
                imageLoader?.retryTransientFailuresIfNeeded()
            }
        }
        .onChange(of: composerFocusRequest) { _, request in
            if request > 0 {
                conversationStore?.refreshModelState(force: true)
            }
        }
        .onChange(of: sessionKey) { oldKey, _ in
            #if os(iOS)
            terminalSurfaceBackground = nil
            #endif
            if !effectiveHostID.isEmpty {
                appModel.followUpQueue.unregisterMountedDispatcher(
                    token: followUpDispatcherToken,
                    hostID: effectiveHostID,
                    sessionKey: oldKey
                )
            }
            registerFollowUpDispatcher()
            syncFollowUpSnapshot()
        }
        .onChange(of: modeRequest) { _, request in
            guard let request else { return }
            if request.mode == .terminal { visitedTerminal = true }
            pane = request.mode
        }
        #if DEBUG
        .onChange(of: canShowAgentTerminal, initial: true) { _, allowed in
            if allowed, ProcessInfo.processInfo.arguments.contains("-CorralInspectAgentTerminal") {
                visitedTerminal = true
                pane = .terminal
            }
        }
        #endif
        .hapticScope(hapticScope)
        .onDisappear {
            #if os(iOS)
            liveChatZoomScale = nil
            #endif
            persistDraft(draft)
            if !effectiveHostID.isEmpty {
                appModel.followUpQueue.unregisterMountedDispatcher(
                    token: followUpDispatcherToken,
                    hostID: effectiveHostID,
                    sessionKey: sessionKey
                )
            }
            fileLoader?.cancelActiveDownload()
            transientNoticeTask?.cancel()
            transientNoticeTask = nil
            let owned = injectedStore == nil ? conversationStore : nil
            Task {
                await owned?.stop()
            }
        }
    }


    #if os(iOS)
    /// Project terminal: a full pairing to a host that runs project shells.
    /// Independent of per-session agent terminal switching.
    private var canOpenProjectTerminal: Bool {
        appModel.client?.hostCapabilities.projectShell == true
            && !SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
    }
    #endif

    private var actionsMenu: some View {
        SessionActionsMenuView(
            session: session,
            hostID: appModel.selectedHost?.hostID,
            runtimes: runtimeCatalog.isLoaded ? runtimeCatalog.runtimes : appModel.connectedRuntimes,
            runtimesLoaded: runtimeCatalog.isLoaded || appModel.client?.hostRuntimeCatalog != nil,
            runtimesLoading: runtimeCatalog.isLoading,
            runtimesError: runtimeCatalog.errorMessage,
            onRetryRuntimes: { Task { await loadRuntimes(retry: true) } },
            access: appModel.connectedAccess,
            clientReady: isHostReady,
            isBusy: isSending || isActionBusy,
            supportsExport: appModel.client?.hostCapabilities.sessionExport == true,
            supportsRestart: appModel.client?.hostCapabilities.sessionRestart == true,
            onPin: onPin,
            onRestart: startRestart,
            onCopy: { Task { await copySession() } },
            onHandoff: { target in Task { await handoffSession(to: target) } },
            onExport: { Task { await exportSession() } },
            onStop: onStop != nil ? { Task { await stopSession() } } : nil,
            onCopyLink: showCopiedLinkNotice,
            onCopyCorralID: showCopiedCorralIDNotice,
            onCopyPath: showCopiedPathNotice,
            onDelete: onDelete != nil ? { onDelete?(session) } : nil,
            onOpenTerminal: openTerminalAction,
            displayMode: canShowAgentTerminal ? Binding(
                get: { pane },
                set: { selectDisplayMode($0) }
            ) : nil
        )
    }

    private func selectDisplayMode(_ mode: SessionDetailMode) {
        if mode == .terminal { visitedTerminal = true }
        guard pane != mode else { return }
        pane = mode
        onModeChange?(mode)
    }

    /// iPhone: the project terminal lives in this menu (the session page keeps
    /// only back and menu in its navigation bar). The Mac opens terminals as panes.
    private var openTerminalAction: (() -> Void)? {
        #if os(iOS)
        canOpenProjectTerminal ? { showProjectTerminal = true } : nil
        #else
        nil
        #endif
    }

    private func startIfOwned(_ conv: ConversationStore) async {
        guard injectedStore == nil else { return }
        await conv.start()
    }

#if os(iOS) && DEBUG
    /// `-CorralInspectTerminalPromptSheet` with `-CorralInspectAgentTerminal` and
    /// `CORRAL_INSPECTION_SESSION_KEY`: opens Your prompts over the terminal and
    /// taps the middle prompt through the production selection path, logging
    /// the row status and sheet state so simulator screenshots can be timed.
    private func inspectTerminalPromptSheetIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalPromptSheet"),
              ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] == sessionKey else { return }
        for _ in 0..<60 where userPrompts.count < 2 || pane != .terminal {
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(6))
        let prompts = userPrompts
        guard prompts.count >= 2 else { return print("[prompt-sheet] step=error") }
        showUserPrompts = true
        try? await Task.sleep(for: .seconds(2))
        let index = Int(ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PROMPT_INDEX"] ?? "")
            .map { min(max($0, 0), prompts.count - 1) } ?? prompts.count / 2
        let started = Date()
        print("[prompt-sheet] step=tap seq=\(prompts[index].seq)")
        if !selectPrompt(prompts[index]) { showUserPrompts = false }
        var last = ""
        while Date().timeIntervalSince(started) < 30 {
            let state = "\(String(describing: promptStatus?.kind)) sheet=\(showUserPrompts)"
            if state != last {
                print("[prompt-sheet] t=\(String(format: "%.2f", Date().timeIntervalSince(started))) \(state)")
                last = state
            }
            if promptStatus == nil && !showUserPrompts { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("[prompt-sheet] step=done")
    }

    /// `-CorralInspectPromptJump` with `CORRAL_INSPECTION_SESSION_KEY`: waits for
    /// the session's prompts, then jumps to the first, second and last with fixed
    /// dwell times so device screenshots can capture each landing. The owner rule
    /// is that the chosen prompt is the top readable row, not the centre.
    private func inspectPromptJumpIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-CorralInspectPromptJump"),
              ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] == sessionKey else { return }
        for _ in 0..<60 where userPrompts.count < 3 {
            try? await Task.sleep(for: .milliseconds(500))
        }
        let prompts = userPrompts
        guard prompts.count >= 3 else {
            print("[prompt-jump] step=error prompts=\(prompts.count)")
            return
        }
        try? await Task.sleep(for: .seconds(5))
        for (name, prompt) in [("first", prompts[0]), ("second", prompts[1]), ("last", prompts[prompts.count - 1])] {
            print("[prompt-jump] step=\(name) id=message-\(prompt.seq)")
            scrollToMessageID = ConversationTimelineItem.message(prompt).id
            try? await Task.sleep(for: .seconds(6))
        }
        print("[prompt-jump] step=done")
    }
#endif

    /// Idempotent: cached tail, image loader and saved draft are local reads only.
    @discardableResult
    private func prepareConversationIfNeeded() -> ConversationStore {
        let hostID = appModel.selectedHost?.hostID
            ?? appModel.connectedHostID
            ?? ""
        if draftHostID != hostID { draftHostID = hostID }
        if !didLoadDraft {
            if let saved = ComposerDraftStore.load(hostID: hostID, sessionKey: session.key), saved != draft {
                draft = saved
            }
            didLoadDraft = true
        }
        // An injected store is already present on the first appearance. It does
        // not imply that this detail's media loader or draft has been prepared.
        if let imageLoader {
            imageLoader.bind(client: appModel.client, hostID: hostID)
        } else {
            imageLoader = ChatImageLoader(client: appModel.client, hostID: hostID, sessionKey: session.key)
        }
        #if os(iOS)
        if let fileLoader {
            fileLoader.bind(client: appModel.client, hostID: hostID)
        } else {
            fileLoader = ChatFileLoader(client: appModel.client, hostID: hostID, sessionKey: session.key)
        }
        #endif
        if let conversationStore {
            imageLoader?.visibleMessagesProvider = { [weak conversationStore] in
                conversationStore?.visibleMessages ?? []
            }
            return conversationStore
        }
        let client = appModel.client
        let conv = ConversationStore(
            sessionKey: session.key,
            client: client,
            live: session.live,
            attention: session.attention,
            hostID: hostID
        )
        imageLoader?.visibleMessagesProvider = { [weak conv] in
            conv?.visibleMessages ?? []
        }
        if let metadataStore {
            conv.bindMetadataStore(metadataStore)
        }
        conversationStore = conv
        return conv
    }

    private var mediaClientBindingKey: String {
        let clientID = appModel.client.map { String(describing: ObjectIdentifier($0)) } ?? "nil"
        return "\(clientID)|\(effectiveHostID)|\(appModel.supportsMediaImage)|\(appModel.mediaConnectionGeneration)"
    }

    private func bindMediaLoaders() {
        let hostID = effectiveHostID
        imageLoader?.bind(client: appModel.client, hostID: hostID)
        imageLoader?.retryTransientFailuresIfNeeded()
        #if os(iOS)
        fileLoader?.bind(client: appModel.client, hostID: hostID)
        #endif
    }

    private var canShowAgentTerminal: Bool {
        #if os(iOS)
        ProductFeatures.terminalPaneEnabled && appModel.client?.hostCapabilities.terminalStream == true
        #else
        false
        #endif
    }

    #if os(iOS)
    private var isShowingAgentTerminal: Bool { pane == .terminal && canShowAgentTerminal }

    private var activeTerminalBackgroundRGB: TerminalRGB {
        terminalSurfaceBackground ?? TerminalColorScheme.forAppearance(isDark: colorScheme == .dark).backgroundRGB
    }

    private var activeTerminalChromeScheme: ColorScheme {
        activeTerminalBackgroundRGB.prefersDarkChrome ? .dark : .light
    }
    #endif

    private var effectiveSessionTextScale: CGFloat {
        #if os(iOS)
        CGFloat(liveChatZoomScale ?? appModel.mobileChatZoomScale)
        #else
        macSessionTextScaleOverride ?? appModel.sessionTextSize.scale
        #endif
    }

    private var pageBackground: Color {
        #if os(iOS)
        isShowingAgentTerminal ? activeTerminalBackgroundRGB.swiftUIColor : Palette.pageCanvas
        #else
        Palette.pageCanvas
        #endif
    }

    #if os(iOS)
    /// Returns whether the prompts sheet stays open: it does while a terminal
    /// prompt is located, so its row shows the status (owner decision 2026-10-19).
    private func selectPrompt(_ message: RichMessage) -> Bool {
        guard isShowingAgentTerminal else {
            pendingPromptJump = ConversationTimelineItem.message(message).id
            return false
        }
        // A second tap on the row being located does not restart it.
        if promptStatus?.seq == message.seq, promptStatus?.kind == .locating { return true }
        let request = TerminalPromptRequest(seq: message.seq, generation: conversationStore?.promptHistoryGeneration ?? 0,
                                            text: message.text)
        terminalPromptRequest = request
        promptStatus = TerminalPromptRowStatus(locating: request)
        return true
    }

    private func finishPrompt(_ request: UUID, _ outcome: TerminalPromptOutcome) {
        guard promptStatus?.request == request else { return }
        promptStatus = promptStatus?.finishing(request, with: outcome)
        // Landing closes the sheet so the moved terminal is seen.
        if outcome == .landed { showUserPrompts = false }
    }
    #endif

    private var detailContent: some View {
        VStack(spacing: 0) {
            ZStack {
                conversationContent
                    #if os(iOS)
                    .chatPinchZoom(
                        isEnabled: pane == .chat || !canShowAgentTerminal,
                        currentScale: appModel.mobileChatZoomScale,
                        onLiveScaleChange: { liveChatZoomScale = $0 },
                        onCommitScale: { appModel.mobileChatZoomScale = $0 }
                    )
                    #endif
                    .opacity(pane == .chat || !canShowAgentTerminal ? 1 : 0)
                    .allowsHitTesting(pane == .chat || !canShowAgentTerminal)
                    .accessibilityHidden(pane != .chat && canShowAgentTerminal)
                #if os(iOS)
                if visitedTerminal && canShowAgentTerminal {
                    AgentTerminalPane(
                        session: session,
                        // The terminal stays connected under the sheet while a
                        // tapped prompt is located, so the host moves at this
                        // terminal's size; it takes no input meanwhile.
                        isPresented: pane == .terminal && !showProjectTerminal
                            && (!showUserPrompts || promptStatus?.kind == .locating),
                        inputSuspended: showUserPrompts,
                        promptRequest: terminalPromptRequest,
                        onPromptOutcome: finishPrompt,
                        onBackgroundColorChange: { terminalSurfaceBackground = $0 }
                    )
                }
                #endif
            }
            .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if let transientNotice {
                    HStack(spacing: 6) {
                        if transientNotice.isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        Text(transientNotice.titleKey)
                            .interfaceFont(.system(size: 13, weight: .medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .modifier(FloatingCapsuleSurface(shape: Capsule(), reduceTransparency: reduceTransparency, colorScheme: sessionColorScheme))
                    .padding(.bottom, Space.md)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: transientNotice)
        }
    }

    @ViewBuilder
    private var conversationContent: some View {
        if let store = conversationStore {
            ChatView(
                store: store,
                runtimeID: session.runtime,
                sessionTitle: SessionPresentation.displayTitle(for: session),
                sessionMarker: SessionPresentation.activityMarker(for: session),
                isConnected: isHostReady,
                isSending: isSending || isActionBusy,
                scrollToLatestRequest: scrollToLatestRequest + externalScrollToLatestRequest,
                loadEarlierPullProgress: $loadEarlierPullProgress,
                scrollToMessageID: $scrollToMessageID,
                blockedQuestionRequestID: blockedQuestionRequestID,
                showAgentActivity: appModel.showAgentActivity,
                autoCollapseCompletedTurns: appModel.autoCollapseCompletedTurns,
                onQuestionSubmit: submitQuestion,
                onRetryMessage: retryFailedMessage
            )
            .environment(\.chatImageLoader, imageLoader)
            #if os(iOS)
            .environment(\.chatFileLoader, fileLoader)
            #endif
            .sheet(item: Binding(get: { imageLoader?.diagrams.inspection }, set: { imageLoader?.diagrams.inspection = $0 })) { inspection in
                ChatDiagramViewer(inspection: inspection)
            }
            .quickLookPreview(Binding(
                get: { fileLoader?.quickLookURL ?? imageLoader?.previewURL },
                set: { value in
                    if value == nil {
                        fileLoader?.quickLookURL = nil
                        imageLoader?.previewURL = nil
                    }
                }
            ))
            #if os(iOS)
            .floatingImagePreview(Binding(
                get: { fileLoader?.floatingImagePreview ?? imageLoader?.floatingPreview },
                set: { value in
                    if value == nil {
                        fileLoader?.floatingImagePreview = nil
                        imageLoader?.floatingPreview = nil
                    }
                }
            ))
            #endif
            #if os(iOS)
            .fullScreenCover(item: Binding(
                get: { fileLoader?.markdownPresentation },
                set: { if $0 == nil { fileLoader?.dismissMarkdown() } }
            )) { presentation in
                MarkdownFileViewer(
                    presentation: presentation,
                    hostID: draftHostID,
                    loader: fileLoader,
                    onRetry: { fileLoader?.retryMarkdown() },
                    onDismiss: { fileLoader?.dismissMarkdown() },
                    onSystemPreview: { url in fileLoader?.viewerQuickLookURL = url }
                )
                .environment(\.sessionTextScale, effectiveSessionTextScale)
            }
            .overlay {
                if let loader = fileLoader,
                   !loader.isMarkdownReaderActive,
                   let download = loader.nonMarkdownDownload,
                   download.error == nil {
                    fileDownloadOverlay(download)
                }
            }
            .alert(
                "chat.file.unavailable.title",
                isPresented: Binding(
                    get: {
                        guard let loader = fileLoader, !loader.isMarkdownReaderActive else { return false }
                        return loader.nonMarkdownDownload?.error != nil
                    },
                    set: { if !$0 { fileLoader?.dismissNonMarkdown() } }
                )
            ) {
                Button("action.retry") { fileLoader?.retryNonMarkdown() }
                Button("action.cancel", role: .cancel) { fileLoader?.dismissNonMarkdown() }
            } message: {
                Text(verbatim: fileLoader?.nonMarkdownDownload?.error ?? "")
            }
            #endif
            .environment(\.conversationScrollReadAction, acknowledgeScrollRead)
        } else {
            ProgressView()
        }
    }

    #if os(iOS)
    private func fileDownloadOverlay(_ download: ChatFileLoader.NonMarkdownDownload) -> some View {
        VStack(spacing: Space.md * interfaceScale) {
            if let progress = download.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: 180)
            } else {
                ProgressView()
            }
            Text("chat.file.loading")
                .interfaceFont(.subheadline)
                .foregroundStyle(.primary)
            Text(verbatim: download.link.displayName)
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button("action.cancel", role: .cancel) {
                fileLoader?.dismissNonMarkdown()
            }
            .interfaceFont(.footnote.weight(.medium))
        }
        .padding(Space.lg)
        .modifier(FloatingCapsuleSurface(shape: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous), reduceTransparency: reduceTransparency, colorScheme: sessionColorScheme))
        .padding(Space.xl)
    }
    #endif

    private var sessionHeaderLabel: some View {
        VStack(spacing: 2 * interfaceScale) {
            Text(SessionPresentation.displayTitle(for: session))
                .interfaceFont(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
            // Running / waiting live only in the activity cue above the composer.
            HStack(spacing: Space.xs * interfaceScale) {
                if let restartPhase {
                    SessionRestartStatusLabel(phase: restartPhase, font: .caption2, compact: true)
                } else if let runtimeLabel = runtimeSubtitle {
                    Circle()
                        .fill(Palette.runtime(session.runtime))
                        .interfaceFrame(width: 6, height: 6)
                    Text(runtimeLabel)
                        .interfaceFont(.caption2)
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                    // The project identifies the page; it truncates before the assistant.
                    if !headerProject.isEmpty {
                        Text(verbatim: "· \(headerProject)")
                            .interfaceFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Image(systemName: "chevron.down")
                        .interfaceFont(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("session.detail.user_prompts")
                        .interfaceFont(.caption2)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.down")
                        .interfaceFont(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .interfaceFrame(minHeight: TouchTarget.minimum)
        .contentShape(Rectangle())
    }

    private var runtimeSubtitle: String? {
        let name = Palette.runtimeDisplayName(session.runtime)
        return name.isEmpty ? nil : name
    }

    private var headerProject: String { SessionPresentation.projectName(from: session) }

    private var restartPhase: SessionRestartTracker.Phase? { appModel.restarts.phase(for: sessionKey) }

    /// Clear all client projections synchronously; the host confirms asynchronously.
    /// Keeping this on the detail also covers injected Mac pane stores.
    private func acknowledgeScrollRead() {
        guard let conversationStore,
              metadataStore?.markReadLocally(key: sessionKey) == true else { return }
        Task { await conversationStore.markRead() }
    }

    private var userPrompts: [RichMessage] {
        guard let store = conversationStore else { return [] }
        return store.userPrompts
    }

    private var composerStack: some View {
        VStack(spacing: 0) {
            if let restartPhase {
                SessionRestartStatusRow(phase: restartPhase)
                    .transition(.opacity)
            }
            if let composerError {
                HStack(spacing: Space.sm * interfaceScale) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.danger)
                    Text(composerError)
                        .interfaceFont(.footnote)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if restartFailed {
                        Button("session.actions.restart.retry", action: startRestart)
                            .interfaceFont(.footnote.weight(.medium))
                            .disabled(!isHostReady || isSending || isActionBusy)
                    }
                    Button {
                        clearComposerError()
                    } label: {
                        Image(systemName: "xmark")
                            .interfaceFont(.body.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                            .interfaceFrame(width: TouchTarget.minimum, height: TouchTarget.minimum)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(Text("action.dismiss"))
                }
                .interfacePadding(.leading, Space.base)
                .interfacePadding(.trailing, Space.xs)
                .interfacePadding(.vertical, Space.xs)
                .background(Palette.danger.opacity(0.12))
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            if !activeFollowUpQueue.isEmpty {
                ComposerFollowUpQueueView(
                    queue: activeFollowUpQueue,
                    onSendNow: { item in
                        appModel.followUpQueue.sendNow(
                            id: item.id,
                            hostID: effectiveHostID,
                            sessionKey: sessionKey
                        )
                    },
                    onEdit: editQueuedItem,
                    onRemove: { item in
                        appModel.followUpQueue.remove(
                            id: item.id,
                            hostID: effectiveHostID,
                            sessionKey: sessionKey
                        )
                    },
                    onPause: {
                        appModel.followUpQueue.pause(hostID: effectiveHostID, sessionKey: sessionKey)
                    },
                    onResume: {
                        appModel.followUpQueue.resume(hostID: effectiveHostID, sessionKey: sessionKey)
                    },
                    onClear: {
                        appModel.followUpQueue.clear(hostID: effectiveHostID, sessionKey: sessionKey)
                    }
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            if let trigger = activeCompletionTrigger, !visibleCompletionItems.isEmpty {
                ComposerCompletionPopup(
                    items: visibleCompletionItems,
                    query: trigger.query,
                    selectedIndex: min(selectedCompletionIndex, max(0, visibleCompletionItems.count - 1)),
                    onSelect: applyCompletion
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            ComposerBar(
                text: $draft,
                attachments: $draftAttachments,
                fileAttachments: $draftFiles,
                isBusy: isSending || isActionBusy || restartPhase == .restarting,
                autoFocus: autoFocusComposer && (pane == .chat || !canShowAgentTerminal),
                focusRequest: composerFocusRequest,
                onFocusChange: composerFocusChanged,
                history: userPrompts.compactMap { ($0.chatBodyText ?? $0.text)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                onStop: stopAction,
                isStopping: isInterrupting,
                showsFollowUpContextAction: currentFollowUpSnapshot.shouldQueueNewFollowUp || !activeFollowUpQueue.isEmpty,
                modelParts: ComposerModelFormatter.parts(
                    model: conversationStore?.displaySessionModel,
                    reasoningLevel: conversationStore?.displaySessionReasoningLevel,
                    catalog: conversationStore?.displayModelCatalog
                ),
                modelCatalog: isReadOnly ? nil : conversationStore?.displayModelCatalog,
                currentModelRaw: conversationStore?.displaySessionModel,
                currentEffortRaw: conversationStore?.displaySessionReasoningLevel,
                isSwitchingModel: false,
                onSelectModel: isReadOnly ? nil : { modelID in switchModel(model: modelID, effort: nil) },
                onSelectEffort: isReadOnly ? nil : { effort in switchModel(model: nil, effort: effort) },
                onSelectModelAndEffort: isReadOnly ? nil : { modelID, effort in switchModel(model: modelID, effort: effort) },
                canCollapseLargePaste: conversationStore?.supportsInputFile == true,
                hasActiveCompletions: !visibleCompletionItems.isEmpty,
                onAcceptCompletion: acceptSelectedCompletion,
                onMoveCompletion: moveCompletionSelection,
                onDismissCompletion: dismissCompletionPopup,
                onSend: submitDraft,
                onFollowUp: followUpDraft,
                onRecallQueued: recallQueuedItem
            )
            .onChange(of: draft) { _, newText in
                refreshComposerCompletions(for: newText)
            }
            .onDisappear {
                completionFetchTask?.cancel()
                completionFetchTask = nil
            }
        }
    }

    private var activeCompletionTrigger: ComposerCompletionTrigger? {
        guard conversationStore?.supportsComposerCompletions == true else { return nil }
        guard let trigger = ComposerCompletionTrigger.detect(in: draft) else { return nil }
        let token = String(draft[trigger.range])
        if dismissedCompletionToken == token { return nil }
        return trigger
    }

    private var visibleCompletionItems: [ComposerCompletionItem] {
        guard let trigger = activeCompletionTrigger else { return [] }
        switch trigger.kind {
        case .skill:
            let skills = conversationStore?.cachedSkills ?? []
            return ComposerSkillFilter.filter(skills, query: trigger.query, limit: 8)
                .map { .skill($0) }
        case .file:
            return fileCompletionResults.prefix(8).map { .file($0) }
        }
    }

    private func refreshComposerCompletions(for text: String) {
        selectedCompletionIndex = 0
        guard conversationStore?.supportsComposerCompletions == true,
              let trigger = ComposerCompletionTrigger.detect(in: text) else {
            dismissedCompletionToken = nil
            completionFetchTask?.cancel()
            completionFetchTask = nil
            if !fileCompletionResults.isEmpty { fileCompletionResults = [] }
            return
        }
        let token = String(text[trigger.range])
        if let dismissed = dismissedCompletionToken, dismissed != token {
            dismissedCompletionToken = nil
        }
        guard dismissedCompletionToken != token else { return }
        switch trigger.kind {
        case .skill:
            // Deduplicated prefetch on ConversationStore: never cancel in-flight fetch on keystrokes.
            conversationStore?.prefetchSkillsIfNeeded()
        case .file:
            guard let store = conversationStore else { return }
            let query = trigger.query
            let targetKey = sessionKey
            completionFetchTask?.cancel()
            completionFetchTask = Task {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, sessionKey == targetKey else { return }
                let loaded = await store.fetchFiles(query: query, limit: 20)
                guard !Task.isCancelled, sessionKey == targetKey else { return }
                fileCompletionResults = loaded
                selectedCompletionIndex = 0
            }
        }
    }

    private func applyCompletion(_ item: ComposerCompletionItem) {
        guard let trigger = activeCompletionTrigger else { return }
        switch item {
        case .skill(let skill):
            draft = trigger.applying(in: draft, skillName: skill.name)
        case .file(let file):
            draft = trigger.applying(in: draft, filePath: file.path)
        }
        selectedCompletionIndex = 0
        dismissedCompletionToken = nil
        fileCompletionResults = []
    }

    private func acceptSelectedCompletion() -> Bool {
        let items = visibleCompletionItems
        guard !items.isEmpty else { return false }
        let idx = min(max(0, selectedCompletionIndex), items.count - 1)
        applyCompletion(items[idx])
        return true
    }

    private func moveCompletionSelection(_ delta: Int) -> Bool {
        let items = visibleCompletionItems
        guard !items.isEmpty else { return false }
        let count = items.count
        selectedCompletionIndex = ((selectedCompletionIndex + delta) % count + count) % count
        return true
    }

    private func dismissCompletionPopup() {
        guard let trigger = ComposerCompletionTrigger.detect(in: draft) else { return }
        dismissedCompletionToken = String(draft[trigger.range])
        completionFetchTask?.cancel()
        completionFetchTask = nil
    }

    private func switchModel(model: String?, effort: String?) {
        guard !isReadOnly, let store = conversationStore else { return }
        clearComposerError()
        Task {
            do {
                try await store.setSessionModel(model: model, effort: effort)
            } catch {
                showComposerError(error.localizedDescription)
            }
        }
    }

    private func composerFocusChanged(_ focused: Bool) {
        #if os(iOS)
        // The keyboard coming up always returns the reader to the latest
        // messages, even from history (owner requirement 2026-10-13).
        if focused { scrollToLatestRequest += 1 }
        #endif
        onComposerFocusChange?(focused)
    }

    private var isHostReady: Bool {
        guard let host = appModel.selectedHost else { return false }
        return appModel.isConnected(to: host) && appModel.client?.state == .ready
    }

    private var isReadOnly: Bool {
        SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
    }

    /// A replacement client must trigger a new load even if readiness stays true.
    private var runtimeCatalogClientID: ObjectIdentifier? {
        guard isHostReady, let client = appModel.client else { return nil }
        return ObjectIdentifier(client)
    }

    private func loadRuntimes(retry: Bool = false) async {
        guard isHostReady, let client = appModel.client else { return }
        await runtimeCatalog.load(for: client, retry: retry) {
            try await client.call(WireProtocol.mRuntimesList)
        }
    }

#if DEBUG
    /// One-shot acceptance on an owned disposable conversation, using the same
    /// handlers as the composer, failed-message action and native menu.
    private func inspectDeliveryIfRequested(_ conv: ConversationStore) async {
        let environment = ProcessInfo.processInfo.environment
        guard ProcessInfo.processInfo.arguments.contains("-CorralInspectDelivery"),
              environment["CORRAL_INSPECTION_SESSION_KEY"] == sessionKey,
              session.cwd.contains("corral-phone-acceptance"),
              InspectionLaunchOptions.claimDeliveryInspection() else { return }
        // Cached conversation startup can finish before connection startup.
        // Wait for the same readiness gate a real foreground tap uses.
        for _ in 0..<100 {
            guard !Task.isCancelled else { return }
            if isHostReady { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let action = environment["CORRAL_INSPECTION_ACTION"] ?? "send"
        let before = conv.visibleMessages.count
        if action == "restart" {
            startRestart()
        } else if action == "retry", let failed = conv.messages.last(where: {
            $0.delivery == .failed || $0.delivery == .needsReview
        }) {
            retryFailedMessage(failed)
        } else if (action == "send" || action == "rejectRetry"), let text = environment["CORRAL_INSPECTION_TEXT"], !text.isEmpty {
            draft = text
            submitDraft(text, [], [])
        } else if action == "interrupt" {
            await inspectInterrupt(text: environment["CORRAL_INSPECTION_TEXT"], environment: environment)
        } else { return }
        for _ in 0..<100 {
            guard !Task.isCancelled else { return }
            if !isSending && !isActionBusy && !isInterrupting { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if action == "rejectRetry", let failed = conv.messages.last(where: { $0.delivery == .failed }) {
            // Leave the real failure visible for physical capture before retry.
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            retryFailedMessage(failed)
            for _ in 0..<100 {
                if !isSending { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        let messages: [[String: Any]] = conv.messages.map { message in
            ["seq": message.seq, "text": message.text ?? "",
             "delivery": String(describing: message.delivery),
             "cause": message.failureDetail ?? "", "command_id": message.commandID ?? ""]
        }
        let receipt: [String: Any] = [
            "key": sessionKey, "action": action, "before_count": before,
            "messages": messages, "composer_error": composerError ?? "",
            "draft": draft, "busy": isSending || isActionBusy,
            "restart_failed": restartFailed,
            "restart_supported": appModel.client?.hostCapabilities.sessionRestart == true,
            "interrupt_supported": appModel.client?.hostCapabilities.sessionInterrupt == true,
            "running_after": isAssistantRunning
        ]
        if let data = try? JSONSerialization.data(withJSONObject: receipt, options: .prettyPrinted) {
            try? data.write(to: FileManager.default.temporaryDirectory
                .appendingPathComponent("corral-delivery-inspection.json"), options: .atomic)
        }
    }
#endif

    private var isAssistantRunning: Bool {
        guard let store = conversationStore else { return false }
        let marker = SessionPresentation.activityMarker(for: session)
        return ChatActivityState.hasRunningTurn(
            state: ChatActivityState.resolve(store: store, connected: isHostReady, marker: marker),
            attention: store.displayAttention,
            hasRunningTool: store.hasRunningTool,
            marker: marker
        )
    }

    /// Stop shows while the turn runs, and stays (quiet) until an interrupt
    /// already sent has ended it.
    private var canInterrupt: Bool {
        (isAssistantRunning || isInterrupting)
            && isHostReady
            && appModel.client?.hostCapabilities.sessionInterrupt == true
    }

    private var stopAction: (() -> Void)? {
        guard canInterrupt else { return nil }
        return { interruptTurn() }
    }

    private func interruptTurn() {
        guard !isInterrupting, canInterrupt, let store = conversationStore else { return }
        // Acquired before the task: a second tap cannot send a second interrupt key.
        isInterrupting = true
        if !effectiveHostID.isEmpty {
            appModel.followUpQueue.pauseIfActive(hostID: effectiveHostID, sessionKey: sessionKey)
        }
        clearComposerError()
        let operationID = hapticScope.beginOperation()
        HapticFeedback.shared.emit(.committed, operationID: operationID, scope: hapticScope)
        Task {
            do {
                try await store.interrupt()
            } catch {
                isInterrupting = false
                showComposerError(SessionActionsMenu.failureMessage(for: error), operationID: operationID)
                return
            }
            // The host reports the turn end through the activity marker.
            for _ in 0..<40 where isAssistantRunning {
                try? await Task.sleep(for: .milliseconds(200))
            }
            isInterrupting = false
        }
    }

#if DEBUG
    /// Sends the long task, waits until the stop button shows, holds it for a
    /// capture (`CORRAL_INSPECTION_STOP_DELAY` seconds), then runs the
    /// production stop handler.
    private func inspectInterrupt(text: String?, environment: [String: String]) async {
        if let text, !text.isEmpty {
            draft = text
            submitDraft(text, [], [])
        }
        for _ in 0..<300 {
            guard !Task.isCancelled else { return }
            if canInterrupt && !isSending { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let hold = environment["CORRAL_INSPECTION_STOP_DELAY"].flatMap(Double.init) ?? 0
        try? await Task.sleep(for: .seconds(hold))
        guard !Task.isCancelled else { return }
        interruptTurn()
    }
#endif

    private func startRestart() {
        // Restart stays serialized with sends that are still waiting in line.
        guard !isSending, !isActionBusy, isHostReady,
              conversationStore?.queuedOutboundCount ?? 0 == 0,
              let client = appModel.client,
              client.hostCapabilities.sessionRestart else { return }
        // Acquire before scheduling the task; repeated taps cannot start a second request.
        let restarts = appModel.restarts
        let key = sessionKey
        guard restarts.begin(key) else { return }
        isActionBusy = true
        clearComposerError()
        let operationID = hapticScope.beginOperation()
        Task {
            defer { isActionBusy = false }
            do {
                _ = try await client.call(WireProtocol.mSessionRestart, params: ["key": key])
                restarts.finish(key, succeeded: true)
                HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            } catch {
                restarts.finish(key, succeeded: false)
                showComposerError(SessionActionsMenu.failureMessage(for: error), operationID: operationID)
                restartFailed = true
            }
        }
    }

    private func copySession() async {
        let operationID = hapticScope.beginOperation()
        guard let client = appModel.client else {
            showComposerError(String(localized: String.LocalizationValue("error.not_connected")))
            return
        }
        isActionBusy = true
        defer { isActionBusy = false }
        do {
            let payload = try await client.call(
                WireProtocol.mSessionCopy,
                params: SessionActionsMenu.copyParams(sourceKey: sessionKey)
            )
            let created = try SessionActionsMenu.decodeNewSession(from: payload)
            conversationStore?.seedFork(sessionKey: created.key)
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectFork") {
                let receipt: [String: Any] = [
                    "source": sessionKey, "destination": created.key,
                    "inherited_count": conversationStore?.visibleMessages.filter { $0.seq > 0 }.count ?? 0
                ]
                if let data = try? JSONSerialization.data(withJSONObject: receipt) {
                    try? data.write(to: FileManager.default.temporaryDirectory
                        .appendingPathComponent("corral-fork-inspection.json"), options: .atomic)
                }
            }
#endif
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            onDidCreateSession?(created)
        } catch {
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            showComposerError(SessionActionsMenu.failureMessage(for: error), feedback: nil)
        }
    }

    private func handoffSession(to target: RuntimeEntry) async {
        let operationID = hapticScope.beginOperation()
        guard let client = appModel.client else {
            showComposerError(String(localized: String.LocalizationValue("error.not_connected")))
            return
        }
        isActionBusy = true
        defer { isActionBusy = false }
        do {
            let payload = try await client.call(
                WireProtocol.mSessionHandoff,
                params: SessionActionsMenu.handoffParams(sourceKey: sessionKey, targetRuntimeID: target.id)
            )
            let created = try SessionActionsMenu.decodeNewSession(from: payload)
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            onDidCreateSession?(created)
        } catch {
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            showComposerError(SessionActionsMenu.failureMessage(for: error), feedback: nil)
        }
    }

    private func exportSession() async {
        let operationID = hapticScope.beginOperation()
        guard let client = appModel.client else {
            showComposerError(String(localized: String.LocalizationValue("error.not_connected")))
            return
        }
        transientNoticeTask?.cancel()
        transientNotice = .exporting
        isActionBusy = true
        defer { isActionBusy = false }
        do {
            let content = try await SessionActionsMenu.exportClipboard(sourceKey: sessionKey, client: client)
            PlatformPasteboard.copy(content)
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            showTransientNotice(.exported)
        } catch {
            if transientNotice == .exporting { transientNotice = nil }
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            showComposerError(SessionActionsMenu.failureMessage(for: error), feedback: nil)
        }
    }

    private func showCopiedLinkNotice() {
        HapticFeedback.shared.emit(.selection, scope: hapticScope)
        showTransientNotice(.copiedLink)
    }

    private func showCopiedCorralIDNotice() {
        HapticFeedback.shared.emit(.selection, scope: hapticScope)
        showTransientNotice(.copiedCorralID)
    }

    private func showCopiedPathNotice() {
        HapticFeedback.shared.emit(.selection, scope: hapticScope)
        showTransientNotice(.copiedPath)
    }

    private func stopSession() async {
        guard !isActionBusy, let onStop else { return }
        let operationID = hapticScope.beginOperation()
        transientNoticeTask?.cancel()
        transientNotice = .stopping
        isActionBusy = true
        defer { isActionBusy = false }
        do {
            try await onStop()
            HapticFeedback.shared.emit(.committed, operationID: operationID, scope: hapticScope)
            showTransientNotice(.stopped)
        } catch {
            if transientNotice == .stopping { transientNotice = nil }
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            showComposerError(SessionActionsMenu.failureMessage(for: error), feedback: nil)
        }
    }

    private func showTransientNotice(_ notice: TransientNotice) {
        transientNoticeTask?.cancel()
        transientNotice = notice
        transientNoticeTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            transientNotice = nil
        }
    }

    /// Outbound send logic lives in `ConversationSendCoordinator` (portable,
    /// reusable from future iPad/Mac layouts). The view keeps UI state and
    /// wiring: these wrappers only build the display bridge and run the plan.
    private let sendCoordinator = ConversationSendCoordinator()

    private func submitDraft(_ text: String, _ images: [DraftImageAttachment], _ files: [DraftFileAttachment] = []) {
        sendComposerDraft(text: text, images: images, files: files)
    }

    private func followUpDraft(_ text: String, _ images: [DraftImageAttachment], _ files: [DraftFileAttachment] = []) {
        let hostID = effectiveHostID
        let snapshot = currentFollowUpSnapshot
        if !hostID.isEmpty,
           appModel.followUpQueue.shouldQueueFollowUp(
               hostID: hostID,
               sessionKey: sessionKey,
               snapshot: snapshot
           ) {
            let stagedImages = images.map {
                StagedSendImage(id: $0.id, base64: $0.base64, commandID: $0.commandID)
            }
            let stagedFiles = files.map {
                StagedSendFile(id: $0.id, name: $0.name, data: $0.data, commandID: $0.commandID)
            }
            _ = appModel.followUpQueue.enqueue(
                hostID: hostID,
                sessionKey: sessionKey,
                text: text,
                images: stagedImages,
                files: stagedFiles
            )
            return
        }
        sendComposerDraft(text: text, images: images, files: files)
    }

    private var effectiveHostID: String {
        draftHostID.isEmpty ? (appModel.selectedHost?.hostID ?? appModel.connectedHostID ?? "") : draftHostID
    }

    private var activeFollowUpQueue: SessionFollowUpQueue {
        guard !effectiveHostID.isEmpty else { return SessionFollowUpQueue() }
        return appModel.followUpQueue.queue(forHostID: effectiveHostID, sessionKey: sessionKey)
    }

    private var currentFollowUpSnapshot: FollowUpActivitySnapshot {
        FollowUpActivitySnapshot.resolve(
            session: session,
            store: conversationStore,
            isSending: isSending || isActionBusy,
            isHostReady: isHostReady
        )
    }

    private func syncFollowUpSnapshot() {
        let hostID = effectiveHostID
        guard !hostID.isEmpty else { return }
        appModel.followUpQueue.updateSnapshot(currentFollowUpSnapshot, hostID: hostID, sessionKey: sessionKey)
    }

    private func registerFollowUpDispatcher() {
        let hostID = effectiveHostID
        guard !hostID.isEmpty else { return }
        let key = sessionKey
        appModel.followUpQueue.registerMountedDispatcher(
            token: followUpDispatcherToken,
            hostID: hostID,
            sessionKey: key
        ) { item in
            await dispatchQueuedItem(item)
        }
    }

    private func dispatchQueuedItem(_ item: FollowUpItem) async -> FollowUpDispatchResult {
        #if DEBUG
        guard !ProcessInfo.processInfo.arguments.contains("-CorralInspectFollowUpQueue") else {
            return .deferred
        }
        #endif
        let converted = draftAttachments(from: item)
        let store: (any ConversationSendStore)? = conversationStore
        let display = DetailSendDisplay(
            view: self,
            hapticScope: hapticScope,
            sentImages: converted.images,
            sentFiles: converted.files
        )
        switch sendCoordinator.beginQueuedComposerSend(
            store: store,
            display: display,
            text: item.text,
            images: item.images,
            files: item.files,
            isBusy: isSending || isActionBusy,
            isHostReady: isHostReady
        ) {
        case .dispatched(let plan):
            let outcome = await sendCoordinator.runComposerSend(plan, store: store, display: display)
            switch outcome {
            case .sent:
                return .sent
            case .failed(let message):
                return .failed(message)
            }
        case .blockedByQuestion, .deferred:
            return .deferred
        case .rejected(let message):
            return .failed(message)
        }
    }

    private func editQueuedItem(_ item: FollowUpItem) {
        let hostID = effectiveHostID
        guard !hostID.isEmpty,
              let removed = appModel.followUpQueue.remove(id: item.id, hostID: hostID, sessionKey: sessionKey) else {
            return
        }
        restoreQueuedItemToComposer(removed)
    }

    private func recallQueuedItem() -> Bool {
        let hostID = effectiveHostID
        guard !hostID.isEmpty,
              let popped = appModel.followUpQueue.popLastEditable(hostID: hostID, sessionKey: sessionKey) else {
            return false
        }
        restoreQueuedItemToComposer(popped)
        return true
    }

    private func restoreQueuedItemToComposer(_ item: FollowUpItem) {
        draft = ComposerSendPolicy.restoredDraft(failedText: item.text, currentDraft: draft)
        let converted = draftAttachments(from: item)
        if !converted.images.isEmpty {
            restoreAttachments(from: converted.images)
        }
        if !converted.files.isEmpty {
            restoreFileAttachments(from: converted.files)
        }
    }

    private func draftAttachments(from item: FollowUpItem) -> (
        images: [DraftImageAttachment],
        files: [DraftFileAttachment]
    ) {
        let images: [DraftImageAttachment] = item.images.compactMap { staged in
            guard let data = Data(base64Encoded: staged.base64),
                  let preview = PlatformImage(data: data) else { return nil }
            var attachment = DraftImageAttachment(id: staged.id, base64: staged.base64, preview: preview)
            attachment.commandID = staged.commandID
            return attachment
        }
        let files = item.files.map { staged in
            var attachment = DraftFileAttachment(id: staged.id, name: staged.name, data: staged.data)
            attachment.commandID = staged.commandID
            return attachment
        }
        return (images, files)
    }

    private func submitText(_ text: String) {
        sendComposerDraft(text: text, images: [], files: [])
    }

    private func submitQuestion(_ requestID: String, answers: [NativeQuestionAnswer]) {
        // Answering clears the refused-send hint for this request; a failed
        // answer re-arms it on the next refused send.
        if blockedQuestionRequestID == requestID {
            blockedQuestionRequestID = nil
        }
        let store: (any ConversationSendStore)? = conversationStore
        let display = DetailSendDisplay(view: self, hapticScope: hapticScope, sentImages: [], sentFiles: [])
        guard let plan = sendCoordinator.beginQuestionSubmit(
            requestID: requestID,
            answers: answers,
            store: store,
            display: display,
            isBusy: isSending || isActionBusy,
            isHostReady: isHostReady
        ) else { return }
        Task {
            await sendCoordinator.runQuestionSubmit(plan, store: store, display: display)
        }
    }

    /// Stage-aware send: images & files first (already cleared from composer), then optional text.
    private func sendComposerDraft(text: String, images: [DraftImageAttachment], files: [DraftFileAttachment] = []) {
        let stagedImages = images.map {
            StagedSendImage(id: $0.id, base64: $0.base64, commandID: $0.commandID)
        }
        let stagedFiles = files.map {
            StagedSendFile(id: $0.id, name: $0.name, data: $0.data, commandID: $0.commandID)
        }
        let store: (any ConversationSendStore)? = conversationStore
        let display = DetailSendDisplay(view: self, hapticScope: hapticScope, sentImages: images, sentFiles: files)
        guard let plan = sendCoordinator.beginComposerSend(
            store: store,
            display: display,
            text: text,
            images: stagedImages,
            files: stagedFiles,
            isBusy: isSending || isActionBusy,
            isHostReady: isHostReady
        ) else { return }
        Task {
            await sendCoordinator.runComposerSend(plan, store: store, display: display)
        }
    }

    private func restoreAttachments(from images: [DraftImageAttachment]) {
        let restoringIDs = Set(images.map(\.id))
        draftAttachments = images + draftAttachments.filter { !restoringIDs.contains($0.id) }
    }

    private func restoreFileAttachments(from files: [DraftFileAttachment]) {
        let restoringIDs = Set(files.map(\.id))
        draftFiles = files + draftFiles.filter { !restoringIDs.contains($0.id) }
    }

    /// Shared send path. `reuseCommandID` keeps the same durable id on needsReview retry.
    private func sendUserText(
        _ text: String,
        reuseCommandID: String?,
        reuseSeq: Int?,
        clearDraftOnStart: Bool
    ) {
        let store: (any ConversationSendStore)? = conversationStore
        let display = DetailSendDisplay(view: self, hapticScope: hapticScope, sentImages: [])
        guard let plan = sendCoordinator.beginTextSend(
            text,
            store: store,
            display: display,
            reuseCommandID: reuseCommandID,
            reuseSeq: reuseSeq,
            clearDraftOnStart: clearDraftOnStart,
            isBusy: isSending || isActionBusy,
            isHostReady: isHostReady
        ) else { return }
        Task {
            await sendCoordinator.runTextSend(plan, store: store, display: display)
        }
    }

    private func retryFailedMessage(_ message: RichMessage) {
        let store: (any ConversationSendStore)? = conversationStore
        let display = DetailSendDisplay(view: self, hapticScope: hapticScope, sentImages: [])
        guard let plan = sendCoordinator.beginRetrySend(
            message,
            store: store,
            display: display,
            isBusy: isSending || isActionBusy,
            isHostReady: isHostReady
        ) else { return }
        Task {
            await sendCoordinator.runTextSend(plan, store: store, display: display)
        }
    }

    /// Wiring between `ConversationSendCoordinator` and this view's `@State`.
    /// Forwards composer state, scroll requests, error banner, haptics and the
    /// busy flag; maps restored staged images back onto the `UIImage`
    /// previews of the batch just sent.
    ///
    /// Main-actor bound: every member reads or writes the view's `@State`.
    @MainActor
    private final class DetailSendDisplay: ConversationSendDisplay {
        var view: SessionDetailView
        let hapticScope: HapticScope
        let sentImages: [DraftImageAttachment]
        let sentFiles: [DraftFileAttachment]

        init(
            view: SessionDetailView,
            hapticScope: HapticScope,
            sentImages: [DraftImageAttachment],
            sentFiles: [DraftFileAttachment] = []
        ) {
            self.view = view
            self.hapticScope = hapticScope
            self.sentImages = sentImages
            self.sentFiles = sentFiles
        }

        var composerDraft: String {
            get { view.draft }
            set { view.draft = newValue }
        }

        func setSending(_ sending: Bool) {
            view.isSending = sending
        }

        func scrollToLatest() {
            view.scrollToLatestRequest += 1
        }

        func clearPersistedDraft() {
            view.clearPersistedDraft()
        }

        func persistDraft(_ text: String) {
            view.persistDraft(text)
        }

        func showError(_ message: String, haptic: ConversationSendHaptic?, operationID: UUID?) {
            view.showComposerError(message, feedback: hapticEventOrNil(for: haptic), operationID: operationID)
        }

        func clearError() {
            view.clearComposerError()
        }

        func emitHaptic(_ haptic: ConversationSendHaptic, operationID: UUID?) {
            HapticFeedback.shared.emit(
                hapticEvent(for: haptic),
                operationID: operationID,
                scope: hapticScope
            )
        }

        func beginHapticOperation() -> UUID {
            hapticScope.beginOperation()
        }

        func restoreImages(_ images: [StagedSendImage]) {
            let previews = Dictionary(uniqueKeysWithValues: sentImages.map { ($0.id, $0.preview) })
            view.restoreAttachments(from: images.compactMap { staged in
                guard let preview = previews[staged.id] else { return nil }
                var attachment = DraftImageAttachment(id: staged.id, base64: staged.base64, preview: preview)
                attachment.commandID = staged.commandID
                return attachment
            })
        }

        func restoreFiles(_ files: [StagedSendFile]) {
            let existingIDs = Dictionary(uniqueKeysWithValues: sentFiles.map { ($0.id, $0) })
            view.restoreFileAttachments(from: files.map { staged in
                var attachment = existingIDs[staged.id] ?? DraftFileAttachment(
                    id: staged.id, name: staged.name, data: staged.data
                )
                attachment.commandID = staged.commandID
                return attachment
            })
        }

        func showQuestionPending() {
            // The host refused chat input while its picker owns the keyboard:
            // move to the open question card and show its quiet hint
            // instead of staging a bubble the host would refuse.
            view.blockedQuestionRequestID = view.conversationStore?.prompts.first?.requestID
            view.scrollToMessageID = "prompts"
        }

        private func hapticEventOrNil(for haptic: ConversationSendHaptic?) -> HapticEvent? {
            guard let haptic else { return nil }
            return hapticEvent(for: haptic)
        }

        private func hapticEvent(for haptic: ConversationSendHaptic) -> HapticEvent {
            switch haptic {
            case .committed: return .committed
            case .success: return .success
            case .error: return .error
            case .warning: return .warning
            }
        }
    }

    private func refreshAttachedPlans() async {
        guard isHostReady, let client = appModel.client else { return }
        var extraRefs: [String] = []
        if let corralID = session.corralID, !corralID.isEmpty {
            extraRefs.append(corralID)
        }
        if let plans = try? await client.plannerList(
            initiatorSessionRef: session.key,
            sessionRefs: extraRefs
        ) {
            attachedPlans = plans
        }
    }

    private func openPlannerSession(_ sessionRef: String) async {
        if let local = metadataStore?.session(for: sessionRef) {
            onDidCreateSession?(local)
            return
        }
        if let remote = try? await appModel.client?.sessionGet(key: sessionRef) {
            metadataStore?.patchSession(remote)
            onDidCreateSession?(remote)
        }
    }

    private func persistDraft(_ text: String) {
        guard didLoadDraft, !draftHostID.isEmpty else { return }
        ComposerDraftStore.save(hostID: draftHostID, sessionKey: session.key, text: text)
    }

    private func insertPromptIntoDraft(_ text: String) {
        let updated = UserPromptActions.inserting(text, into: draft)
        guard updated != draft else { return }
        draft = updated
        persistDraft(updated)
    }

    private func clearPersistedDraft() {
        guard !draftHostID.isEmpty else { return }
        ComposerDraftStore.remove(hostID: draftHostID, sessionKey: session.key)
    }

    private func showComposerError(_ message: String, feedback: HapticEvent? = .error, operationID: UUID? = nil) {
        if let feedback {
            HapticFeedback.shared.emit(feedback, operationID: operationID, scope: hapticScope)
        }
        restartFailed = false
        setComposerError(message)
    }

    private func clearComposerError() {
        restartFailed = false
        setComposerError(nil)
    }

    private func setComposerError(_ message: String?) {
        if reduceMotion {
            composerError = message
        } else {
            withAnimation(.easeInOut(duration: Motion.stateDuration)) {
                composerError = message
            }
        }
    }
}
