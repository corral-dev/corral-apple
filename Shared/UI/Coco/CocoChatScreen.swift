import SwiftUI

/// Cross-platform Coco conversation surface (Mac Direct Download, Mac App Store,
/// and iPhone/iPad). Reuses Corral's shared `ChatScreen`, `ChatView` (with raw
/// agent tool activity hidden), `ComposerFollowUpQueueView`, and `ComposerBar`
/// (with coding model/completion chrome hidden) so Coco natively supports images,
/// files, voice dictation, mid-flight steering, follow-up queuing, inline
/// decision questions, retryable errors, and frame-0 offline history caching.
struct CocoChatScreen: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.interfaceScale) private var interfaceScale

    let agent: CocoAgentSessionStore
    var hostIDOverride: String? = nil
    var jobsStore: CocoJobsStore? = nil
    var onRequestPair: (() -> Void)? = nil
    var onOpenCodingSession: ((String) -> Void)? = nil

    @State private var draft = ""
    @State private var draftAttachments: [DraftImageAttachment] = []
    @State private var draftFiles: [DraftFileAttachment] = []
    @State private var loadedDraftScope: CocoComposerScope?
    @State private var isSending = false
    @State private var isPreparingSend = false
    @State private var isInterrupting = false
    @State private var composerError: String?
    @State private var scrollToLatestRequest = 0
    @State private var loadEarlierPullProgress: Double?
    @State private var scrollToMessageID: String?
    @State private var blockedQuestionRequestID: String?
    @State private var focusRequest = 0
    @State private var didRequestMacFocus = false
    @State private var showEarlierHistory = false
    @State private var followUpDispatcherToken = UUID()

    private let sendCoordinator = ConversationSendCoordinator()

    init(
        agent: CocoAgentSessionStore = .shared,
        hostIDOverride: String? = nil,
        jobsStore: CocoJobsStore? = nil,
        onRequestPair: (() -> Void)? = nil,
        onOpenCodingSession: ((String) -> Void)? = nil
    ) {
        self.agent = agent
        self.hostIDOverride = hostIDOverride
        self.jobsStore = jobsStore
        self.onRequestPair = onRequestPair
        self.onOpenCodingSession = onOpenCodingSession
    }

    var body: some View {
        Group {
            if appModel.hosts.isEmpty {
                unpairedView
            } else {
                chatContent
            }
        }
        .background(Palette.pageCanvas)
        #if os(macOS)
        .overlay {
            if let lightbox = ownedImageLoader?.macLightbox {
                MacImageLightboxOverlay(item: lightbox) {
                    ownedImageLoader?.macLightbox = nil
                }
                .transition(.opacity)
            }
        }
        #endif
        .onAppear {
            let hostID = composerOwnerHostID
            if !hostID.isEmpty {
                agent.prepareCachedSession(hostID: hostID, client: appModel.client)
            }
            syncDraftForScope()
            registerFollowUpDispatcher()
            syncFollowUpSnapshot()
            #if os(macOS)
            if !didRequestMacFocus {
                didRequestMacFocus = true
                Task { @MainActor in
                    await Task.yield()
                    focusRequest += 1
                }
            }
            #endif
        }
        .onDisappear {
            let hostID = composerOwnerHostID
            let key = composerSessionKey
            if !hostID.isEmpty, !key.isEmpty {
                appModel.followUpQueue.unregisterMountedDispatcher(
                    token: followUpDispatcherToken,
                    hostID: hostID,
                    sessionKey: key
                )
            }
        }
        .task(id: composerScope) {
            syncDraftForScope()
            registerFollowUpDispatcher()
            syncFollowUpSnapshot()
        }
        .onChange(of: draft) { _, newValue in
            guard loadedDraftScope == composerScope else { return }
            persistDraft(newValue)
        }
        .onChange(of: currentFollowUpSnapshot) { _, _ in
            syncFollowUpSnapshot()
        }
    }

    // MARK: - Views

    private var unpairedView: some View {
        ContentUnavailableView {
            Label("personal.title", systemImage: "sparkles")
        } description: {
            Text("personal.agent.connect_required")
        } actions: {
            if let onRequestPair {
                Button("action.connect") {
                    onRequestPair()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var chatContent: some View {
        ChatScreen {
            transcriptArea
        } composer: {
            composerStack
        }
    }

    @ViewBuilder
    private var transcriptArea: some View {
        if let store = ownedConversationStore {
            VStack(spacing: 0) {
                if let earlier = jobsStore?.earlierEvents,
                   !earlier.isEmpty,
                   store.visibleMessages.count < 2 {
                    DisclosureGroup(isExpanded: $showEarlierHistory) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: Space.xs) {
                                ForEach(earlier.suffix(20)) { ev in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ev.role == "user" ? "You" : "Coco")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Palette.inkSecondary)
                                        Text(verbatim: ev.text)
                                            .font(.footnote)
                                            .foregroundStyle(Palette.inkPrimary)
                                            .textSelection(.enabled)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 3)
                                }
                            }
                            .padding(.horizontal, Space.base)
                            .padding(.bottom, Space.xs)
                        }
                        .frame(maxHeight: 180)
                    } label: {
                        Text("coco.earlier_history")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                    .padding(.horizontal, Space.base)
                    .padding(.vertical, Space.xs)
                    .background(Palette.warmSurface.opacity(0.6))
                }
                ChatView(
                store: store,
                runtimeID: ownedSession?.runtime,
                sessionTitle: String(localized: "personal.title"),
                sessionMarker: sessionMarker,
                isConnected: isHostReady,
                isSending: isSending || isPreparingSend,
                scrollToLatestRequest: scrollToLatestRequest,
                loadEarlierPullProgress: $loadEarlierPullProgress,
                scrollToMessageID: $scrollToMessageID,
                blockedQuestionRequestID: blockedQuestionRequestID,
                showAgentActivity: false,
                onQuestionSubmit: submitQuestion,
                onRetryMessage: retryFailedMessage
            )
            .environment(\.chatImageLoader, ownedImageLoader)
            .environment(\.chatFileLoader, ownedFileLoader)
            #if os(macOS)
            .environment(\.macConversationTextDocument, agent.textDocument)
            #endif
            .sheet(item: Binding(
                get: { ownedImageLoader?.diagrams.inspection },
                set: { ownedImageLoader?.diagrams.inspection = $0 }
            )) { inspection in
                ChatDiagramViewer(inspection: inspection)
            }
            .quickLookPreview(Binding(
                get: { ownedFileLoader?.quickLookURL ?? ownedImageLoader?.previewURL },
                set: { value in
                    if value == nil {
                        ownedFileLoader?.quickLookURL = nil
                        ownedImageLoader?.previewURL = nil
                    }
                }
            ))
            #if os(iOS)
            .floatingImagePreview(Binding(
                get: { ownedFileLoader?.floatingImagePreview ?? ownedImageLoader?.floatingPreview },
                set: { value in
                    if value == nil {
                        ownedFileLoader?.floatingImagePreview = nil
                        ownedImageLoader?.floatingPreview = nil
                    }
                }
            ))
            .fullScreenCover(item: Binding(
                get: { ownedFileLoader?.markdownPresentation },
                set: { if $0 == nil { ownedFileLoader?.dismissMarkdown() } }
            )) { presentation in
                MarkdownFileViewer(
                    presentation: presentation,
                    hostID: composerOwnerHostID,
                    loader: ownedFileLoader,
                    onRetry: { ownedFileLoader?.retryMarkdown() },
                    onDismiss: { ownedFileLoader?.dismissMarkdown() },
                    onSystemPreview: { url in ownedFileLoader?.viewerQuickLookURL = url }
                )
            }
            #endif
            }
        } else if agent.isStarting {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = agent.errorMessage {
            ContentUnavailableView {
                Label("personal.title", systemImage: "sparkles")
            } description: {
                Text(verbatim: error)
            } actions: {
                Button("action.retry") {
                    Task { await agent.ensureSession(appModel: appModel, feed: nil) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var composerStack: some View {
        VStack(spacing: 0) {
            if let jobsStore, !jobsStore.unreadProactiveEvents.isEmpty {
                VStack(spacing: Space.xs) {
                    ForEach(jobsStore.unreadProactiveEvents) { event in
                        HStack(alignment: .top, spacing: Space.sm) {
                            Image(systemName: event.kind == "job_failed" ? "exclamationmark.triangle.fill" : "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(event.kind == "job_failed" ? Palette.attentionWaiting : Palette.accent)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: event.text)
                                    .font(.footnote)
                                    .foregroundStyle(Palette.inkPrimary)
                                    .lineLimit(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if let sessionKey = event.deepLinkSessionKey,
                                   let onOpenCodingSession {
                                    Button {
                                        jobsStore.dismissProactive(through: event.seq)
                                        onOpenCodingSession(sessionKey)
                                    } label: {
                                        Label("coco.proactive.open_session", systemImage: "arrow.up.forward.square")
                                            .font(.caption.weight(.medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .accessibilityIdentifier("coco.proactive.open_session")
                                }
                            }
                            Button {
                                jobsStore.dismissProactive(through: event.seq)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Palette.inkSecondary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("action.dismiss"))
                            .accessibilityIdentifier("coco.proactive.dismiss")
                        }
                        .padding(.horizontal, Space.sm)
                        .padding(.vertical, Space.xs)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Palette.warmSurface)
                        )
                    }
                }
                .padding(.horizontal, Space.base)
                .padding(.vertical, Space.xs)
                #if os(macOS)
                .frame(maxWidth: 800 * interfaceScale)
                .frame(maxWidth: .infinity)
                #endif
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            if let composerError, !composerError.isEmpty {
                HStack(spacing: Space.sm) {
                    Text(verbatim: composerError)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkPrimary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        self.composerError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("action.dismiss"))
                }
                .interfacePadding(.horizontal, Space.base)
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
                            hostID: composerOwnerHostID,
                            sessionKey: composerSessionKey
                        )
                    },
                    onEdit: editQueuedItem,
                    onRemove: { item in
                        appModel.followUpQueue.remove(
                            id: item.id,
                            hostID: composerOwnerHostID,
                            sessionKey: composerSessionKey
                        )
                    },
                    onPause: {
                        appModel.followUpQueue.pause(hostID: composerOwnerHostID, sessionKey: composerSessionKey)
                    },
                    onResume: {
                        appModel.followUpQueue.resume(hostID: composerOwnerHostID, sessionKey: composerSessionKey)
                    },
                    onClear: {
                        appModel.followUpQueue.clear(hostID: composerOwnerHostID, sessionKey: composerSessionKey)
                    }
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            ComposerBar(
                text: $draft,
                attachments: $draftAttachments,
                fileAttachments: $draftFiles,
                isBusy: isSending || isPreparingSend,
                autoFocus: false,
                focusRequest: focusRequest,
                onFocusChange: { focused in
                    #if os(iOS)
                    if focused { scrollToLatestRequest += 1 }
                    #endif
                },
                history: promptHistory,
                onStop: stopAction,
                isStopping: isInterrupting,
                showsFollowUpContextAction: currentFollowUpSnapshot.shouldQueueNewFollowUp || !activeFollowUpQueue.isEmpty,
                modelParts: nil,
                modelCatalog: nil,
                canCollapseLargePaste: ownedConversationStore?.supportsInputFile == true,
                hasActiveCompletions: false,
                onSend: submitDraft,
                onFollowUp: followUpDraft,
                onRecallQueued: recallQueuedItem
            )
            #if os(macOS)
            .frame(maxWidth: 800 * interfaceScale)
            .frame(maxWidth: .infinity)
            #endif
        }
        .background(Palette.pageCanvas)
    }

    // MARK: - Ownership & State

    private var composerOwnerHostID: String {
        if let hostIDOverride, !hostIDOverride.isEmpty { return hostIDOverride }
        if let hostID = appModel.selectedHost?.hostID, !hostID.isEmpty { return hostID }
        if let hostID = appModel.connectedHostID, !hostID.isEmpty { return hostID }
        return ""
    }

    private var composerSessionKey: String {
        let hostID = composerOwnerHostID
        guard !hostID.isEmpty, agent.activeHostID == hostID else { return "" }
        return agent.activeSession?.key ?? agent.conversationStore?.sessionKey ?? ""
    }

    private var composerScope: CocoComposerScope {
        let hostID = composerOwnerHostID
        guard !hostID.isEmpty else { return .empty }
        return CocoComposerScope(hostID: hostID, sessionKey: composerSessionKey)
    }

    private var ownedSession: SessionSummary? {
        let hostID = composerOwnerHostID
        guard !hostID.isEmpty, agent.activeHostID == hostID else { return nil }
        return agent.activeSession
    }

    private var ownedConversationStore: ConversationStore? {
        let hostID = composerOwnerHostID
        guard let store = agent.conversationStore,
              !hostID.isEmpty,
              agent.activeHostID == hostID else { return nil }
        return store
    }

    private var ownedImageLoader: ChatImageLoader? {
        let hostID = composerOwnerHostID
        guard !hostID.isEmpty, agent.activeHostID == hostID else { return nil }
        return agent.imageLoader
    }

    private var ownedFileLoader: ChatFileLoader? {
        let hostID = composerOwnerHostID
        guard !hostID.isEmpty, agent.activeHostID == hostID else { return nil }
        return agent.fileLoader
    }

    private var isHostReady: Bool {
        guard let client = appModel.client,
              let store = ownedConversationStore,
              let boundClient = store.boundClient,
              let hostID = appModel.connectedHostID,
              hostID == composerOwnerHostID,
              hostID == agent.activeHostID,
              appModel.connectionState == .connected,
              client.state == .ready,
              boundClient === client else { return false }
        return true
    }

    private var isGenerating: Bool {
        guard let store = ownedConversationStore else { return false }
        return store.isAssistantWorking || store.hasRunningTool || !store.streamingDrafts.isEmpty
    }

    private var sessionMarker: SessionPresentation.StatusMarker? {
        if let session = ownedSession {
            return SessionPresentation.activityMarker(for: session)
        }
        return isGenerating ? .working : nil
    }

    private var promptHistory: [String] {
        guard let store = ownedConversationStore else { return [] }
        return store.visibleMessages
            .filter { $0.role.lowercased() == "user" }
            .compactMap { ($0.chatBodyText ?? $0.text)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var stopAction: (() -> Void)? {
        guard isGenerating,
              isHostReady,
              appModel.client?.hostCapabilities.sessionInterrupt == true else {
            return nil
        }
        return interruptTurn
    }

    private var activeFollowUpQueue: SessionFollowUpQueue {
        let hostID = composerOwnerHostID
        let key = composerSessionKey
        guard !hostID.isEmpty, !key.isEmpty else { return SessionFollowUpQueue() }
        return appModel.followUpQueue.queue(forHostID: hostID, sessionKey: key)
    }

    private var currentFollowUpSnapshot: FollowUpActivitySnapshot {
        FollowUpActivitySnapshot.resolve(
            session: ownedSession,
            store: ownedConversationStore,
            isSending: isSending || isPreparingSend,
            isHostReady: isHostReady
        )
    }

    // MARK: - Draft Persistence

    private func syncDraftForScope() {
        let newScope = composerScope
        guard !newScope.isEmpty else {
            isPreparingSend = false
            return
        }
        let saved: String?
        if !newScope.sessionKey.isEmpty {
            saved = ComposerDraftStore.load(hostID: newScope.hostID, sessionKey: newScope.sessionKey)
        } else {
            saved = nil
        }
        let previous = loadedDraftScope
        let next = CocoDraftPolicy.draftForScopeChange(
            currentDraft: draft,
            savedDraft: saved,
            previousScope: previous,
            newScope: newScope
        )
        if previous != newScope {
            isSending = false
            isPreparingSend = false
            isInterrupting = false
            composerError = nil
            blockedQuestionRequestID = nil
        }
        loadedDraftScope = newScope
        if next != draft { draft = next }
        if !newScope.sessionKey.isEmpty {
            persistDraft(draft)
        }
    }

    private func persistDraft(_ text: String) {
        let scope = composerScope
        guard !scope.isEmpty, !scope.sessionKey.isEmpty else { return }
        ComposerDraftStore.save(hostID: scope.hostID, sessionKey: scope.sessionKey, text: text)
    }

    private func clearPersistedDraft() {
        let scope = composerScope
        guard !scope.isEmpty, !scope.sessionKey.isEmpty else { return }
        ComposerDraftStore.remove(hostID: scope.hostID, sessionKey: scope.sessionKey)
    }

    // MARK: - Follow-Up Queue

    private func syncFollowUpSnapshot() {
        let hostID = composerOwnerHostID
        let key = composerSessionKey
        guard !hostID.isEmpty, !key.isEmpty else { return }
        appModel.followUpQueue.updateSnapshot(currentFollowUpSnapshot, hostID: hostID, sessionKey: key)
    }

    private func registerFollowUpDispatcher() {
        let hostID = composerOwnerHostID
        let key = composerSessionKey
        guard !hostID.isEmpty, !key.isEmpty else { return }
        appModel.followUpQueue.registerMountedDispatcher(
            token: followUpDispatcherToken,
            hostID: hostID,
            sessionKey: key
        ) { item in
            await dispatchQueuedItem(item)
        }
    }

    private func dispatchQueuedItem(_ item: FollowUpItem) async -> FollowUpDispatchResult {
        let converted = draftAttachments(from: item)
        let store: (any ConversationSendStore)? = ownedConversationStore
        let display = CocoSendDisplay(
            view: self,
            scope: composerScope,
            sentImages: converted.images,
            sentFiles: converted.files
        )
        switch sendCoordinator.beginQueuedComposerSend(
            store: store,
            display: display,
            text: item.text,
            images: item.images,
            files: item.files,
            isBusy: isSending || isPreparingSend,
            isHostReady: isHostReady
        ) {
        case .dispatched(let plan):
            let outcome = await sendCoordinator.runComposerSend(plan, store: store, display: display)
            switch outcome {
            case .sent: return .sent
            case .failed(let message): return .failed(message)
            }
        case .blockedByQuestion, .deferred:
            return .deferred
        case .rejected(let message):
            return .failed(message)
        }
    }

    private func editQueuedItem(_ item: FollowUpItem) {
        let hostID = composerOwnerHostID
        let key = composerSessionKey
        guard !hostID.isEmpty, !key.isEmpty,
              let removed = appModel.followUpQueue.remove(id: item.id, hostID: hostID, sessionKey: key) else {
            return
        }
        restoreQueuedItemToComposer(removed)
    }

    private func recallQueuedItem() -> Bool {
        let hostID = composerOwnerHostID
        let key = composerSessionKey
        guard !hostID.isEmpty, !key.isEmpty,
              let popped = appModel.followUpQueue.popLastEditable(hostID: hostID, sessionKey: key) else {
            return false
        }
        restoreQueuedItemToComposer(popped)
        return true
    }

    private func restoreQueuedItemToComposer(_ item: FollowUpItem) {
        draft = ComposerSendPolicy.restoredDraft(failedText: item.text, currentDraft: draft)
        let converted = draftAttachments(from: item)
        if !converted.images.isEmpty {
            restoreImages(from: converted.images)
        }
        if !converted.files.isEmpty {
            restoreFiles(from: converted.files)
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

    private func restoreImages(from images: [DraftImageAttachment]) {
        let restoringIDs = Set(images.map(\.id))
        draftAttachments = images + draftAttachments.filter { !restoringIDs.contains($0.id) }
    }

    private func restoreFiles(from files: [DraftFileAttachment]) {
        let restoringIDs = Set(files.map(\.id))
        draftFiles = files + draftFiles.filter { !restoringIDs.contains($0.id) }
    }

    // MARK: - Sending, Questions, Retry & Interrupt

    private func submitDraft(_ text: String, _ images: [DraftImageAttachment], _ files: [DraftFileAttachment]) {
        guard !isSending, !isPreparingSend else { return }
        composerError = nil
        if ownedConversationStore == nil {
            let submittedHost = composerOwnerHostID
            isPreparingSend = true
            Task { @MainActor in
                await agent.ensureSession(appModel: appModel, feed: nil)
                guard composerOwnerHostID == submittedHost else { return }
                loadedDraftScope = composerScope
                isPreparingSend = false
                guard ownedConversationStore != nil else {
                    composerError = agent.errorMessage ?? String(localized: "error.not_connected")
                    return
                }
                sendPreparedDraft(text: text, images: images, files: files)
            }
            return
        }
        sendPreparedDraft(text: text, images: images, files: files)
    }

    private func followUpDraft(_ text: String, _ images: [DraftImageAttachment], _ files: [DraftFileAttachment]) {
        let hostID = composerOwnerHostID
        let key = composerSessionKey
        if !hostID.isEmpty, !key.isEmpty,
           appModel.followUpQueue.shouldQueueFollowUp(
               hostID: hostID,
               sessionKey: key,
               snapshot: currentFollowUpSnapshot
           ) {
            let stagedImages = images.map { StagedSendImage(id: $0.id, base64: $0.base64, commandID: $0.commandID) }
            let stagedFiles = files.map { StagedSendFile(id: $0.id, name: $0.name, data: $0.data, commandID: $0.commandID) }
            _ = appModel.followUpQueue.enqueue(
                hostID: hostID,
                sessionKey: key,
                text: text,
                images: stagedImages,
                files: stagedFiles
            )
            return
        }
        submitDraft(text, images, files)
    }

    private func sendPreparedDraft(text: String, images: [DraftImageAttachment], files: [DraftFileAttachment]) {
        let stagedImages = images.map { StagedSendImage(id: $0.id, base64: $0.base64, commandID: $0.commandID) }
        let stagedFiles = files.map { StagedSendFile(id: $0.id, name: $0.name, data: $0.data, commandID: $0.commandID) }
        let store: (any ConversationSendStore)? = ownedConversationStore
        let display = CocoSendDisplay(view: self, scope: composerScope, sentImages: images, sentFiles: files)
        guard let plan = sendCoordinator.beginComposerSend(
            store: store,
            display: display,
            text: text,
            images: stagedImages,
            files: stagedFiles,
            isBusy: isSending,
            isHostReady: isHostReady
        ) else { return }
        Task { @MainActor in
            _ = await sendCoordinator.runComposerSend(plan, store: store, display: display)
        }
    }

    private func submitQuestion(_ requestID: String, answers: [NativeQuestionAnswer]) {
        if blockedQuestionRequestID == requestID {
            blockedQuestionRequestID = nil
        }
        let store: (any ConversationSendStore)? = ownedConversationStore
        let display = CocoSendDisplay(view: self, scope: composerScope, sentImages: [], sentFiles: [])
        guard let plan = sendCoordinator.beginQuestionSubmit(
            requestID: requestID,
            answers: answers,
            store: store,
            display: display,
            isBusy: isSending || isPreparingSend,
            isHostReady: isHostReady
        ) else { return }
        Task { @MainActor in
            await sendCoordinator.runQuestionSubmit(plan, store: store, display: display)
        }
    }

    private func retryFailedMessage(_ message: RichMessage) {
        let store: (any ConversationSendStore)? = ownedConversationStore
        let display = CocoSendDisplay(view: self, scope: composerScope, sentImages: [], sentFiles: [])
        guard let plan = sendCoordinator.beginRetrySend(
            message,
            store: store,
            display: display,
            isBusy: isSending || isPreparingSend,
            isHostReady: isHostReady
        ) else { return }
        Task { @MainActor in
            await sendCoordinator.runTextSend(plan, store: store, display: display)
        }
    }

    private func interruptTurn() {
        guard !isInterrupting, let ownedStore = ownedConversationStore else { return }
        let hostID = composerOwnerHostID
        let key = composerSessionKey
        if !hostID.isEmpty, !key.isEmpty {
            appModel.followUpQueue.pause(hostID: hostID, sessionKey: key)
        }
        isInterrupting = true
        composerError = nil
        Task { @MainActor in
            do {
                try await ownedStore.interrupt()
            } catch {
                composerError = error.localizedDescription
                isInterrupting = false
                return
            }
            for _ in 0..<40 where isGenerating {
                try? await Task.sleep(for: .milliseconds(200))
            }
            isInterrupting = false
        }
    }

    // MARK: - Coordinator Display Bridge

    @MainActor
    private final class CocoSendDisplay: ConversationSendDisplay {
        let view: CocoChatScreen
        let scope: CocoComposerScope
        let sentImages: [DraftImageAttachment]
        let sentFiles: [DraftFileAttachment]

        init(
            view: CocoChatScreen,
            scope: CocoComposerScope,
            sentImages: [DraftImageAttachment],
            sentFiles: [DraftFileAttachment]
        ) {
            self.view = view
            self.scope = scope
            self.sentImages = sentImages
            self.sentFiles = sentFiles
        }

        private var isCurrent: Bool {
            CocoDraftPolicy.shouldApplyCallback(scope: scope, currentScope: view.composerScope)
        }

        var composerDraft: String {
            get { view.draft }
            set {
                guard isCurrent else { return }
                view.draft = newValue
            }
        }

        func setSending(_ sending: Bool) {
            guard isCurrent else { return }
            view.isSending = sending
        }

        func scrollToLatest() {
            guard isCurrent else { return }
            view.scrollToLatestRequest += 1
        }

        func clearPersistedDraft() {
            guard isCurrent else { return }
            view.clearPersistedDraft()
        }

        func persistDraft(_ text: String) {
            guard isCurrent else { return }
            view.persistDraft(text)
        }

        func showError(_ message: String, haptic: ConversationSendHaptic?, operationID: UUID?) {
            guard isCurrent else { return }
            view.composerError = message
        }

        func clearError() {
            guard isCurrent else { return }
            view.composerError = nil
        }

        func emitHaptic(_ haptic: ConversationSendHaptic, operationID: UUID?) {}

        func beginHapticOperation() -> UUID { UUID() }

        func restoreImages(_ images: [StagedSendImage]) {
            guard isCurrent else { return }
            let byID = Dictionary(uniqueKeysWithValues: sentImages.map { ($0.id, $0) })
            let restored: [DraftImageAttachment] = images.compactMap { staged in
                if var existing = byID[staged.id] {
                    existing.commandID = staged.commandID
                    return existing
                }
                guard let data = Data(base64Encoded: staged.base64),
                      let preview = PlatformImage(data: data) else { return nil }
                var attachment = DraftImageAttachment(id: staged.id, base64: staged.base64, preview: preview)
                attachment.commandID = staged.commandID
                return attachment
            }
            view.restoreImages(from: restored)
        }

        func restoreFiles(_ files: [StagedSendFile]) {
            guard isCurrent else { return }
            let byID = Dictionary(uniqueKeysWithValues: sentFiles.map { ($0.id, $0) })
            let restored: [DraftFileAttachment] = files.map { staged in
                if var existing = byID[staged.id] {
                    existing.commandID = staged.commandID
                    return existing
                }
                var attachment = DraftFileAttachment(id: staged.id, name: staged.name, data: staged.data)
                attachment.commandID = staged.commandID
                return attachment
            }
            view.restoreFiles(from: restored)
        }

        func showQuestionPending() {
            guard isCurrent else { return }
            view.blockedQuestionRequestID = view.ownedConversationStore?.prompts.first?.requestID
            view.scrollToMessageID = "prompts"
        }
    }
}
