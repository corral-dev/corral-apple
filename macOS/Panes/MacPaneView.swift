import AppKit
import SwiftUI

/// One split pane: chat or terminal body with the header at the bottom.
/// The pane owns the
/// session's conversation so switching between chat and terminal keeps it
/// live (and its prompts card current) in both views.
struct MacPaneView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(AppModel.self) private var appModel
    @Environment(MacWorkspace.self) private var workspace
    @Environment(HostWorkflowFeed.self) private var workflowFeed: HostWorkflowFeed?
    @Environment(HostSessionFeed.self) private var sessionFeed: HostSessionFeed?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macPaneLifetime) private var lifetime
    let session: SessionSummary
    let metadataStore: SessionListStore?
    var allowsClose = true
    var autoFocusComposer = false
    private let retainedPaneWidth: CGFloat

    @State private var store: ConversationStore?
    @State private var showingWorkflowID: String?
    @State private var measuredCardFit: Bool?
    @State private var terminalVisited = false
    @State private var terminalPromptRequest: TerminalPromptRequest?
    @State private var promptStatus: TerminalPromptRowStatus?
    @State private var chatVisited = false
    /// Tracks the collapsed prompts button's hover so it can show the
    /// pointing-hand cursor over the terminal/chat text (whose I-beam would
    /// otherwise show through the floating button).
    @State private var promptsButtonHover = false
    /// Non-observed serial holder: only read in `onDisappear` to ignore stale
    /// stop tasks, so bumping it in `onAppear` must not trigger a SwiftUI pass.
    private final class VisibilityBox { var serial = 0 }
    @State private var visibility = VisibilityBox()

    init(session: SessionSummary, metadataStore: SessionListStore?, allowsClose: Bool = true,
         autoFocusComposer: Bool = false, retainedStore: ConversationStore? = nil,
         retainedPaneWidth: CGFloat = 0) {
        self.session = session
        self.metadataStore = metadataStore
        self.allowsClose = allowsClose
        self.autoFocusComposer = autoFocusComposer
        self.retainedPaneWidth = retainedPaneWidth
        _store = State(initialValue: retainedStore)
    }

    private var mode: MacWorkspace.PaneMode { workspace.mode(for: session.key) }

    /// Key-scoped live metadata so title, activity dots, and menu actions update
    /// reactively without `MacPaneSurface` re-wrapping the pane's `NSHostingView`.
    private var liveSession: SessionSummary {
        metadataStore?.observedSession(for: session.key) ?? session
    }

    // MARK: - Prompts card (design: Prompts card)

    private var prompts: [RichMessage] {
        store?.userPrompts ?? []
    }

    private var cardReserve: CGFloat {
        MacPromptsCard.reserve(for: workspace.promptsCardDefaultWidth ?? MacPromptsCard.width)
    }

    private var cardBesideThreshold: CGFloat {
        (cardReserve + MacPromptsCard.minimumReadingWidth) * interfaceScale
    }

    /// Only this threshold affects the rest of the pane. The overlay reads its
    /// own exact width and height without rebuilding the chat or terminal.
    private var cardFitsBeside: Bool {
        measuredCardFit ?? (retainedPaneWidth >= cardBesideThreshold)
    }

    /// This session's own remembered card state; before the person chooses,
    /// the pane default applies (terminal shows it, chat only where it fits
    /// beside the conversation). Never derived from another pane.
    private var cardOpen: Bool {
        workspace.promptsCardChoice(for: session.key) ?? (mode == .terminal || cardFitsBeside)
    }

    private var reservesCardMargin: Bool {
        cardFitsBeside && cardOpen && !prompts.isEmpty
    }

    @ViewBuilder
    private var promptsCard: some View {
        let prompts = prompts
        if !prompts.isEmpty {
            if cardOpen {
                let fitsBeside = cardFitsBeside
                MacPromptsCardViewport(
                    fitsBeside: fitsBeside,
                    preferredWidth: workspace.promptsCardDefaultWidth
                ) { layout in
                    MacPromptsCard(
                        prompts: prompts,
                        isOpen: promptsCardBinding,
                        width: layout.width,
                        overContent: !fitsBeside,
                        onTerminal: mode == .terminal,
                        maxListHeight: layout.maxListHeight,
                        maxResizeWidth: layout.maxResizeWidth,
                        status: mode == .terminal ? promptStatus : nil,
                        canInsertIntoComposer: !SessionActionsMenu.isReadonly(access: appModel.connectedAccess),
                        isCustomWidth: workspace.promptsCardDefaultWidth != nil,
                        onSelect: selectPrompt,
                        onCopy: { prompt in
                            let text = UserPromptActions.copyableText(for: prompt)
                            workspace.copyPrompt(text, key: session.key)
                        },
                        onInsertIntoComposer: { prompt in
                            let text = UserPromptActions.copyableText(for: prompt)
                            workspace.insertIntoComposer(text, in: session.key)
                        },
                        onCopyAll: {
                            let all = UserPromptActions.copyAllText(from: prompts)
                            workspace.copyAllPrompts(all, key: session.key)
                        },
                        onJumpLatest: jumpToLatest,
                        onCommitWidth: { workspace.setPromptsCardDefaultWidth($0) }
                    )
                    .interfacePadding(.top, Space.md)
                    .interfacePadding(.trailing, Space.md)
                }
            } else {
                promptsCollapsedButton(count: prompts.count)
                    .interfacePadding(.top, Space.md)
                    .interfacePadding(.trailing, Space.md)
            }
        }
    }

    /// Collapsed Your prompts: a circular bubble button floating at the
    /// pane's top trailing corner (48pt circle). The disc stays neutral
    /// glass so content reads through it; only the bubble glyph takes the
    /// system accent (green here). The whole button is translucent.
    /// Tapping it grows the card from the same corner; the pane title no
    /// longer toggles the card.
    private func promptsCollapsedButton(count: Int) -> some View {
        Button {
            workspace.focus(session.key)
            workspace.requestKeyFocus(session.key)
            withAnimation(MacMotion.disclosure(reduceMotion: reduceMotion)) {
                workspace.setPromptsCardOpen(true, for: session.key)
            }
        } label: {
            Image(systemName: "bubble")
                .interfaceFont(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .interfaceFrame(width: 48, height: 48)
                .contentShape(Circle())
                .background(.bar, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        }
        .buttonStyle(PressableButtonStyle())
        .opacity(0.8)
        .onHover { hovering in
            guard hovering != promptsButtonHover else { return }
            promptsButtonHover = hovering
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            // A disappearing hovered button must release its cursor push,
            // or the hand lingers after the button is gone.
            if promptsButtonHover { NSCursor.pop(); promptsButtonHover = false }
        }
        .help(Text("mac.prompts.show"))
        .accessibilityLabel(Text("mac.prompts.title \(count)"))
        .accessibilityIdentifier("corral.prompts.toggle")
        .contextMenu {
            let allPrompts = UserPromptActions.copyAllText(from: prompts)
            Group {
                Button {
                    workspace.focus(session.key)
                    workspace.requestKeyFocus(session.key)
                    withAnimation(MacMotion.disclosure(reduceMotion: reduceMotion)) {
                        workspace.setPromptsCardOpen(true, for: session.key)
                    }
                } label: {
                    Label("mac.prompts.show", systemImage: "bubble")
                }

                Button {
                    workspace.copyAllPrompts(allPrompts, key: session.key)
                } label: {
                    Label("prompts.menu.copy_all", systemImage: "list.bullet.clipboard")
                }
                .disabled(allPrompts.isEmpty)
            }
            .labelStyle(.titleAndIcon)
            .tint(nil)
        }
        .transition(.scale(scale: 0.96, anchor: .topTrailing).combined(with: .opacity))
    }

    private func selectPrompt(_ prompt: RichMessage) {
        guard mode == .terminal else {
            workspace.scrollToPrompt(ConversationTimelineItem.message(prompt).id, in: session.key)
            return
        }
        // A second click on the row being located does not restart it.
        if promptStatus?.seq == prompt.seq, promptStatus?.kind == .locating { return }
        var generation = store?.promptHistoryGeneration ?? 0
        #if DEBUG
        // `CORRAL_INSPECTION_STALE_GENERATION=1`: model a host history rebuild.
        if ProcessInfo.processInfo.environment["CORRAL_INSPECTION_STALE_GENERATION"] == "1" { generation -= 1 }
        #endif
        let request = TerminalPromptRequest(seq: prompt.seq, generation: generation, text: prompt.text)
        terminalPromptRequest = request
        promptStatus = TerminalPromptRowStatus(locating: request)
    }

    /// The card's last row: return this pane to its latest position without
    /// switching Chat/Terminal (owner requirement 2026-10-25).
    private func jumpToLatest() {
        workspace.scrollToLatest(in: session.key)
    }

    private var promptsCardBinding: Binding<Bool> {
        Binding(
            get: { cardOpen },
            set: { workspace.setPromptsCardOpen($0, for: session.key) }
        )
    }

    private var attachedWorkflows: [WorkflowRunSummary] {
        workflowFeed?.workflows(forSessionRef: session.key) ?? []
    }

    var body: some View {
        let threshold = cardBesideThreshold
        let usesNativeMount = lifetime != nil
        let sessionWorkflows = attachedWorkflows
        VStack(spacing: 0) {
            if let wfID = showingWorkflowID, let wfFeed = workflowFeed {
                MacWorkflowsDetailView(
                    feed: wfFeed,
                    wfID: wfID,
                    sessionFeed: sessionFeed,
                    isReadonly: SessionActionsMenu.isReadonly(access: appModel.connectedAccess),
                    onOpenSession: { sessionRef in
                        showingWorkflowID = nil
                        if sessionRef != session.key,
                           let target = sessionFeed?.listStore.session(for: sessionRef) {
                            workspace.open(target.key, sessions: sessionFeed?.listStore.windowSessions ?? [], takeKeys: true)
                        }
                    }
                )
                .id("\(wfFeed.host.hostID):\(wfID)")
                .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
                    // Beside the conversation the card takes the trailing margin and
                    // either presentation shifts aside; elsewhere it floats over content.
                    // Animated only when the person opens or closes the card (its
                    // buttons use withAnimation). A split change that makes the card
                    // stop fitting must not interpolate the reading width: that
                    // reflowed every visible message on every frame of the change.
                    .interfacePadding(.trailing, reservesCardMargin ? cardReserve : 0)
                    .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
                    // The strip behind the floating card is pane background too:
                    // terminal keeps its emulator black, chat keeps grouped gray.
                    .background(mode == .terminal ? Color(nsColor: TerminalAppearance.background) : Color(.systemGroupedBackground))
                    .overlay(alignment: .topTrailing) { promptsCard }
                    .overlay {
                        if mode == .chat, store != nil {
                            MacPaneLightboxOverlayHost(
                                loader: retainedImageLoader(for: workspace.paneSurfaces.entry(for: session.key))
                            )
                        }
                    }
                    .onGeometryChange(for: Bool.self) { $0.size.width >= threshold } action: { fits in
                        if fits != cardFitsBeside { measuredCardFit = fits }
                    }
                    .onChange(of: threshold) { _, nextThreshold in
                        let paneWidth = workspace.paneFrames[session.key]?.width ?? retainedPaneWidth
                        if paneWidth > 0 {
                            let fits = paneWidth >= nextThreshold
                            if fits != cardFitsBeside { measuredCardFit = fits }
                        }
                    }
            }
            MacPaneHeader(
                session: liveSession,
                isFocused: false,
                focusSignal: workspace.paneSignal(for: session.key),
                allowsClose: allowsClose,
                cardReserve: showingWorkflowID == nil && reservesCardMargin ? cardReserve : 0,
                attachedWorkflows: sessionWorkflows,
                showingWorkflowID: $showingWorkflowID,
                onSelectWorkflow: { showingWorkflowID = $0 }
            )
            .background(Palette.pageCanvas)
        }
        #if DEBUG
        .onChange(of: sessionWorkflows.first?.wfID, initial: true) { _, firstWF in
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectWorkflowsDemo"),
               showingWorkflowID == nil,
               let firstWF {
                showingWorkflowID = firstWF
            }
        }
        #endif
        .overlay {
            if !usesNativeMount {
                // A retained host has its own global coordinates; its AppKit
                // mount already publishes the pane frame in window coordinates.
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        workspace.paneFrames[session.key] = frame
                    }
            }
        }
        .onAppear { prepareStore() }
        .expiringPromptStatus($promptStatus)
        .onChange(of: mode, initial: true) { _, current in
            if current == .terminal && !terminalVisited { terminalVisited = true }
            if current == .chat && !chatVisited { chatVisited = true }
            if current != .terminal {
                promptStatus = nil
                terminalPromptRequest = nil
            }
            if current != .chat,
               let existingLoader = workspace.paneSurfaces.existingEntry(for: session.key)?.imageLoaderStorage as? ChatImageLoader,
               existingLoader.macLightbox != nil {
                existingLoader.macLightbox = nil
            }
        }
        #if DEBUG
        .onChange(of: prompts.count, initial: true) { _, _ in
            MacInteractionInspectionPrompts.shared[session.key] = prompts
        }
        .task { await MacPromptJumpInspection.run(key: session.key, workspace: workspace) { prompts } }
        .task { await MacCopyInspection.run(key: session.key, workspace: workspace) }
        .task(id: prompts.count) {
            MacPromptStatusInspection.start(key: session.key, mode: mode, prompts: { prompts },
                                            select: selectPrompt, status: { promptStatus })
        }
        .task { await MacTerminalReturnInspection.inspectColdChatIfRequested(appModel: appModel) }
        .task { await MacSelectionDragInspection.run(key: session.key, workspace: workspace) }
        .task(id: store.map(ObjectIdentifier.init)) {
            MacTerminalPromptInspection.start(session: session, store: store, workspace: workspace)
            MacLatestInspection.start(session: session, store: store, workspace: workspace, appModel: appModel)
        }
        #endif
        .background {
            MacPaneConnection(sessionKey: session.key, lifetime: lifetime, store: store,
                              prepareStore: { prepareStore() }, resetStore: { store = nil }) {
                if let frame = workspace.paneSurfaces.existingEntry(for: session.key)?.lastFrame {
                    workspace.paneFrames[session.key] = frame
                }
                metadataStore?.markReadLocally(key: session.key)
            }
        }
        .onAppear { metadataStore?.markReadLocally(key: session.key) }
        .onDisappear {
            guard lifetime == nil else { return }
            workspace.paneFrames[session.key] = nil
            let owned = store
            let ticket = visibility.serial
            let key = session.key
            let box = visibility
            Task { @MainActor in
                // A reappearance bumps the serial in prepareStore(); skip the
                // stop so it cannot land after the new start(). The key check
                // covers a fresh view instance (new @State) reopening the same
                // retained store while this task was in flight.
                guard ticket == box.serial,
                      !workspace.paneKeys.contains(key) else { return }
                await owned?.stop()
            }
        }
    }

    /// The terminal sits beneath the chat at a fixed position once visited, so
    /// its native emulator keeps its screen while chat is shown. It hides
    /// itself natively; SwiftUI visibility modifiers here would re-insert the
    /// AppKit view and force a synchronous window layout on every switch.
    @ViewBuilder
    private var content: some View {
        ZStack {
            if mode == .terminal || terminalVisited {
                MacTerminalPaneSlot(
                    session: session,
                    signal: workspace.paneSignal(for: session.key),
                    lifetime: lifetime,
                    isTerminalMode: mode == .terminal,
                    promptRequest: terminalPromptRequest,
                    onPromptOutcome: { request, outcome in
                        promptStatus = promptStatus?.finishing(request, with: outcome)
                    },
                    onScrollRead: acknowledgeTerminalScrollRead
                )
                .id(session.key)
            }
            if mode == .chat || chatVisited {
                if let store {
                    let entry = workspace.paneSurfaces.entry(for: session.key)
                    let loader = retainedImageLoader(for: entry)
                    let signal = workspace.paneSignal(for: session.key)
                    let document = entry.textDocument()
                    MacChatSurface(
                        isPresented: mode == .chat,
                        configKey: MacChatSurfaceKey(
                            session: session,
                            storeID: ObjectIdentifier(store),
                            metadataID: metadataStore.map(ObjectIdentifier.init),
                            loaderID: ObjectIdentifier(loader),
                            documentID: ObjectIdentifier(document),
                            autoFocusComposer: autoFocusComposer
                        )
                    ) {
                        MacChatPaneContent(
                            session: session,
                            autoFocusComposer: autoFocusComposer,
                            metadataStore: metadataStore,
                            store: store,
                            signal: signal,
                            imageLoader: loader,
                            document: document,
                            onComposerFocusChange: { focused in
                                if focused { workspace.composerDidGainFocus(session.key) }
                            },
                            onDidCreateSession: { created in workspace.openCreated(created, asPane: true) }
                        )
                    }
                } else {
                    ProgressView().interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func retainedImageLoader(for entry: MacPaneSurfaceCache.Entry) -> ChatImageLoader {
        let hostID = appModel.selectedHost?.hostID ?? appModel.connectedHostID ?? ""
        if let existing = entry.imageLoaderStorage as? ChatImageLoader {
            existing.bind(client: appModel.client, hostID: hostID)
            return existing
        }
        let created = ChatImageLoader(client: appModel.client, hostID: hostID, sessionKey: session.key)
        entry.imageLoaderStorage = created
        return created
    }

    private func acknowledgeTerminalScrollRead() {
        guard let store, metadataStore?.markReadLocally(key: session.key) == true else { return }
        Task { await store.markRead() }
    }

    @discardableResult
    private func prepareStore() -> ConversationStore? {
        visibility.serial &+= 1
        if let store {
            store.applyWarmedTailIfAvailable()
            lifetime?.bind(store)
            #if DEBUG
            if MacSessionSwitchInspection.enabled {
                MacSessionSwitchInspection.stores[session.key] = store
                if MacSessionSwitchInspection.preparationMs[session.key] == nil {
                    MacSessionSwitchInspection.preparationMs[session.key] = 0
                }
            }
            #endif
            return store
        }
        #if DEBUG
        let preparationStart = ContinuousClock.now
        #endif
        let entry = workspace.paneSurfaces.entry(for: session.key)
        let currentIdentity = appModel.client.map(ObjectIdentifier.init)
        // Rebuilds reuse the retained conversation when it still belongs to
        // the current connection; a replaced client gets a fresh store so the
        // pane resubscribes instead of idling on a dead connection.
        if let retained = entry.store,
           retained.clientIdentity == currentIdentity || appModel.client == nil {
            retained.applyWarmedTailIfAvailable()
            store = retained
            lifetime?.bind(retained)
            #if DEBUG
            if MacSessionSwitchInspection.enabled {
                MacSessionSwitchInspection.stores[session.key] = retained
                if MacSessionSwitchInspection.preparationMs[session.key] == nil {
                    MacSessionSwitchInspection.preparationMs[session.key] = 0
                }
            }
            #endif
            return retained
        }
        let hostID = appModel.selectedHost?.hostID ?? appModel.connectedHostID ?? ""
        let created = ConversationStore(
            sessionKey: session.key,
            client: appModel.client,
            live: session.live,
            attention: session.attention,
            hostID: hostID
        )
        if let metadataStore {
            created.bindMetadataStore(metadataStore)
        }
        store = created
        entry.store = created
        lifetime?.bind(created)
        #if DEBUG
        if MacSessionSwitchInspection.enabled {
            MacSessionSwitchInspection.stores[session.key] = created
            MacSessionSwitchInspection.preparationMs[session.key] = MacSessionSwitchInspection.milliseconds(
                preparationStart.duration(to: .now)
            )
        }
        #endif
        return created
    }
}

/// Pane header at the bottom, single pane or split: the title focuses the pane,
/// then its attention dots; the kebab (session menu) and Close
/// show while the pointer is over the header. Your prompts opens from the
/// circular bubble button at the pane's top trailing corner, never from the
/// title. The focused session's accent title identifies where typing goes in
/// both a lone pane and a split; the reading area and composer stay neutral.
struct MacPaneHeader: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(AppModel.self) private var appModel
    @Environment(MacWorkspace.self) private var workspace
    let session: SessionSummary
    let isFocused: Bool
    var focusSignal: MacWorkspace.PaneSignal? = nil
    var allowsClose = true
    /// Trailing width the conversation yields to a beside prompts card
    /// (mirrors the content's reserve so the title column tracks the reading
    /// column, not the full pane). Zero when the card floats or is closed.
    var cardReserve: CGFloat = 0
    var attachedWorkflows: [WorkflowRunSummary] = []
    var showingWorkflowID: Binding<String?> = .constant(nil)
    var onSelectWorkflow: ((String?) -> Void)? = nil

    @State private var hovering = false

    private var effectiveFocused: Bool { focusSignal?.showsFocus ?? isFocused }

    /// Fixed trailing slot for the hover-only session menu + close buttons
    /// (two 24pt icon slots plus the gap), inside the readable column so a
    /// long title never runs under them.
    static let hoverSlotWidth: CGFloat = TouchTarget.iconVisual * 2 + Space.xs
    static let titlePointSize: CGFloat = 17

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                // Keep the existing title reading edge; this whole strip is the drag handle.
                titleButton
                    .layoutPriority(1)
                projectLabel
                if let phase = appModel.restarts.phase(for: session.key) {
                    SessionRestartStatusLabel(phase: phase, font: .system(size: 12), compact: true)
                        .interfacePadding(.leading, 8)
                        .fixedSize()
                } else {
                    statusDotsView
                }
                if let primaryWF = attachedWorkflows.first {
                    workflowToggleControl(primary: primaryWF)
                        .interfacePadding(.leading, Space.sm)
                }
                Spacer(minLength: Space.sm)
            }
            .frame(maxHeight: .infinity)
            .modifier(MacPaneReorderHandle(key: session.key))
            // Hover-only buttons live in a fixed trailing slot inside the
            // readable column, so their right edge tracks the conversation
            // and composer (owner request 2026-11-07); the slot keeps its
            // width while hidden so the title never reflows when they appear.
            // Outside the reorder handle: buttons are actions, not drags.
            HStack(spacing: 0) {
                sessionMenu
                if allowsClose {
                    closeButton
                        .interfacePadding(.leading, Space.xs)
                }
            }
            .frame(width: Self.hoverSlotWidth * interfaceScale, alignment: .trailing)
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
        }
        // The title lives in the same centered readable column as the
        // conversation and composer (owner request 2026-11-07: both reading
        // edges align with the content, not the pane edge).
        .chatReadableColumn()
        // Same yielded space as the conversation above: an open beside card
        // narrows the reading column, and the title column follows it.
        .interfacePadding(.trailing, cardReserve)
        .interfacePadding(.horizontal, Space.md)
        .interfaceFrame(height: 40)
        .modifier(MacPaneMoveActions(key: session.key))
        .animation(MacMotion.state, value: hovering)
        .animation(MacMotion.state, value: SessionPresentation.activityMarker(for: session))
        .animation(MacMotion.state, value: SessionPresentation.hasUnread(for: session))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { focusPane() }
        .accessibilityAddTraits(effectiveFocused ? .isSelected : [])
    }

    /// The title focuses the pane. Your prompts opens from the circular
    /// bubble button at the top trailing corner, not from the title.
    /// Accent + weight identify the current session in a lone pane or split,
    /// without a line, outline, colored surface or conversation dimming.
    private var titleColor: Color {
        effectiveFocused ? Palette.accent : .secondary
    }

    private var titleButton: some View {
        Button {
            focusPane()
        } label: {
            Text(verbatim: SessionPresentation.displayTitle(for: session))
                .interfaceFont(.system(size: Self.titlePointSize, weight: effectiveFocused ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(titleColor)
                .macActivePaneTitleWave(isActive: effectiveFocused)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: titleHelp))
        .accessibilityLabel(Text(verbatim: SessionPresentation.displayTitle(for: session)))
    }

    /// The project names the pane among splits; it shortens before the title
    /// (owner report 2026-10-20).
    @ViewBuilder
    private var projectLabel: some View {
        let project = SessionPresentation.projectName(from: session)
        if !project.isEmpty {
            Text(verbatim: project)
                .interfaceFont(.system(size: Self.titlePointSize, weight: .regular))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .interfacePadding(.leading, 8)
                .accessibilityLabel(Text(verbatim: project))
        }
    }

    /// Kebab: the system ellipsis turned upright (no vertical variant ships).
    private var sessionMenu: some View {
        Menu {
            MacSessionMenuItems(session: session)
        } label: {
            Image(systemName: "ellipsis")
                .interfaceFont(.system(size: 13, weight: .semibold))
                .rotationEffect(.degrees(90))
                .foregroundStyle(Color.secondary)
                .interfaceFrame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("session.actions.menu"))
        .accessibilityLabel(Text("session.actions.menu"))
        .accessibilityIdentifier("corral.session.actions")
    }

    private func focusPane() {
        workspace.focus(session.key)
        workspace.requestKeyFocus(session.key)
    }

    @ViewBuilder
    private func workflowToggleControl(primary: WorkflowRunSummary) -> some View {
        let isShowing = showingWorkflowID.wrappedValue != nil
        if attachedWorkflows.count > 1 && !isShowing {
            Menu {
                ForEach(attachedWorkflows) { run in
                    Button {
                        focusPane()
                        onSelectWorkflow?(run.wfID)
                    } label: {
                        Text(verbatim: "\(run.name) (\(run.counts.completed)/\(run.counts.total))")
                    }
                }
            } label: {
                workflowCapsuleLabel(run: primary, isShowing: false)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } else {
            Button {
                focusPane()
                onSelectWorkflow?(isShowing ? nil : primary.wfID)
            } label: {
                workflowCapsuleLabel(run: primary, isShowing: isShowing)
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private func workflowCapsuleLabel(run: WorkflowRunSummary, isShowing: Bool) -> some View {
        HStack(spacing: 5 * interfaceScale) {
            Image(systemName: isShowing ? "bubble.left.and.bubble.right" : "point.3.connected.trianglepath.dotted")
                .interfaceFont(.system(size: 11, weight: .semibold))
            Text(isShowing ? "workflows.pane.back_to_chat" : "workflows.pane.toggle_workflow")
                .interfaceFont(.system(size: 11, weight: .medium))
            if !isShowing, run.isActive || run.isProblem {
                Circle()
                    .fill(MacWorkflowFormatting.statusColor(run.status, counts: run.counts))
                    .interfaceFrame(width: 6, height: 6)
            }
        }
        .foregroundStyle(isShowing ? Palette.accent : Color(nsColor: .secondaryLabelColor))
        .interfacePadding(.horizontal, 8)
        .interfacePadding(.vertical, 3)
        .background(
            (isShowing ? Palette.accent.opacity(0.14) : Color.primary.opacity(0.06)),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                isShowing ? Palette.accent.opacity(0.35) : Color.primary.opacity(0.10),
                lineWidth: 0.75
            )
        )
    }

    /// Attention dots follow the title text, so the title itself never moves.
    @ViewBuilder
    private var statusDotsView: some View {
        let dots = statusDots
        if !dots.isEmpty {
            HStack(spacing: 4 * interfaceScale) {
                ForEach(dots.indices, id: \.self) { index in
                    Circle()
                        .fill(dots[index])
                        .interfaceFrame(width: 7, height: 7)
                        .transition(.opacity)
                }
            }
            .interfacePadding(.leading, 6)
            .accessibilityHidden(true)
        }
    }

    private var titleHelp: String {
        let title = SessionPresentation.displayTitle(for: session)
        let agent = Palette.runtimeDisplayName(session.runtime)
        let project = SessionPresentation.projectName(from: session)
        let path = SessionPresentation.fullWorkspacePath(from: session)
        var lines = [title]
        let identity = [agent, project].filter { !$0.isEmpty }.joined(separator: " · ")
        if !identity.isEmpty { lines.append(identity) }
        if !path.isEmpty { lines.append(path) }
        return lines.joined(separator: "\n")
    }

    private var closeButton: some View {
        Button {
            workspace.closePane(session.key)
        } label: {
            Image(systemName: "xmark")
                .interfaceFont(.system(size: 11, weight: .semibold))
                .interfaceFrame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.secondary)
        .help(Text("mac.pane.close"))
        .accessibilityLabel(Text("mac.pane.close"))
    }

    /// Activity dot first, then the independent red unread overlay.
    private var statusDots: [Color] {
        var dots: [Color] = []
        if let activity = SessionPresentation.activityMarker(for: session) {
            dots.append(markerColor(activity))
        }
        if SessionPresentation.hasUnread(for: session) {
            dots.append(markerColor(.unread))
        }
        return dots
    }

    private func markerColor(_ marker: SessionPresentation.StatusMarker) -> Color {
        switch marker {
        case .waiting: Palette.attentionWaiting
        case .working: Palette.attentionWorking
        case .unread: Palette.attentionUnread
        case .recent: .clear
        }
    }


}

extension EnvironmentValues {
    /// Session keys of the panes currently on screen (split or board page).
    @Entry var macVisiblePaneKeys: [String] = []
}

/// Identity of the connection a pane's subscriptions belong to.
struct PaneConnectionKey: Hashable {
    let sessionKey: String
    let client: ObjectIdentifier?
    let ready: Bool
}

extension ConversationStore {
    var clientIdentity: ObjectIdentifier? { boundClient.map(ObjectIdentifier.init) }
}

/// Keep subscription observation outside the expensive conversation layout.
/// Driven directly by `MacPaneLifetime.onPresentationChange` so hiding and
/// revealing warm chat panes never triggers a SwiftUI ViewGraph transaction.
private struct MacPaneConnection: View {
    @Environment(AppModel.self) private var appModel
    let sessionKey: String
    let lifetime: MacPaneLifetime?
    let store: ConversationStore?
    let prepareStore: () -> ConversationStore?
    let resetStore: () -> Void
    let onPresented: () -> Void

    @State private var controller = Controller()

    @MainActor
    private final class Controller {
        var task: Task<Void, Never>?
        var sessionKey = ""
        var clientIdentity: ObjectIdentifier?
        var isReady = false
        weak var lifetime: MacPaneLifetime?
        weak var store: ConversationStore?
        var prepareStore: (() -> ConversationStore?)?
        var resetStore: (() -> Void)?
        var onPresented: (() -> Void)?

        func sync(
            sessionKey: String,
            clientIdentity: ObjectIdentifier?,
            isReady: Bool,
            lifetime: MacPaneLifetime?,
            store: ConversationStore?,
            prepareStore: @escaping () -> ConversationStore?,
            resetStore: @escaping () -> Void,
            onPresented: @escaping () -> Void
        ) {
            let keyChanged = self.sessionKey != sessionKey
                || self.clientIdentity != clientIdentity
                || self.isReady != isReady
                || self.lifetime !== lifetime
            self.sessionKey = sessionKey
            self.clientIdentity = clientIdentity
            self.isReady = isReady
            self.store = store
            self.prepareStore = prepareStore
            self.resetStore = resetStore
            self.onPresented = onPresented
            if self.lifetime !== lifetime {
                self.lifetime?.onPresentationChange = nil
                self.lifetime = lifetime
            }
            lifetime?.onPresentationChange = { [weak self] presented in
                guard let self else { return }
                if presented {
                    self.onPresented?()
                    self.restartTask()
                } else {
                    self.task?.cancel()
                    self.task = nil
                }
            }
            if keyChanged {
                restartTask()
            }
        }

        func restartTask() {
            task?.cancel()
            task = nil
            guard isReady, lifetime?.isPresented ?? true else { return }
            let expectedClient = clientIdentity
            let lifetime = self.lifetime
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                await lifetime?.waitForSuspension()
                guard !Task.isCancelled, self.isReady, lifetime?.isPresented ?? true else { return }
                if let store = self.store, store.clientIdentity != expectedClient {
                    await store.stop()
                    self.resetStore?()
                }
                guard let owned = self.prepareStore?() else { return }
                // Cached conversations already paint on frame 0; a short grace
                // lets rapid sidebar browsing cancel obsolete watch/prompt RPCs
                // before they churn the main thread.
                if !owned.messages.isEmpty {
                    try? await Task.sleep(for: .milliseconds(45))
                    guard !Task.isCancelled, self.isReady, lifetime?.isPresented ?? true else { return }
                }
                async let readMark: Void = owned.markRead()
                await owned.start()
                for attempt in 1...4 where owned.loadError != nil && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(400 * attempt))
                    await owned.retry()
                }
                await readMark
            }
        }

        func teardown() {
            task?.cancel()
            task = nil
            lifetime?.onPresentationChange = nil
        }
    }

    private var isReady: Bool { appModel.connectionState == .connected && appModel.client != nil }

    var body: some View {
        let ready = isReady
        let client = appModel.clientIdentity
        let _ = controller.sync(
            sessionKey: sessionKey,
            clientIdentity: client,
            isReady: ready,
            lifetime: lifetime,
            store: store,
            prepareStore: prepareStore,
            resetStore: resetStore,
            onPresented: onPresented
        )
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onDisappear { controller.teardown() }
    }
}

/// Keeps per-pane terminal focus/latest/presentation observation inside the
/// terminal slot so chat-only panes never observe workspace focus or
/// presentation transitions.
private struct MacTerminalPaneSlot: View {
    let session: SessionSummary
    let signal: MacWorkspace.PaneSignal
    let lifetime: MacPaneLifetime?
    let isTerminalMode: Bool
    let promptRequest: TerminalPromptRequest?
    let onPromptOutcome: (UUID, TerminalPromptOutcome) -> Void
    let onScrollRead: @MainActor @Sendable () -> Void

    var body: some View {
        let _ = { lifetime?.tracksTerminalPresentation = true }()
        let presented = isTerminalMode && (lifetime?.terminalIsPresented ?? true)
        MacTerminalPane(
            session: session,
            isFocused: signal.isFocused && isTerminalMode,
            isPresented: presented,
            promptRequest: promptRequest,
            latestRequest: signal.terminalLatestSerial,
            onPromptOutcome: onPromptOutcome
        )
        .environment(\.conversationScrollReadAction, onScrollRead)
    }
}

/// Reads per-pane focus and scroll signals inside the hosted chat surface so
/// `MacChatSurface` does not reassign `rootView` on unrelated pane updates.
private struct MacChatPaneContent: View {
    let session: SessionSummary
    let autoFocusComposer: Bool
    let metadataStore: SessionListStore?
    let store: ConversationStore
    let signal: MacWorkspace.PaneSignal
    let imageLoader: ChatImageLoader
    let document: MacConversationTextDocument
    let onComposerFocusChange: (Bool) -> Void
    let onDidCreateSession: (SessionSummary) -> Void

    var body: some View {
        SessionDetailView(
            session: session,
            autoFocusComposer: autoFocusComposer,
            metadataStore: metadataStore,
            injectedStore: store,
            injectedImageLoader: imageLoader,
            composerFocusRequest: signal.composerFocusSerial,
            onComposerFocusChange: onComposerFocusChange,
            scrollRequest: signal.scrollRequest,
            composerInsertRequest: signal.composerInsertRequest,
            externalScrollToLatestRequest: signal.latestScrollSerial,
            onDidCreateSession: onDidCreateSession
        )
        .environment(\.macConversationTextDocument, document)
        .environment(\.chatWorkingDirectory, session.cwd)
        .environment(\.macLightboxHostedByPane, true)
        .id(ObjectIdentifier(store))
        .environment(\.composerRecedes, signal.composerRecedes)
    }
}

/// Hosts `MacImageLightboxOverlay` at pane level above `promptsCard` and outside
/// `reservesCardMargin`, isolating `macLightbox` observation from `MacPaneView.body`.
private struct MacPaneLightboxOverlayHost: View {
    let loader: ChatImageLoader

    var body: some View {
        ZStack {
            if let lightbox = loader.macLightbox {
                MacImageLightboxOverlay(item: lightbox) {
                    loader.macLightbox = nil
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.14), value: loader.macLightbox?.id)
    }
}

private struct MacChatSurfaceKey: Equatable {
    let session: SessionSummary
    let storeID: ObjectIdentifier
    let metadataID: ObjectIdentifier?
    let loaderID: ObjectIdentifier
    let documentID: ObjectIdentifier
    let autoFocusComposer: Bool
}

/// Retain the chat's native table, row hosts, selection and composer while the
/// terminal is presented. Reuses MacPaneSurface's native hiding/deferred-layout
/// boundary; SwiftUI visibility modifiers would remount its native children.
private struct MacChatSurface<Content: View>: NSViewRepresentable {
    @Environment(AppModel.self) private var appModel
    @Environment(MacWorkspace.self) private var workspace
    @Environment(\.macPaneLifetime) private var lifetime
    var isPresented: Bool
    var configKey: MacChatSurfaceKey
    @ViewBuilder var content: () -> Content

    struct EnvironmentSnapshot: Equatable {
        let appModel: ObjectIdentifier
        let workspace: ObjectIdentifier
        let lifetime: ObjectIdentifier?
        let interfaceScale: CGFloat
        let colorScheme: ColorScheme
        let locale: Locale
        let calendar: Calendar
        let timeZone: TimeZone
        let layoutDirection: LayoutDirection
        let font: Font?
        let controlSize: ControlSize
        let dynamicTypeSize: DynamicTypeSize
    }

    struct AppliedKey: Equatable {
        let content: MacChatSurfaceKey
        let env: EnvironmentSnapshot
    }

    final class Coordinator {
        var applied: AppliedKey?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MacPaneHostingView {
        let view = MacPaneHostingView(rootView: AnyView(EmptyView()))
        view.sizingOptions = []
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: MacPaneHostingView, context: Context) {
        if !isPresented, let responder = view.window?.firstResponder as? NSView,
           responder.isDescendant(of: view) {
            view.window?.makeFirstResponder(nil)
        }
        if view.isHidden != !isPresented {
            view.isHidden = !isPresented
        }
        guard isPresented else { return }
        let env = context.environment
        let next = AppliedKey(
            content: configKey,
            env: EnvironmentSnapshot(
                appModel: ObjectIdentifier(appModel),
                workspace: ObjectIdentifier(workspace),
                lifetime: lifetime.map(ObjectIdentifier.init),
                interfaceScale: env.interfaceScale,
                colorScheme: env.colorScheme,
                locale: env.locale,
                calendar: env.calendar,
                timeZone: env.timeZone,
                layoutDirection: env.layoutDirection,
                font: env.font,
                controlSize: env.controlSize,
                dynamicTypeSize: env.dynamicTypeSize
            )
        )
        guard context.coordinator.applied != next else { return }
        context.coordinator.applied = next
        view.rootView = AnyView(content()
            .environment(appModel)
            .environment(workspace)
            .environment(\.macPaneLifetime, lifetime)
            .environment(\.interfaceScale, env.interfaceScale)
            .environment(\.colorScheme, env.colorScheme)
            .environment(\.locale, env.locale)
            .environment(\.calendar, env.calendar)
            .environment(\.timeZone, env.timeZone)
            .environment(\.layoutDirection, env.layoutDirection)
            .environment(\.font, env.font)
            .environment(\.controlSize, env.controlSize)
            .environment(\.dynamicTypeSize, env.dynamicTypeSize))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacPaneHostingView,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}
