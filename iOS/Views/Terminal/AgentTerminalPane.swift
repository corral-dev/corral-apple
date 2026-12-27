import SwiftUI

/// Agent terminal pane backed by `MobileTerminalSessions` so opened terminals
/// outlive transient detail mounts (Back navigation, session switches, Chat
/// toggles, and `NavigationSplitView` relocation) and reveal immediately on return.
struct AgentTerminalPane: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MobileTerminalSessions.self) private var terminals
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let session: SessionSummary
    let isPresented: Bool
    /// Visible beneath a sheet: the stream stays live but takes no input.
    var inputSuspended = false
    var promptRequest: TerminalPromptRequest? = nil
    /// Reports how a prompt request ended, for the tapped row's status.
    var onPromptOutcome: (UUID, TerminalPromptOutcome) -> Void = { _, _ in }
    var onBackgroundColorChange: (TerminalRGB?) -> Void = { _ in }

    @State private var sampledBackground: TerminalRGB?
    @State private var handledPromptRequest: UUID?

    private var terminal: MobileTerminalSessions.Terminal? {
        terminals.terminal(for: session.key, client: appModel.client)
    }

    private var stream: RemoteTerminalStream? { terminal?.stream }
    private var sawLive: Bool { stream?.hasBeenLive ?? false }
    private var hasScreen: Bool { sawLive || terminal?.view.hasScreen == true }
    private var isResuming: Bool { terminals.isResuming(session.key, client: appModel.client) }
    private var resumed: Bool { terminals.hasResumed(session.key, client: appModel.client) }

    var body: some View {
        ZStack {
            if let terminal, showsEmulator {
                RetainedShellTerminalView(
                    host: terminal.view,
                    isPresented: isPresented,
                    sceneActive: scenePhase == .active,
                    allowsInput: isActive && isReady && !isReadonly && !inputSuspended && terminal.stream.phase == .live,
                    isAgent: true,
                    usesIdentityBackground: SessionPresentation.titleIcon(in: session.title) != nil,
                    fontSize: CGFloat(appModel.mobileTerminalFontSize),
                    onFontSizeChange: { appModel.mobileTerminalFontSize = $0 },
                    onBackgroundColorChange: { rgb in
                        terminal.sampledBackground = rgb
                        sampledBackground = rgb
                        onBackgroundColorChange(rgb)
                    }
                )
            }
            if isPresented { status }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(isPresented)
        .accessibilityHidden(!isPresented)
        .background {
            if isPresented { SessionIdentityBackground(title: session.title) }
        }
        .background {
            if isPresented { background }
        }
        .onAppear {
            syncCachedBackground()
        }
        .onChange(of: terminal?.sampledBackground, initial: true) { _, _ in
            syncCachedBackground()
        }
        .task(id: isActive && isReady && !isReadonly && needsStart) {
            guard isActive, isReady, !isReadonly, needsStart else { return }
            resume()
        }
        .task(id: ConnectionKey(client: appModel.clientIdentity, active: isActive && isReady,
                                hosted: session.hosted || resumed)) {
            openTerminal()
        }
        .onChange(of: session.hosted) { _, hosted in
            if hosted, isActive, isReady, !isResuming, stream?.phase == .ended, let client = appModel.client {
                terminals.restart(session.key, client: client)
            }
        }
        .onChange(of: isPresented) { _, presented in
            if presented {
                syncCachedBackground()
            }
        }
        .onChange(of: colorScheme) { _, _ in
            if stream == nil {
                sampledBackground = nil
                onBackgroundColorChange(nil)
            }
        }
        .task(id: TerminalPromptTaskKey(request: promptRequest?.id, stream: stream.map(ObjectIdentifier.init),
                                         presented: isPresented, ready: stream?.phase == .live)) {
            guard isPresented, let request = promptRequest, handledPromptRequest != request.id else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            if runsElsewhere || (stream?.phase == .ended && (!needsStart || isReadonly)) {
                handledPromptRequest = request.id
                onPromptOutcome(request.id, .failed)
                return
            }
            // The outcome reaches only the tapped row's status; the terminal
            // itself never shows popups, banners or fallback controls.
            guard let stream, stream.phase == .live else { return }
            let outcome = await stream.navigatePrompt(seq: request.seq, historyGeneration: request.generation,
                                                      text: request.text)
            if !Task.isCancelled { handledPromptRequest = request.id }
            onPromptOutcome(request.id, outcome)
        }
    }

    private var isActive: Bool { isPresented && scenePhase == .active }
    private var isReady: Bool { appModel.connectionState == .connected && appModel.client != nil }
    private var isReadonly: Bool { SessionActionsMenu.isReadonly(access: appModel.connectedAccess) }

    /// Any stopped or ended session in terminal view auto-resumes natively
    /// (owner ruling 2026-12-05: no "This session isn't running / Restart" UI).
    private var needsStart: Bool {
        guard !isResuming else { return false }
        if let stream { return stream.phase == .ended }
        return !session.hosted && !session.live && !resumed
    }

    private var runsElsewhere: Bool {
        stream == nil && !isResuming && session.live && !session.hosted && !resumed
    }

    private var showsEmulator: Bool {
        !runsElsewhere && stream?.phase != .ended && !isResuming
    }

    private func openTerminal() {
        guard isActive, isReady, !isResuming, let client = appModel.client, session.hosted || resumed else { return }
        terminals.open(session.key, client: client, fontSize: CGFloat(appModel.mobileTerminalFontSize))
    }

    private func syncCachedBackground() {
        guard let rgb = terminal?.sampledBackground ?? terminal?.view.currentBackgroundRGB else { return }
        if sampledBackground != rgb {
            sampledBackground = rgb
        }
        if isPresented {
            onBackgroundColorChange(rgb)
        }
    }

    @ViewBuilder
    private var status: some View {
        if isResuming {
            waitingIndicator
        } else if runsElsewhere {
            ContentUnavailableView {
                Label("terminal.running_elsewhere.title", systemImage: "macwindow.on.rectangle")
            } description: {
                Text("terminal.running_elsewhere.description")
            }
        } else if let stream {
            if stream.phase != .live && (!hasScreen || !isReady || stream.phase == .ended) {
                waitingIndicator
            }
        } else {
            waitingIndicator
        }
    }

    private var waitingIndicator: some View {
        ProgressView {
            Text(appModel.connectionState == .reconnecting ? "connection.reconnecting" : "connection.connecting")
        }
        .padding(.horizontal, Space.base)
        .padding(.vertical, Space.md)
        .modifier(FloatingCapsuleSurface(shape: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous), reduceTransparency: reduceTransparency, colorScheme: colorScheme))
    }

    private func resume(force: Bool = true) {
        guard isActive, isReady, !isReadonly, !isResuming, let client = appModel.client else { return }
        terminals.resume(
            session.key,
            client: client,
            fontSize: CGFloat(appModel.mobileTerminalFontSize),
            force: force
        )
    }

    private var background: Color {
        (sampledBackground ?? terminal?.sampledBackground ?? TerminalColorScheme.forAppearance(isDark: colorScheme == .dark).backgroundRGB).swiftUIColor
    }

    private struct ConnectionKey: Hashable {
        let client: ObjectIdentifier?
        let active: Bool
        let hosted: Bool
    }
}
