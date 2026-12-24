import Foundation
import Observation

/// Manages Coco's canonical Corral Agent session on the currently connected host so Coco
/// runs as a real conversational + tool-capable agent (Pi / Claude / Codex / etc.)
/// shared across Mac and iPhone while staying isolated from the coding-session sidebar.
@MainActor
@Observable
final class CocoAgentSessionStore {
    static let shared = CocoAgentSessionStore()

    private(set) var activeHostID: String?
    private(set) var activeSession: SessionSummary?
    private(set) var previewSession: SessionSummary?
    private(set) var previewHostID: String?
    private(set) var conversationStore: ConversationStore?
    private(set) var imageLoader: ChatImageLoader?
    private(set) var fileLoader: ChatFileLoader?
    #if os(macOS)
    private(set) var textDocument = MacConversationTextDocument()
    #endif
    private(set) var isStarting = false
    private(set) var isResolving = false
    private(set) var isFeatureDisabled = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var activeClientIdentity: ObjectIdentifier?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var observedHostID: String?
    @ObservationIgnored private var observedClientIdentity: ObjectIdentifier?
    @ObservationIgnored private var ensureHostID: String?
    @ObservationIgnored private var ensureClientIdentity: ObjectIdentifier?
    @ObservationIgnored private var startToken: UUID?
    @ObservationIgnored private var startingHostID: String?
    @ObservationIgnored private var startingClientIdentity: ObjectIdentifier?
    @ObservationIgnored private var previewRefreshHostID: String?
    @ObservationIgnored private var sessionGeneration = 0

    var preferredRuntimeID: String? {
        didSet {
            if let preferredRuntimeID, !preferredRuntimeID.isEmpty {
                UserDefaults.standard.set(preferredRuntimeID, forKey: Self.preferredRuntimeDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.preferredRuntimeDefaultsKey)
            }
        }
    }

    private static let preferredRuntimeDefaultsKey = "corral.coco.preferredRuntime"

    static func sessionDefaultsKey(for hostID: String) -> String {
        "corral.coco.sessionKey.\(hostID)"
    }

    static func savedSessionKey(for hostID: String) -> String? {
        guard !hostID.isEmpty else { return nil }
        guard let saved = UserDefaults.standard.string(forKey: sessionDefaultsKey(for: hostID)),
              !saved.isEmpty else {
            return nil
        }
        return saved
    }

    private init() {
        self.preferredRuntimeID = UserDefaults.standard.string(forKey: Self.preferredRuntimeDefaultsKey)
    }

    func availableRuntimes(appModel: AppModel) -> [RuntimeEntry] {
        let live = appModel.connectedRuntimes.filter(\.isInstalled)
        if !live.isEmpty { return live }
        if let hostID = appModel.connectedHostID ?? appModel.selectedHost?.hostID,
           let cached = AppModel.loadCachedRuntimes(for: hostID),
           !cached.isEmpty {
            return cached
        }
        return []
    }

    func resolvedRuntime(appModel: AppModel, requestedID: String? = nil) -> RuntimeEntry? {
        let available = availableRuntimes(appModel: appModel)
        guard !available.isEmpty else { return nil }
        if let requestedID,
           let match = available.first(where: { $0.id.caseInsensitiveCompare(requestedID) == .orderedSame }) {
            return match
        }
        if let preferredRuntimeID,
           let match = available.first(where: { $0.id.caseInsensitiveCompare(preferredRuntimeID) == .orderedSame }) {
            return match
        }
        for id in CocoSessionPolicy.runtimePreferenceOrder {
            if let match = available.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
                return match
            }
        }
        return available.first
    }

    /// Synchronously prepares the cached Coco `ConversationStore` so frame 0 renders
    /// persisted transcript history even while offline or reconnecting. Never drops
    /// an already-loaded conversation on a transient disconnect for the same host.
    func prepareCachedSession(hostID: String, client: RemoteClient?) {
        guard !hostID.isEmpty else { return }
        if let activeHostID, activeHostID != hostID {
            detachForHostSwitch()
        }
        guard let savedKey = Self.savedSessionKey(for: hostID) else { return }
        if activeHostID == hostID, conversationStore?.sessionKey == savedKey {
            if let client, activeClientIdentity != ObjectIdentifier(client) {
                imageLoader?.bind(client: client, hostID: hostID)
                fileLoader?.bind(client: client, hostID: hostID)
            }
            return
        }
        let conv = ConversationStore(
            sessionKey: savedKey,
            client: client,
            live: false,
            attention: .none,
            hostID: hostID
        )
        // Only install the cached store synchronously when it already holds
        // persisted messages; mounting an empty unstarted store flashes
        // "No messages yet" before `ensureSession` resolves or discovers that
        // Coco is disabled on the host.
        guard !conv.visibleMessages.isEmpty else { return }
        CocoSessionIsolation.register(sessionKey: savedKey)
        let imgLoader = ChatImageLoader(client: client, hostID: hostID, sessionKey: savedKey)
        let docLoader = ChatFileLoader(client: client, hostID: hostID, sessionKey: savedKey)
        activeHostID = hostID
        activeClientIdentity = client.map(ObjectIdentifier.init)
        conversationStore = conv
        imageLoader = imgLoader
        fileLoader = docLoader
        #if os(macOS)
        textDocument = MacConversationTextDocument()
        #endif
    }

    /// Read-only preview discovery for the iPhone pinned Coco row. Never creates a session.
    func refreshPreview(appModel: AppModel, hostID: String) async {
        guard !hostID.isEmpty,
              appModel.connectionState == .connected,
              appModel.connectedHostID == hostID,
              let client = appModel.client else {
            return
        }
        if previewRefreshHostID == hostID { return }
        previewRefreshHostID = hostID
        defer {
            if previewRefreshHostID == hostID {
                previewRefreshHostID = nil
            }
        }

        switch await probeCanonicalMainSession(client: client) {
        case .found(let mainSession):
            guard appModel.connectedHostID == hostID, appModel.client === client else { return }
            isFeatureDisabled = false
            CocoSessionIsolation.register(sessionKey: mainSession.key)
            UserDefaults.standard.set(mainSession.key, forKey: Self.sessionDefaultsKey(for: hostID))
            previewHostID = hostID
            previewSession = mainSession
            // Also register any legacy Coco loop session keys in the client-side isolation set
            // so stale Smart List caches can never display them inside coding groups.
            await registerAllLegacyCocoKeys(client: client)
            return
        case .featureDisabled:
            guard appModel.connectedHostID == hostID, appModel.client === client else { return }
            previewSession = nil
            return
        case .unavailable:
            break
        }

        if let savedKey = Self.savedSessionKey(for: hostID) {
            do {
                let fetched = try await client.call(
                    WireProtocol.mSessionGet,
                    params: ["key": savedKey],
                    as: SessionSummary.self
                )
                guard appModel.connectedHostID == hostID, appModel.client === client else { return }
                if CocoSessionPolicy.isCocoSession(fetched) {
                    CocoSessionIsolation.register(sessionKey: fetched.key)
                    previewHostID = hostID
                    previewSession = fetched
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                // Fall through to discovery list.
            }
        }

        if let discovered = await discoverExistingSession(client: client) {
            guard appModel.connectedHostID == hostID, appModel.client === client else { return }
            CocoSessionIsolation.register(sessionKey: discovered.key)
            UserDefaults.standard.set(discovered.key, forKey: Self.sessionDefaultsKey(for: hostID))
            previewHostID = hostID
            previewSession = discovered
        }
    }

    func ensureSession(appModel: AppModel, feed: HostSessionFeed?) async {
        let targetHostID = appModel.connectedHostID ?? appModel.selectedHost?.hostID ?? ""
        if !targetHostID.isEmpty {
            prepareCachedSession(hostID: targetHostID, client: appModel.client)
        }
        guard appModel.connectionState == .connected,
              let hostID = appModel.connectedHostID,
              let client = appModel.client else {
            return
        }
        let clientID = ObjectIdentifier(client)
        observedHostID = hostID
        observedClientIdentity = clientID
        if activeHostID == hostID,
           activeClientIdentity == clientID,
           activeSession != nil,
           conversationStore != nil {
            errorMessage = nil
            return
        }
        // A different connected host must never see the previous host's
        // conversation while its own session is loading.
        if let activeHostID, activeHostID != hostID {
            detachForHostSwitch()
        }
        if isStarting {
            if startingHostID == hostID { return }
            startToken = nil
            isStarting = false
            startingHostID = nil
            startingClientIdentity = nil
        }
        if ensureHostID == hostID, ensureClientIdentity == clientID { return }
        ensureHostID = hostID
        ensureClientIdentity = clientID
        defer {
            if ensureHostID == hostID, ensureClientIdentity == clientID {
                ensureHostID = nil
                ensureClientIdentity = nil
            }
        }

        let generation = sessionGeneration
        isResolving = true
        isFeatureDisabled = false
        defer {
            isResolving = false
        }

        // Step 0: Prefer canonical fast front-office virtual session (`coco:main`) when supported.
        switch await probeCanonicalMainSession(client: client) {
        case .found(let mainSession):
            guard generation == sessionGeneration,
                  appModel.connectedHostID == hostID,
                  appModel.client === client else { return }
            attach(session: mainSession, hostID: hostID, client: client)
            return
        case .featureDisabled:
            guard generation == sessionGeneration,
                  appModel.connectedHostID == hostID,
                  appModel.client === client else { return }
            applyFeatureDisabled(hostID: hostID)
            return
        case .unavailable:
            break
        }

        // Step 1: fast path via cached sessionKey.
        if let savedKey = Self.savedSessionKey(for: hostID) {
            do {
                let fetched = try await client.call(
                    WireProtocol.mSessionGet,
                    params: ["key": savedKey],
                    as: SessionSummary.self
                )
                guard generation == sessionGeneration,
                      appModel.connectedHostID == hostID,
                      appModel.client === client else { return }
                if CocoSessionPolicy.isCocoSession(fetched) {
                    attach(session: fetched, hostID: hostID, client: client)
                    return
                }
                // The saved key now names a non-Coco session; clear and discover.
                clearSavedSessionKey(savedKey, hostID: hostID)
            } catch let error as RemoteCallError where error.code == WireProtocol.eFeatureDisabled {
                guard generation == sessionGeneration,
                      appModel.connectedHostID == hostID,
                      appModel.client === client else { return }
                applyFeatureDisabled(hostID: hostID)
                return
            } catch let error as RemoteCallError where error.code == WireProtocol.eNotFound {
                guard generation == sessionGeneration,
                      appModel.connectedHostID == hostID,
                      appModel.client === client else { return }
                clearSavedSessionKey(savedKey, hostID: hostID)
            } catch is CancellationError {
                return
            } catch {
                guard generation == sessionGeneration,
                      appModel.connectedHostID == hostID,
                      appModel.client === client else { return }
                // Transient lookup failure: keep cached conversation in place only if populated.
                if activeHostID != hostID || conversationStore?.visibleMessages.isEmpty != false {
                    errorMessage = error.localizedDescription
                }
                return
            }
        }

        // Step 2: cross-device discovery via `sessions.list(scope: "coco")`.
        if let discovered = await discoverExistingSession(client: client) {
            guard generation == sessionGeneration,
                  appModel.connectedHostID == hostID,
                  appModel.client === client else { return }
            attach(session: discovered, hostID: hostID, client: client)
            return
        }

        // Step 3: only when the host truly has zero Coco sessions, create one.
        await startNewSession(appModel: appModel, feed: feed, runtimeID: nil)
    }

    func startNewSession(
        appModel: AppModel,
        feed: HostSessionFeed?,
        runtimeID: String? = nil
    ) async {
        guard let hostID = appModel.connectedHostID, let client = appModel.client else {
            errorMessage = String(localized: "error.not_connected")
            return
        }
        let clientID = ObjectIdentifier(client)
        observedHostID = hostID
        observedClientIdentity = clientID
        if let activeHostID, activeHostID != hostID {
            detachForHostSwitch()
        }
        guard !isStarting else { return }
        guard let runtime = resolvedRuntime(appModel: appModel, requestedID: runtimeID) else {
            errorMessage = String(localized: "personal.agent.no_runtime")
            return
        }
        if let runtimeID, !runtimeID.isEmpty {
            preferredRuntimeID = runtime.id
        }

        let token = UUID()
        sessionGeneration += 1
        startToken = token
        isStarting = true
        startingHostID = hostID
        startingClientIdentity = clientID
        errorMessage = nil
        defer {
            if startToken == token {
                startToken = nil
                isStarting = false
                startingHostID = nil
                startingClientIdentity = nil
            }
        }

        do {
            let session = try await SessionCreationCoordinator.create(
                hostID: hostID,
                runtimeID: runtime.id,
                cwd: "",
                supportsReceipts: client.hostCapabilities.sessionCreateReceipts,
                scope: "coco",
                call: { method, params in try await client.call(method, params: params) }
            )
            guard startToken == token,
                  appModel.connectedHostID == hostID,
                  appModel.client === client,
                  observedHostID == hostID,
                  observedClientIdentity == clientID else { return }
            attach(session: session, hostID: hostID, client: client)
        } catch let error as RemoteCallError where error.code == WireProtocol.eFeatureDisabled {
            applyFeatureDisabled(hostID: hostID)
        } catch let error as RemoteCallError {
            errorMessage = error.message
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func handleCreatedOrMigratedSession(_ session: SessionSummary, hostID: String, client: RemoteClient, feed: HostSessionFeed?) {
        guard observedHostID == hostID,
              observedClientIdentity == ObjectIdentifier(client) else { return }
        attach(session: session, hostID: hostID, client: client)
    }

    /// Seamlessly starts a fresh backend loop session when the daemon reports
    /// an unbound rotated active loop (`active_loop.session_key == nil`).
    func handleRotatedLoopIfNeeded(appModel: AppModel, feed: HostSessionFeed?, preferredRuntime: String) async {
        guard !CocoSessionPolicy.isCanonicalMainKey(activeSession?.key) else { return }
        guard appModel.connectionState == .connected,
              !isStarting else { return }
        await startNewSession(appModel: appModel, feed: feed, runtimeID: preferredRuntime)
    }

    private enum CanonicalMainProbeResult {
        case found(SessionSummary)
        case featureDisabled
        case unavailable
    }

    private func probeCanonicalMainSession(client: RemoteClient) async -> CanonicalMainProbeResult {
        do {
            let fetched = try await client.call(
                WireProtocol.mSessionGet,
                params: ["key": CocoSessionPolicy.canonicalMainKey],
                as: SessionSummary.self
            )
            return CocoSessionPolicy.isCocoSession(fetched) ? .found(fetched) : .unavailable
        } catch let error as RemoteCallError where error.code == WireProtocol.eFeatureDisabled {
            return .featureDisabled
        } catch {
            return .unavailable
        }
    }

    private func applyFeatureDisabled(hostID: String) {
        watchTask?.cancel()
        watchTask = nil
        let previousStore = conversationStore
        conversationStore = nil
        activeHostID = hostID
        activeClientIdentity = nil
        activeSession = nil
        if previewHostID == hostID {
            previewSession = nil
        }
        imageLoader = nil
        fileLoader = nil
        #if os(macOS)
        textDocument = MacConversationTextDocument()
        #endif
        isFeatureDisabled = true
        errorMessage = nil
        if let previousStore {
            Task { @MainActor in await previousStore.stop() }
        }
    }

    private func registerAllLegacyCocoKeys(client: RemoteClient) async {
        do {
            let response = try await client.call(
                WireProtocol.mSessionsList,
                params: ["scope": "coco", "limit": 20],
                as: SessionsListResponse.self
            )
            for s in response.sessions where CocoSessionPolicy.isCocoSession(s) {
                CocoSessionIsolation.register(sessionKey: s.key)
            }
        } catch {
            // Best-effort isolation hardening only.
        }
    }

    private func discoverExistingSession(client: RemoteClient) async -> SessionSummary? {
        do {
            let response = try await client.call(
                WireProtocol.mSessionsList,
                params: ["scope": "coco", "limit": 20],
                as: SessionsListResponse.self
            )
            for s in response.sessions where CocoSessionPolicy.isCocoSession(s) {
                CocoSessionIsolation.register(sessionKey: s.key)
            }
            return CocoSessionPolicy.selectPreferredExistingSession(from: response.sessions)
        } catch {
            return nil
        }
    }

    private func clearSavedSessionKey(_ savedKey: String, hostID: String) {
        let key = Self.sessionDefaultsKey(for: hostID)
        if UserDefaults.standard.string(forKey: key) == savedKey {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func detachForHostSwitch() {
        sessionGeneration += 1
        startToken = nil
        isStarting = false
        isResolving = false
        isFeatureDisabled = false
        startingHostID = nil
        startingClientIdentity = nil
        ensureHostID = nil
        ensureClientIdentity = nil
        watchTask?.cancel()
        watchTask = nil
        let previousStore = conversationStore
        conversationStore = nil
        activeHostID = nil
        activeClientIdentity = nil
        activeSession = nil
        imageLoader = nil
        fileLoader = nil
        #if os(macOS)
        textDocument = MacConversationTextDocument()
        #endif
        errorMessage = nil
        if let previousStore {
            Task { @MainActor in await previousStore.stop() }
        }
    }

    #if DEBUG
    func seedForInspection(hostID: String, store: ConversationStore) {
        activeHostID = hostID
        conversationStore = store
        isFeatureDisabled = false
        isStarting = false
        isResolving = false
        errorMessage = nil
    }

    func resetForTesting() {
        watchTask?.cancel()
        watchTask = nil
        conversationStore = nil
        activeHostID = nil
        activeClientIdentity = nil
        activeSession = nil
        previewHostID = nil
        previewSession = nil
        imageLoader = nil
        fileLoader = nil
        isStarting = false
        isResolving = false
        isFeatureDisabled = false
        errorMessage = nil
    }
    #endif

    private func attach(
        session: SessionSummary,
        hostID: String,
        client: RemoteClient
    ) {
        watchTask?.cancel()
        watchTask = nil
        let previousStore = conversationStore

        CocoSessionIsolation.register(sessionKey: session.key)
        UserDefaults.standard.set(session.key, forKey: Self.sessionDefaultsKey(for: hostID))
        let conv = ConversationStore(
            sessionKey: session.key,
            client: client,
            live: session.live,
            attention: session.attention,
            hostID: hostID
        )
        let imgLoader = ChatImageLoader(client: client, hostID: hostID, sessionKey: session.key)
        let docLoader = ChatFileLoader(client: client, hostID: hostID, sessionKey: session.key)
        activeHostID = hostID
        activeClientIdentity = ObjectIdentifier(client)
        activeSession = session
        previewHostID = hostID
        previewSession = session
        conversationStore = conv
        imageLoader = imgLoader
        fileLoader = docLoader
        #if os(macOS)
        textDocument = MacConversationTextDocument()
        #endif
        isFeatureDisabled = false
        errorMessage = nil

        watchTask = Task { @MainActor [weak conv] in
            if let previousStore {
                await previousStore.stop()
            }
            guard let conv, !Task.isCancelled else { return }
            await conv.start()
            for attempt in 1...4 where conv.loadError != nil && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400 * attempt))
                guard !Task.isCancelled else { break }
                await conv.retry()
            }
        }
    }
}
