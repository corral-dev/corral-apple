import Foundation
import Observation

/// 会话对话状态：消息列表、提问选项与错误可见状态。
///
/// 实时底部状态条改由 `TerminalStore` 提供——同一连接上重复 `screen.watch`
/// 会被服务端当成已订阅而返回空首帧，并在 `unwatch` 时误伤仍在看画面的一方。
@MainActor
@Observable
final class ConversationStore {
    private(set) var messages: [RichMessage] = [] {
        didSet {
            tailDirty = true
            refreshTimeline()
        }
    }
    private var forkMessages: [RichMessage]? {
        didSet {
            tailDirty = true
            refreshTimeline()
        }
    }
    /// Source history stays visible until the destination supplies its own usable tail.
    /// Destination local sends remain visible during that interval.
    var visibleMessages: [RichMessage] {
        guard let forkMessages else { return messages }
        return forkMessages + messages.filter(\.isLocal)
    }

    private(set) var streamingDrafts: [StreamingDraft] = [] {
        didSet {
            if oldValue != streamingDrafts {
                refreshStreamingTimeline()
            }
        }
    }
    @ObservationIgnored private var historyRowCount = 0
    @ObservationIgnored private var nextStreamSeq = -1_000_000
    @ObservationIgnored private var streamSeqByID: [String: Int] = [:]
    @ObservationIgnored private var suppressTimelineRefresh = false

    private func withBatchedTimelineUpdate(_ body: () -> Void) {
        let wasSuppressed = suppressTimelineRefresh
        suppressTimelineRefresh = true
        body()
        suppressTimelineRefresh = wasSuppressed
        if !wasSuppressed {
            refreshTimeline()
        }
    }

    private func refreshTimeline() {
        guard !suppressTimelineRefresh else { return }
        userPromptsCacheSeqs = nil
        var next = ConversationMessagePolicy.timelineItems(from: visibleMessages, preserving: timelineItems)
        historyRowCount = next.count
        next.append(contentsOf: ConversationMessagePolicy.streamingItems(from: streamingDrafts))
        // An equal assignment still notifies Observation and rebuilds rows.
        if next != timelineItems {
            timelineItems = next
            recordTimelineRefresh(changed: true)
        } else {
            recordTimelineRefresh(changed: false)
        }
        refreshRunningToolFlag()
    }

    private func refreshStreamingTimeline() {
        guard !suppressTimelineRefresh else { return }
        // The retained history projection is unchanged; drafts only own this suffix.
        let suffix = historyRowCount..<timelineItems.count
        let next = ConversationMessagePolicy.streamingItems(from: streamingDrafts)
        if !timelineItems[suffix].elementsEqual(next) {
            timelineItems.replaceSubrange(suffix, with: next)
            recordTimelineRefresh(changed: true)
        } else {
            recordTimelineRefresh(changed: false)
        }
    }

    private func recordTimelineRefresh(changed: Bool) {
        #if DEBUG
        if changed {
            ConversationStore.timelineRebuilds &+= 1
        } else {
            ConversationStore.timelineSkips &+= 1
        }
        #endif
    }

    /// Whether any message carries a running non-question tool. ChatView reads
    /// this per body evaluation; scanning all tools there repeats O(messages)
    /// work on every layout pass, so keep it beside the timeline projection.
    private(set) var hasRunningTool = false

    private func refreshRunningToolFlag() {
        let next = messages.contains {
            ($0.tools ?? []).contains { $0.status == "running" && $0.kind != "question" }
        }
        if next != hasRunningTool {
            hasRunningTool = next
        }
    }
    private(set) var prompts: [SessionPrompt] = []
    private(set) var sessionModel: String?
    private(set) var sessionReasoningLevel: String?
    private(set) var modelCatalog: SessionModelsResponse?
    @ObservationIgnored private var modelCatalogTask: Task<Void, Never>?
    @ObservationIgnored private var pendingModelSwitchTask: Task<Void, Never>?
    @ObservationIgnored private let modelPreferences: ModelPreferenceStore = .shared
    private(set) var cachedSkills: [ComposerSkillItem] = []
    @ObservationIgnored private var skillsLoaded = false
    @ObservationIgnored private var skillsFetchTask: Task<Void, Never>?
    private(set) var questionSubmissionState: NativeQuestionSubmissionState?
    private(set) var questionFailureIsUncertain = false
    /// Host `session.prompts` answered once: its native request identity wins over the
    /// rough message-derived fallback, so incoming messages never reset question drafts.
    @ObservationIgnored private var hostPromptsLoaded = false
    @ObservationIgnored private var retiredQuestionRequestIDs = Set<String>()
    private(set) var isLive = false
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var isLoadingHistory = false
    private(set) var hasMoreHistory = false {
        didSet {
            if hasMoreHistory != oldValue { tailDirty = true }
        }
    }
    private(set) var oldestSequence = 0
    private(set) var newestSequence = 0
    private(set) var attention: AttentionKind = .none

    /// Set the instant the user submits text (or the host hints the turn started);
    /// shows Working before the agent's transcript confirms it.
    private(set) var provisionalWorkingSince: Date?
    @ObservationIgnored private var provisionalExpiryTask: Task<Void, Never>?
    /// Without confirmation the provisional cue disappears on its own.
    static let provisionalWorkingTimeout: Duration = .seconds(20)
    /// An idle signal this soon after submitting is the pre-send state still in flight.
    static let provisionalIdleGrace: TimeInterval = 2

    /// Attention to display: authoritative working/waiting, else a pending
    /// provisional Working, else the authoritative value.
    var displayAttention: AttentionKind {
        if attention == .working || attention == .waiting { return attention }
        return provisionalWorkingSince != nil ? .working : attention
    }

    /// Assistant is running (authoritative or provisional). The activity cue above
    /// the composer owns this, not the header or a conversation strip.
    var isAssistantWorking: Bool { displayAttention == .working }

    private(set) var sessionKey: String
    private let hostID: String
    @ObservationIgnored private weak var client: RemoteClient?
    /// The connection this store subscribes on (containers rebind on reconnect).
    var boundClient: RemoteClient? { client }
    /// Forwards host metadata (title) events into the shared session list store.
    @ObservationIgnored var onSessionMetadata: ((SessionSummary, UInt64?) -> Void)?
    /// Forwards locally staged/queued user prompts into the shared session list store
    /// so sidebar and list previews reflect newly sent turns immediately.
    @ObservationIgnored var onLocalPromptEnqueued: ((String, String, Double) -> Void)?

    /// Atomically promotes a provisional or corrected session key in place so
    /// an already-mounted pane keeps its timeline, draft, and native host while
    /// re-routing subscriptions, tail cache, and RPC calls to `newKey`.
    func promoteSessionKey(to newKey: String) {
        guard !newKey.isEmpty, newKey != sessionKey else { return }
        let oldKey = sessionKey
        sessionKey = newKey
        if !hostID.isEmpty {
            ConversationTailCache.migrateLocalPending(hostID: hostID, from: oldKey, to: newKey)
            persistTail()
        }
        guard !hasStopped, let client else { return }
        eventTask?.cancel()
        eventTask = nil
        eventDelivery = nil
        Task { [weak client] in
            _ = try? await client?.call(WireProtocol.mSessionUnwatch, params: ["key": oldKey])
        }
        ensureEventSubscription(client)
        requestCatchUp(fullSnapshot: false)
    }

    /// Connects this conversation store to the shared session list store for both
    /// host metadata updates and immediate offline-first local prompt projection.
    func bindMetadataStore(_ metadataStore: SessionListStore) {
        onSessionMetadata = { summary, revision in
            metadataStore.applySessionEvent(summary, revision: revision)
        }
        onSessionStateSync = { sessionKey, live, attention, marker in
            metadataStore.reconcileConversationState(
                for: sessionKey,
                live: live,
                attention: attention,
                marker: marker
            )
        }
        onLocalPromptEnqueued = { sessionKey, text, timestamp in
            metadataStore.recordLocalUserPrompt(for: sessionKey, text: text, timestamp: timestamp)
        }
    }
    @ObservationIgnored private var onSessionStateSync: ((String, Bool?, AttentionKind?, String?) -> Void)?
    /// 本地气泡从 -1 递减，永不使用 0（merge 会与缺 seq 的解码默认值撞车）。
    @ObservationIgnored private var nextLocalSeq = -1
    @ObservationIgnored private var attentionRevision = 0
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private weak var eventDelivery: RemoteEventDelivery?
    @ObservationIgnored private var receiptPollTask: Task<Void, Never>?
    @ObservationIgnored private var readyHandlerID: UUID?
    @ObservationIgnored private var catchUpTask: Task<Void, Never>?
    @ObservationIgnored private var catchUpRequested = false
    /// The next catch-up must not trust the local resume cursor (event gap).
    @ObservationIgnored private var catchUpFullSnapshot = false
    @ObservationIgnored private var snapshotRetryTask: Task<Void, Never>?
    @ObservationIgnored private var snapshotRetryAttempt = 0
    /// 将一批实时增量收敛为一次提示选项查询，避免每条消息都占用同一条远程连接。
    @ObservationIgnored private var promptRefreshTask: Task<Void, Never>?
    /// 上次成功应用到的历史代次；重连时带给开发机，对不上则改取尾部。
    @ObservationIgnored private var generation = 0 {
        didSet {
            if generation != oldValue { tailDirty = true }
        }
    }
    /// Set whenever persisted tail inputs change; avoids redundant disk writes
    /// when a warm pane suspends without receiving new messages.
    @ObservationIgnored private var tailDirty = false
    @ObservationIgnored private var appliedWarmedTail = false
    @ObservationIgnored private var lifecycleRevision = 0
    @ObservationIgnored private var historyLoadRevision = 0
    @ObservationIgnored private var historyLoadWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var deferredLoadEarlierOnStart = false
    @ObservationIgnored private var snapshotRevision = 0
    @ObservationIgnored private var pendingSnapshotRevision: Int?
    @ObservationIgnored private var supersededSnapshotNeedsCatchUp = false
    @ObservationIgnored private var snapshotWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var promptRequestRevision = 0
    @ObservationIgnored private var hasStopped = false
    /// Tail of this conversation's outgoing order (owner requirement 2026-10-11): the
    /// client queues sends, so the host never sees a second input while one is confirming.
    @ObservationIgnored private var outboundTail: Task<Void, Never>?
    /// Sends handed to the outgoing order that have not finished their request yet.
    private(set) var queuedOutboundCount = 0
    /// Bounds startup, reconnect and receipt settlement before a later send leaves.
    static let outboundSettleTimeout: Duration = .seconds(120)

#if DEBUG
    /// Tests suspend an actual detail request while events alter the retained window.
    var commandStatusRequestForTesting: ((String) async throws -> Any)?
    /// Tests observe the order in which outgoing text reaches the host.
    var inputRequestForTesting: (@MainActor ([String: Any]) async throws -> Any)?
    /// Suspend typed watch decoding before application to exercise live-event ordering.
    var beforeSnapshotApplyForTesting: (@MainActor () async -> Void)?
    /// Suspend a decoded live frame to exercise watch/event executor reentrancy.
    var beforeRawEventApplyForTesting: (@MainActor () async -> Void)?
    /// Tests move local bubbles back in time (e.g. restored from an old cache).
    func ageLocalMessagesForTesting(by seconds: Double) {
        for index in messages.indices where messages[index].isLocal {
            messages[index].timestamp = (messages[index].timestamp ?? 0) - seconds
        }
    }
    var toolDetailRequestForTesting: ((Int) async throws -> SessionToolDetailResponse)?
    /// Tests intercept `session.setModel` to verify offline queueing, busy deferral, and reconnect flush.
    var setModelRequestForTesting: (@MainActor ([String: Any]) async throws -> SessionSetModelResponse)?
#endif

    private(set) var timelineItems: [ConversationTimelineItem] = []

    /// Host list of every human prompt in the session (`session.userPrompts`).
    /// History is paged, but Your prompts covers the whole session.
    private var sessionPrompts: [RichMessage] = [] {
        didSet { userPromptsCacheSeqs = nil }
    }
    @ObservationIgnored private var sessionPromptsGeneration = 0
    @ObservationIgnored private var sessionPromptsTask: Task<Void, Never>?

    /// Your prompts, oldest first: the host's full list merged with loaded
    /// messages (loaded text wins); only the loaded part on hosts without the list.
    /// Bodies read this several times per layout pass; the string-heavy filter
    /// runs only when its inputs actually change (seq-keyed fast path first).
    @ObservationIgnored private var userPromptsCacheSeqs: (loaded: [Int], session: [Int], usable: Bool)?
    @ObservationIgnored private var userPromptsCacheValue: [RichMessage] = []
    var promptHistoryGeneration: Int { sessionPromptsGeneration > 0 ? sessionPromptsGeneration : generation }

    var userPrompts: [RichMessage] {
        let usable = forkMessages == nil
            && (sessionPromptsGeneration == 0 || generation == 0 || sessionPromptsGeneration == generation)
        let loaded = visibleMessages
        // Integer fast path: unchanged seqs reuse the filtered result without
        // re-trimming and re-scanning every message body.
        let loadedSeqs = loaded.map(\.seq)
        let sessionSeqs = usable ? sessionPrompts.map(\.seq) : []
        if let key = userPromptsCacheSeqs, key.loaded == loadedSeqs,
           key.session == sessionSeqs, key.usable == usable {
            #if DEBUG
            ConversationStore.promptsHits &+= 1
            #endif
            return userPromptsCacheValue
        }
        let value = ConversationMessagePolicy.userPrompts(
            loaded: loaded,
            session: usable ? sessionPrompts : []
        )
        userPromptsCacheSeqs = (loadedSeqs, sessionSeqs, usable)
        userPromptsCacheValue = value
        #if DEBUG
        ConversationStore.promptsRecomputes &+= 1
        #endif
        return value
    }

    #if DEBUG
    /// Warm-switch diagnostics: how often cached projections actually reuse
    /// their filtered results instead of re-scanning message bodies.
    static var timelineRebuilds = 0
    static var timelineSkips = 0
    static var promptsHits = 0
    static var promptsRecomputes = 0
    static func resetSwitchCounters() {
        timelineRebuilds = 0
        timelineSkips = 0
        promptsHits = 0
        promptsRecomputes = 0
    }
    #endif

    var supportsCommandReceipts: Bool {
        client?.supportsCommandReceipts == true
    }

    var supportsComposerCompletions: Bool {
        client?.supportsComposerCompletions == true
    }

    var supportsSessionModelSwitch: Bool {
        client?.supportsSessionModelSwitch == true
    }

    private var sessionRuntimeName: String? {
        guard let colon = sessionKey.firstIndex(of: ":") else { return nil }
        let rt = String(sessionKey[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rt.isEmpty ? nil : rt
    }

    private var activePendingModelSwitch: PendingModelSwitch? {
        modelPreferences.pendingSwitch(hostID: hostID, sessionKey: sessionKey)
    }

    private func cacheModelCatalogIfPopulated(_ catalog: SessionModelsResponse) {
        guard !catalog.models.isEmpty, let rt = sessionRuntimeName else { return }
        modelPreferences.saveCatalog(catalog, hostID: hostID, runtime: rt)
    }

    private func hydrateCachedModelCatalogIfNeeded() {
        if modelCatalog == nil, let rt = sessionRuntimeName,
           let cached = modelPreferences.loadCatalog(hostID: hostID, runtime: rt) {
            modelCatalog = cached
            if (sessionModel?.isEmpty ?? true), let m = cached.currentModel, !m.isEmpty {
                sessionModel = m
            }
            if (sessionReasoningLevel?.isEmpty ?? true), let e = cached.currentEffort, !e.isEmpty {
                sessionReasoningLevel = e
            }
        }
        if let pending = activePendingModelSwitch {
            if let m = pending.model, !m.isEmpty {
                sessionModel = m
            }
            if let e = pending.effort, !e.isEmpty {
                sessionReasoningLevel = e
            }
            if let catalog = modelCatalog {
                modelCatalog = catalog.withSelection(model: sessionModel, effort: sessionReasoningLevel)
            }
        }
    }

    func fetchModelCatalog() async -> SessionModelsResponse? {
        guard let client, supportsSessionModelSwitch else { return nil }
        do {
            let response = try await client.call(
                WireProtocol.mSessionModels,
                params: ["key": sessionKey],
                as: SessionModelsResponse.self
            )
            let pending = activePendingModelSwitch
            let effectiveCatalog = pending != nil
                ? response.withSelection(model: sessionModel, effort: sessionReasoningLevel)
                : response
            modelCatalog = effectiveCatalog
            cacheModelCatalogIfPopulated(effectiveCatalog)
            if pending == nil {
                if let m = response.currentModel, !m.isEmpty, m != sessionModel {
                    sessionModel = m
                }
                if let e = response.currentEffort, !e.isEmpty, e != sessionReasoningLevel {
                    sessionReasoningLevel = e
                }
            }
            return effectiveCatalog
        } catch {
            return nil
        }
    }

    private static func isPermanentModelSwitchRejection(_ error: Error) -> Bool {
        if let callError = error as? RemoteCallError {
            switch callError.code {
            case "usage_error", "unauthorized", "forbidden", "not_found":
                return true
            case "unavailable":
                return callError.message.localizedCaseInsensitiveContains("not supported")
            default:
                return false
            }
        }
        return false
    }

    func setSessionModel(model: String?, effort: String?) async throws {
        // Only reject immediately if we are actively connected to a host that
        // explicitly advertises no model-switching support.
        if let client, client.state == .ready, !supportsSessionModelSwitch {
            throw NSError(
                domain: "Corral",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Host does not support model switching."]
            )
        }
        let previousModel = sessionModel
        let previousEffort = sessionReasoningLevel
        let previousCatalog = modelCatalog

        // Offline-first local commit: reflect the user's desired model/effort on
        // frame 0 and persist it locally before any network round-trip.
        if let model, !model.isEmpty {
            sessionModel = model
        }
        if let effort, !effort.isEmpty {
            sessionReasoningLevel = effort
        }
        if let catalog = modelCatalog {
            let updatedCatalog = catalog.withSelection(model: sessionModel, effort: sessionReasoningLevel)
            modelCatalog = updatedCatalog
            cacheModelCatalogIfPopulated(updatedCatalog)
        }
        let pending = modelPreferences.setPendingSwitch(
            hostID: hostID,
            sessionKey: sessionKey,
            model: sessionModel,
            effort: sessionReasoningLevel
        )

        try await syncPendingModelSwitch(
            pending: pending,
            rollbackTo: (previousModel, previousEffort, previousCatalog),
            surfacePermanentErrors: true
        )
    }

    /// Silently converges any locally staged model/effort switch once the host
    /// connection is ready or the session transitions out of `working`.
    func flushPendingModelSwitchIfNeeded() async {
        guard let pending = activePendingModelSwitch else { return }
        _ = try? await syncPendingModelSwitch(
            pending: pending,
            rollbackTo: nil,
            surfacePermanentErrors: false
        )
    }

    private func syncPendingModelSwitch(
        pending: PendingModelSwitch?,
        rollbackTo: (model: String?, effort: String?, catalog: SessionModelsResponse?)?,
        surfacePermanentErrors: Bool
    ) async throws {
        let targetModel = pending?.model ?? sessionModel
        let targetEffort = pending?.effort ?? sessionReasoningLevel
        let targetRevision = pending?.revision

        #if DEBUG
        let hasTestHook = setModelRequestForTesting != nil
        #else
        let hasTestHook = false
        #endif

        if !hasTestHook {
            guard let client, client.state == .ready, supportsSessionModelSwitch else {
                // Offline or reconnecting: keep local desired state persisted and
                // converge automatically on reconnect or before the next send.
                return
            }
        }

        var params: [String: Any] = ["key": sessionKey]
        if let targetModel, !targetModel.isEmpty { params["model"] = targetModel }
        if let targetEffort, !targetEffort.isEmpty { params["effort"] = targetEffort }

        let priorTask = pendingModelSwitchTask
        let switchResultTask = Task<SessionSetModelResponse, Error> { @MainActor [weak self] in
            if let priorTask { await priorTask.value }
            guard let self else { throw CancellationError() }
            if let targetRevision, self.activePendingModelSwitch?.revision != targetRevision {
                throw CancellationError()
            }
            #if DEBUG
            if let hook = self.setModelRequestForTesting {
                return try await hook(params)
            }
            #endif
            guard let client = self.client, client.state == .ready else {
                throw RemoteClient.ConnectionError.notConnected
            }
            return try await client.call(
                WireProtocol.mSessionSetModel,
                params: params,
                as: SessionSetModelResponse.self
            )
        }
        pendingModelSwitchTask = Task<Void, Never> {
            _ = try? await switchResultTask.value
        }

        do {
            let response = try await switchResultTask.value
            guard response.ok else { throw RemoteClient.ConnectionError.invalidResponse }
            let isLatest = targetRevision == nil || activePendingModelSwitch?.revision == targetRevision
            modelPreferences.clearPendingSwitch(
                hostID: hostID,
                sessionKey: sessionKey,
                ifRevision: targetRevision
            )
            if isLatest {
                if let updatedModel = response.model, !updatedModel.isEmpty {
                    sessionModel = updatedModel
                }
                if let updatedEffort = response.reasoningLevel, !updatedEffort.isEmpty {
                    sessionReasoningLevel = updatedEffort
                }
                if let catalog = modelCatalog {
                    let updatedCatalog = catalog.withSelection(model: sessionModel, effort: sessionReasoningLevel)
                    modelCatalog = updatedCatalog
                    cacheModelCatalogIfPopulated(updatedCatalog)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if Self.isPermanentModelSwitchRejection(error) {
                let isLatest = targetRevision == nil || activePendingModelSwitch?.revision == targetRevision
                modelPreferences.clearPendingSwitch(
                    hostID: hostID,
                    sessionKey: sessionKey,
                    ifRevision: targetRevision
                )
                if isLatest, let rollbackTo {
                    sessionModel = rollbackTo.model
                    sessionReasoningLevel = rollbackTo.effort
                    modelCatalog = rollbackTo.catalog
                }
                if surfacePermanentErrors {
                    throw error
                }
            }
            // Transient transport errors or legacy `busy` responses stay staged locally
            // and converge automatically on reconnect / idle without surfacing a banner.
        }
    }

    func fetchSkills(query: String = "", limit: Int = 50) async -> [ComposerSkillItem] {
        guard let client, supportsComposerCompletions else { return [] }
        do {
            let response = try await client.call(
                WireProtocol.mSessionSkills,
                params: ["key": sessionKey, "q": query, "limit": limit],
                as: SessionSkillsResponse.self
            )
            return response.skills
        } catch {
            return []
        }
    }

    /// Prefetches the session's skill list once so `/` completions open with zero RPC wait.
    /// Safe to call repeatedly; deduplicates in-flight requests and never cancels on keystrokes.
    func prefetchSkillsIfNeeded() {
        guard !skillsLoaded, skillsFetchTask == nil, supportsComposerCompletions else { return }
        skillsFetchTask = Task { @MainActor [weak self] in
            defer { self?.skillsFetchTask = nil }
            guard let self else { return }
            let loaded = await self.fetchSkills(query: "", limit: 100)
            guard !Task.isCancelled else { return }
            if !loaded.isEmpty || self.client?.state == .ready {
                self.cachedSkills = loaded
                self.skillsLoaded = true
            }
        }
    }

    func fetchFiles(query: String = "", limit: Int = 20) async -> [ComposerFileItem] {
        guard let client, supportsComposerCompletions else { return [] }
        do {
            let response = try await client.call(
                WireProtocol.mSessionFiles,
                params: ["key": sessionKey, "q": query, "limit": limit],
                as: SessionFilesResponse.self
            )
            return response.files
        } catch {
            return []
        }
    }

    var supportsInputFile: Bool {
        client?.supportsInputFile == true
    }

    var supportsToolDetail: Bool {
        client?.supportsToolDetail == true
    }

    init(
        sessionKey: String,
        client: RemoteClient?,
        live: Bool,
        attention: AttentionKind = .none,
        hostID: String = ""
    ) {
        self.sessionKey = sessionKey
        self.client = client
        self.isLive = live
        self.attention = attention
        self.hostID = hostID
        loadPersistedTail()
        applyWarmedTailIfAvailable()
        hydrateCachedModelCatalogIfNeeded()
    }

    /// Adopt a real host page before rendering a cold or retained pane. A
    /// speculative result may advance a known generation, never replace it.
    func applyWarmedTailIfAvailable() {
        guard eventTask == nil, forkMessages == nil,
              let page = client?.conversationTailWarmup.page(for: sessionKey),
              page.newestSeq > newestSequence,
              newestSequence == 0 || generation == page.generation else { return }
        applySnapshot(page)
        applyAuthoritativeHostState(live: page.live, attention: page.attention, marker: page.marker)
        extractOptionsFromMessages()
        appliedWarmedTail = true
    }

    /// Paint cached tail immediately so reopen never flash-empty.
    func loadPersistedTail() {
        guard !hostID.isEmpty else { return }
        guard let snapshot = ConversationTailCache.load(hostID: hostID, sessionKey: sessionKey) else {
            return
        }
        var restored = snapshot.messages
        // Older clients recreated a consumed echo if the broadcast arrived
        // after the transcript. Only repair its narrow, already-sent signature.
        let anchors = Set(restored.compactMap { $0.isLocal && $0.delivery == .sent ? $0.localAfterSeq : nil })
        let uploads = Dictionary(restored.compactMap { message -> (Int, RichMessage)? in
            guard anchors.contains(message.seq), message.seq > 0, message.role.lowercased() == "user",
                  HostPasteAttachment.hasAttachments(in: message.text) else { return nil }
            return (message.seq, message)
        }, uniquingKeysWith: { _, last in last })
        restored.removeAll { echo in
            guard echo.isLocal, echo.role.lowercased() == "user", echo.delivery == .sent,
                  !echo.hasLocalAttachments, echo.commandID?.isEmpty == false,
                  let anchor = echo.localAfterSeq, let official = uploads[anchor],
                  let sent = official.timestamp, let received = echo.timestamp,
                  (0...2).contains(received - sent), let body = echo.text, !body.isEmpty else { return false }
            return ConversationMessageMerge.displayBody(official) == body
        }
        // Caches written before one-send/one-bubble staged a separate
        // `[image]` echo per uploaded image. Those bubbles can never pair with
        // the host's path-carrying user turn, so they would stay forever;
        // unresolved commands still surface through the error banner.
        restored.removeAll { message in
            message.isLocal
                && ConversationMessageMerge.normalizedRole(message.role) == "user"
                && !message.hasLocalAttachments
                && ConversationMessageMerge.normalizedText(message.text) == "[image]"
        }
        // Re-apply the echo invariant the snapshot was written under: a
        // confirmed turn always wins over the local bubble of the same send.
        messages = ConversationMessageMerge.consumingLocalEchoes(restored)
        forkMessages = snapshot.forkMessages
        oldestSequence = snapshot.oldestSequence
        newestSequence = snapshot.newestSequence
        hasMoreHistory = snapshot.hasMoreHistory
        generation = snapshot.generation
        restoreLocalSeqCursor()
        extractOptionsFromMessages()
        tailDirty = false
    }

    /// Called after session.copy succeeds and before navigation opens the new detail.
    /// The source remains untouched and the destination starts with independent cursors.
    func seedFork(sessionKey destinationKey: String) {
        guard !hostID.isEmpty, !destinationKey.isEmpty, destinationKey != sessionKey else { return }
        let inherited = visibleMessages.filter { $0.seq > 0 }.suffix(
            ConversationHistoryBudget.maxOfficialMessagesPerSession
        ).map { message in
            var copy = message
            copy.commandID = nil
            copy.localAfterSeq = nil
            copy.failureDetail = nil
            copy.delivery = .sent
            copy.tools = copy.tools?.map { $0.strippingBodies() }
            return copy
        }
        guard !inherited.isEmpty else { return }
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: hostID, sessionKey: destinationKey, messages: [],
            oldestSequence: 0, newestSequence: 0, hasMoreHistory: false,
            generation: 0, savedAt: Date(), forkMessages: inherited
        ))
    }

    /// 立刻画出自己的气泡。相同正文的失败/发送中气泡复用原序号，避免两条一样的。
    ///
    /// One send stages exactly one bubble: its typed text plus the images it
    /// carries (`images`). Image-only sends have an empty text and are kept as
    /// bubbles by the timeline through `localImageData`.
    @discardableResult
    func enqueueLocalUser(
        _ text: String,
        commandID: String? = nil,
        reusingSeq: Int? = nil,
        images: [Data] = [],
        files: [LocalFileAttachment] = []
    ) -> Int {
        if let reusingSeq, let index = messages.firstIndex(where: {
            $0.seq == reusingSeq && $0.isLocal && $0.delivery == .failed
        }) {
            if let previousID = messages[index].commandID, !hostID.isEmpty {
                PendingCommandStore.remove(hostID: hostID, commandID: previousID)
            }
            messages[index].commandID = commandID
            messages[index].delivery = .pending
            messages[index].failureDetail = nil
            if !images.isEmpty {
                messages[index].localImageData = images
            }
            if !files.isEmpty {
                messages[index].localFiles = files
            }
            persistTail()
            let now = messages[index].timestamp ?? Date().timeIntervalSince1970
            let body = ConversationMessageMerge.normalizedText(messages[index].text)
            if !body.isEmpty {
                onLocalPromptEnqueued?(sessionKey, body, now)
            }
            return messages[index].seq
        }
        let trimmed = ConversationMessageMerge.normalizedText(text)
        if let index = messages.lastIndex(where: { message in
            guard message.isLocal, message.role.lowercased() == "user" else { return false }
            guard message.localImageData.count == images.count else { return false }
            guard message.localFiles == files else { return false }
            if let commandID, !commandID.isEmpty {
                return message.commandID == commandID
                    || (message.delivery == .failed
                        && ConversationMessageMerge.normalizedText(message.text) == trimmed)
            }
            return message.commandID == nil
                && (message.delivery == .pending || message.delivery == .failed)
                && ConversationMessageMerge.normalizedText(message.text) == trimmed
        }) {
            if let previousID = messages[index].commandID, previousID != commandID, !hostID.isEmpty {
                PendingCommandStore.remove(hostID: hostID, commandID: previousID)
            }
            messages[index].delivery = .pending
            messages[index].failureDetail = nil
            if let commandID {
                messages[index].commandID = commandID
            }
            persistTail()
            if !trimmed.isEmpty {
                onLocalPromptEnqueued?(sessionKey, trimmed, messages[index].timestamp ?? Date().timeIntervalSince1970)
            }
            return messages[index].seq
        }
        let seq = allocateLocalSeq()
        let now = Date().timeIntervalSince1970
        messages.append(
            RichMessage(
                seq: seq,
                role: "user",
                text: trimmed,
                delivery: .pending,
                timestamp: now,
                commandID: commandID,
                localAfterSeq: newestOfficialSeq,
                localImageData: images,
                localFiles: files
            )
        )
        persistTail()
        if !trimmed.isEmpty {
            onLocalPromptEnqueued?(sessionKey, trimmed, now)
        }
        return seq
    }

    func markLocalSent(text: String? = nil, seq: Int? = nil) {
        updateLocalDelivery(.sent, text: text, seq: seq)
    }

    func markLocalAccepted(text: String? = nil, seq: Int? = nil) {
        updateLocalDelivery(.accepted, text: text, seq: seq)
    }

    func markLocalFailed(text: String? = nil, seq: Int? = nil, failureDetail: String? = nil) {
        updateLocalDelivery(.failed, text: text, seq: seq, failureDetail: failureDetail)
    }

    func markLocalNeedsReview(text: String? = nil, seq: Int? = nil, failureDetail: String? = nil) {
        updateLocalDelivery(.needsReview, text: text, seq: seq, failureDetail: failureDetail)
    }

    func start() async {
        catchUpTask?.cancel()
        catchUpTask = nil
        catchUpRequested = false
        snapshotRetryTask?.cancel()
        snapshotRetryTask = nil
        snapshotRetryAttempt = 0
        lifecycleRevision &+= 1
        let revision = lifecycleRevision
        hasStopped = false
#if DEBUG
        // Same-app physical acceptance: keep the real fork's first frame visible
        // without letting a fast host snapshot hide the pending-sync interval.
        if forkMessages != nil,
           ProcessInfo.processInfo.arguments.contains("-CorralInspectForkPending") {
            return
        }
#endif
        guard let client else {
            // Offline / no client: keep cached tail visible; surface a soft error only if empty.
            if visibleMessages.isEmpty {
                let message = String(localized: String.LocalizationValue("error.not_connected"))
                if loadError != message {
                    loadError = message
                }
            }
            return
        }
        let needsLoading = visibleMessages.isEmpty
        if isLoading != needsLoading {
            isLoading = needsLoading
        }
        if loadError != nil {
            loadError = nil
        }

        applyWarmedTailIfAvailable()
        let shouldResumeWarmTail = appliedWarmedTail
        appliedWarmedTail = false
        // Install the local subscriber synchronously before sending the watch.
        ensureEventSubscription(client)
        registerReadyHandler(client)
        await pullSnapshot(client, resumeCursor: shouldResumeWarmTail)
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await flushPendingModelSwitchIfNeeded()
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await reconcilePendingCommands(client)
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        if isLoading && snapshotRetryTask == nil {
            isLoading = false
        }
        persistTail()
        if deferredLoadEarlierOnStart {
            deferredLoadEarlierOnStart = false
            if hasMoreHistory && !isLoadingHistory && oldestSequence > 0 {
                await loadEarlier()
            }
        }
    }

#if DEBUG
    /// Layout tests paint the empty-loading pane without a live client.
    func setLoadingForLayoutTest(_ loading: Bool) {
        isLoading = loading
        if loading {
            loadError = nil
        }
    }
#endif

    func stop() async {
        hasStopped = true
        lifecycleRevision &+= 1
        historyLoadRevision &+= 1
        deferredLoadEarlierOnStart = false
        if isLoading { isLoading = false }
        if isLoadingHistory { isLoadingHistory = false }
        releaseHistoryLoadWaiters()
        persistTail()
        if let readyHandlerID {
            client?.removeReadyHandler(readyHandlerID)
            self.readyHandlerID = nil
        }
        receiptPollTask?.cancel()
        receiptPollTask = nil
        catchUpTask?.cancel()
        catchUpTask = nil
        catchUpRequested = false
        snapshotRetryTask?.cancel()
        snapshotRetryTask = nil
        snapshotRetryAttempt = 0
        eventTask?.cancel()
        eventTask = nil
        eventDelivery = nil
        releaseSnapshotWaiters()
        clearStreamingDrafts()
        promptRefreshTask?.cancel()
        promptRefreshTask = nil
        modelCatalogTask?.cancel()
        modelCatalogTask = nil
        skillsFetchTask?.cancel()
        skillsFetchTask = nil
        sessionPromptsTask?.cancel()
        sessionPromptsTask = nil
        provisionalExpiryTask?.cancel()
        provisionalExpiryTask = nil
        _ = try? await client?.call(WireProtocol.mSessionUnwatch, params: ["key": sessionKey])
    }

    /// Show Working now; the host's authoritative attention takes over when it arrives.
    func beginProvisionalWorking(now: Date = Date()) {
        provisionalWorkingSince = now
        provisionalExpiryTask?.cancel()
        provisionalExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: Self.provisionalWorkingTimeout)
            guard !Task.isCancelled, let self, self.provisionalWorkingSince == now else { return }
            self.provisionalWorkingSince = nil
            self.provisionalExpiryTask = nil
        }
    }

    func cancelProvisionalWorking() {
        provisionalWorkingSince = nil
        provisionalExpiryTask?.cancel()
        provisionalExpiryTask = nil
    }

    /// Host-confirmed attention. Working/waiting take over from the provisional cue;
    /// an idle signal clears it only after the grace window (an earlier one predates the send).
    private func applyAuthoritativeAttention(_ value: AttentionKind, now: Date = Date()) {
        if value != attention {
            attention = value
        }
        guard let since = provisionalWorkingSince else { return }
        switch value {
        case .working, .waiting:
            cancelProvisionalWorking()
        case .none, .unread:
            if now.timeIntervalSince(since) >= Self.provisionalIdleGrace {
                cancelProvisionalWorking()
            }
        }
    }

    private func applyAuthoritativeHostState(
        live: Bool?,
        attention nextAttention: AttentionKind?,
        marker: String?
    ) {
        if let live, live != isLive {
            isLive = live
        }
        if let nextAttention {
            applyAuthoritativeAttention(nextAttention)
        }
        if live != nil || nextAttention != nil || marker != nil {
            onSessionStateSync?(sessionKey, live, nextAttention, marker)
        }
    }

    /// Runs `operation` after every earlier send in this conversation has left and its
    /// host outcome has settled, so input reaches the assistant in tap order.
    ///
    /// `ownCommandIDs` are the identities of the send being delivered right now.
    /// One send may carry several images plus its text, all sharing a single
    /// optimistic bubble; that bubble's identity is not an *earlier* send and
    /// must never delay the rest of its own batch (`won't finish for 120 s`).
    private func inOutboundOrder(
        ownCommandIDs: [String] = [],
        _ operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        let previous = outboundTail
        queuedOutboundCount += 1
        defer { queuedOutboundCount -= 1 }
        let turn = Task { @MainActor [weak self] in
            await previous?.value
            await self?.waitForEarlierDeliveries(ownCommandIDs: ownCommandIDs)
            try await operation()
        }
        outboundTail = Task { _ = try? await turn.value }
        try await turn.value
    }

    /// An earlier message is still being confirmed while it is `accepted` with a
    /// command identity inside the settle window. Identity-less echoes and stale
    /// bubbles (e.g. restored from the reopen cache) are never confirmed by
    /// receipt polling, so they must not hold back new sends.
    private func waitForEarlierDeliveries(ownCommandIDs: [String]) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.outboundSettleTimeout)
        while !hasStopped, clock.now < deadline,
              hasConfirmingSend(now: Date(), ownCommandIDs: ownCommandIDs) {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func hasConfirmingSend(now: Date, ownCommandIDs: [String]) -> Bool {
        let window = Double(Self.outboundSettleTimeout.components.seconds)
        let own = Set(ownCommandIDs.filter { !$0.isEmpty })
        return messages.contains { message in
            guard message.isLocal, message.delivery == .accepted, let commandID = message.commandID,
                  !own.contains(commandID),
                  let sentAt = message.timestamp else { return false }
            return now.timeIntervalSince1970 - sentAt < window
        }
    }

    /// Send text once, after earlier sends in this conversation. When receipts are
    /// available, callers must already have persisted a pending bubble + `command_id`
    /// and cleared the composer.
    func sendText(
        _ text: String,
        submit: Bool = true,
        commandID: String? = nil,
        ownCommandIDs: [String] = []
    ) async throws {
        var own = ownCommandIDs
        if let commandID { own.append(commandID) }
        try await inOutboundOrder(ownCommandIDs: own) { [weak self] in
            try await self?.deliverText(text, submit: submit, commandID: commandID)
        }
    }

    private func deliverText(_ text: String, submit: Bool, commandID: String?) async throws {
        await flushPendingModelSwitchIfNeeded()
        if let switchTask = pendingModelSwitchTask {
            await switchTask.value
        }
        guard let client else {
            throw RemoteClient.ConnectionError.notConnected
        }
#if DEBUG && os(iOS) && !SWIFT_PACKAGE
        let targetKey = InspectionLaunchOptions.claimRejectedSend(sessionKey: sessionKey, text: text)
            ? "codex:corral-phone-acceptance-missing-target" : sessionKey
#else
        let targetKey = sessionKey
#endif
        let params: [String: Any] = [
            "key": targetKey,
            "text": text,
            "submit": submit,
            "command_id": commandID.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString,
            "lease_sec": 90,
        ]
        let startsTurn = submit && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if startsTurn {
            beginProvisionalWorking()
        }
        let payload: Any
        do {
            payload = try await requestInputText(params, client: client)
        } catch {
            if startsTurn { cancelProvisionalWorking() }
            throw error
        }
        if let commandID = params["command_id"] as? String,
           let receipt = CommandStatusResponse.receipt(from: payload),
           let status = receipt.status {
            applyCommandStatus(commandID: commandID, status: status, failureDetail: receipt.detail)
            switch PendingCommandStore.delivery(fromHostStatus: status) {
            case .failed:
                throw CommandDeliveryError.rejected(receipt.detail ?? String(localized: "chat.delivery.no_reason"))
            case .needsReview:
                throw CommandDeliveryError.unconfirmed(receipt.detail ?? String(localized: "chat.delivery.unknown"))
            default: break
            }
        }
    }

    private func requestInputText(_ params: [String: Any], client: RemoteClient) async throws -> Any {
        let hostID = client.reconnectHost?.hostID
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        var receiptCapable = client.supportsCommandReceipts
        for attempt in 0..<3 {
            do {
#if DEBUG
                if let hook = inputRequestForTesting { return try await hook(params) }
#endif
                guard ContinuousClock.now < deadline else { throw RemoteClient.ConnectionError.notConnected }
                try await client.waitForInputReadiness(timeout: ContinuousClock.now.duration(to: deadline))
                guard client.reconnectHost?.hostID == hostID else { throw CancellationError() }
                receiptCapable = receiptCapable || client.supportsCommandReceipts
                return try await client.call(WireProtocol.mInputText, params: params)
            } catch {
                // Only a durable receipt permits retry after a potentially sent
                // frame. Reuse the same command identity; never retry a rejection.
                guard receiptCapable, attempt < 2, client.allowReconnect,
                      client.reconnectHost?.hostID == hostID,
                      Self.isInputTransportFailure(error) else { throw error }
                try await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
            }
        }
        throw RemoteClient.ConnectionError.notConnected
    }

    private static func isInputTransportFailure(_ error: Error) -> Bool {
        if error is URLError { return true }
        guard let error = error as? RemoteClient.ConnectionError else { return false }
        switch error {
        case .notConnected, .timeout, .sendFailed: return true
        default: return false
        }
    }

    func sendKeys(_ keys: [String], commandID: String? = nil) async throws {
        guard let client else {
            throw RemoteClient.ConnectionError.notConnected
        }
        let params: [String: Any] = [
            "key": sessionKey,
            "keys": keys,
            "command_id": commandID.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString,
        ]
        _ = try await client.call(WireProtocol.mInputKeys, params: params)
    }

    /// Stops the running turn. Not queued behind sends, never retried: a second
    /// interrupt key on an idle assistant opens its history navigation.
    func interrupt() async throws {
        guard let client else {
            throw RemoteClient.ConnectionError.notConnected
        }
        _ = try await client.call(WireProtocol.mSessionInterrupt, params: ["key": sessionKey])
    }

    func sendImage(base64: String, commandID: String? = nil, ownCommandIDs: [String] = []) async throws {
        var own = ownCommandIDs
        if let commandID { own.append(commandID) }
        try await inOutboundOrder(ownCommandIDs: own) { [weak self] in
            try await self?.deliverImage(base64: base64, commandID: commandID)
        }
    }

    private func deliverImage(base64: String, commandID: String?) async throws {
        guard let client else {
            throw RemoteClient.ConnectionError.notConnected
        }
        let effectiveCommandID = commandID.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let params: [String: Any] = [
            "key": sessionKey,
            "data": base64,
            "command_id": effectiveCommandID,
        ]
        let payload = try await client.call(WireProtocol.mInputImage, params: params)
        try settleInputReceipt(payload: payload, commandID: effectiveCommandID)
    }

    func sendFile(
        filename: String,
        data: Data,
        commandID: String? = nil,
        ownCommandIDs: [String] = []
    ) async throws {
        var own = ownCommandIDs
        if let commandID { own.append(commandID) }
        try await inOutboundOrder(ownCommandIDs: own) { [weak self] in
            try await self?.deliverFile(filename: filename, data: data, commandID: commandID)
        }
    }

    private func deliverFile(filename: String, data: Data, commandID: String?) async throws {
        guard let client else {
            throw RemoteClient.ConnectionError.notConnected
        }
        guard client.supportsInputFile else {
            throw CommandDeliveryError.rejected(String(localized: "composer.file_host_unsupported"))
        }
        guard !data.isEmpty, data.count <= ComposerSendPolicy.maxFileAttachmentBytes else {
            throw CommandDeliveryError.rejected(String(localized: "composer.file_too_large"))
        }
        let effectiveCommandID = commandID.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let chunkSize = ComposerSendPolicy.fileChunkRawBytes
        let chunkCount = max(1, (data.count + chunkSize - 1) / chunkSize)
        if chunkCount == 1 {
            let params: [String: Any] = [
                "key": sessionKey,
                "filename": filename,
                "data": data.base64EncodedString(),
                "command_id": effectiveCommandID,
            ]
            let payload = try await client.call(WireProtocol.mInputFile, params: params)
            try settleInputReceipt(payload: payload, commandID: effectiveCommandID)
            return
        }

        let uploadID = UUID().uuidString
        var lastPayload: Any = [:]
        for index in 0..<chunkCount {
            let start = index * chunkSize
            let end = min(data.count, start + chunkSize)
            let chunk = data[start..<end]
            var params: [String: Any] = [
                "key": sessionKey,
                "filename": filename,
                "data": chunk.base64EncodedString(),
                "upload_id": uploadID,
                "chunk_index": index,
                "chunk_count": chunkCount,
            ]
            if index == chunkCount - 1 {
                params["command_id"] = effectiveCommandID
            }
            lastPayload = try await client.call(WireProtocol.mInputFile, params: params)
        }
        try settleInputReceipt(payload: lastPayload, commandID: effectiveCommandID)
    }

    private func settleInputReceipt(payload: Any, commandID: String) throws {
        if let receipt = CommandStatusResponse.receipt(from: payload),
           let status = receipt.status {
            applyCommandStatus(commandID: commandID, status: status, failureDetail: receipt.detail)
            switch PendingCommandStore.delivery(fromHostStatus: status) {
            case .failed:
                throw CommandDeliveryError.rejected(receipt.detail ?? String(localized: "chat.delivery.no_reason"))
            case .needsReview:
                throw CommandDeliveryError.unconfirmed(receipt.detail ?? String(localized: "chat.delivery.unknown"))
            default: break
            }
        } else if !supportsCommandReceipts {
            // Legacy hosts never return a receipt: a successful RPC is delivery.
            // Settle here so the bubble does not stay pending forever.
            applyCommandStatus(commandID: commandID, status: "delivered", failureDetail: nil)
        }
    }

    func markRead() async {
        _ = try? await client?.call(WireProtocol.mSessionMarkRead, params: ["key": sessionKey])
    }

    func retry() async {
        await start()
    }

    /// Persist a pending outgoing command before the network call (receipts path).
    func recordPendingCommand(commandID: String, text: String, localSeq: Int) {
        guard !hostID.isEmpty, !commandID.isEmpty else { return }
        PendingCommandStore.upsert(
            PendingCommandRecord(
                commandID: commandID,
                hostID: hostID,
                sessionKey: sessionKey,
                text: text,
                localSeq: localSeq,
                delivery: .pending,
                createdAt: Date()
            )
        )
    }

    func applyCommandStatus(commandID: String, status: String, failureDetail: String? = nil) {
        let delivery = PendingCommandStore.delivery(fromHostStatus: status)
        let matched = updateLocalDelivery(
            delivery, commandID: commandID, failureDetail: failureDetail
        )
        // One send stages one bubble carrying several receipt identities (the
        // images plus the text). An image status resolves through its pending
        // record to that bubble instead of silently finding nothing.
        if !matched, !hostID.isEmpty,
           let record = PendingCommandStore.load(hostID: hostID, sessionKey: sessionKey)
               .first(where: { $0.commandID == commandID }) {
            updateLocalDelivery(delivery, seq: record.localSeq, failureDetail: failureDetail)
        }
        if delivery == .failed || delivery == .needsReview {
            cancelProvisionalWorking()
        }
        if !hostID.isEmpty {
            PendingCommandStore.updateDelivery(
                hostID: hostID, commandID: commandID, delivery: delivery,
                failureDetail: failureDetail
            )
        }
        persistTail()
        if delivery == .accepted || delivery == .pending || delivery == .needsReview { ensureReceiptPolling() }
    }

    private func ensureReceiptPolling() {
        guard receiptPollTask == nil, !hasStopped, let client else { return }
        receiptPollTask = Task { [weak self] in
            defer { self?.receiptPollTask = nil }
            let deadline = Date().addingTimeInterval(95)
            while !Task.isCancelled, Date() < deadline {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.hasStopped, !Task.isCancelled else { return }
                await self.reconcilePendingCommands(client)
                let pending = PendingCommandStore.unresolved(hostID: self.hostID, sessionKey: self.sessionKey)
                guard pending.contains(where: { $0.delivery == .accepted || $0.delivery == .pending }) else { return }
            }
            guard let self, !self.hasStopped, !Task.isCancelled else { return }
            for record in PendingCommandStore.unresolved(hostID: self.hostID, sessionKey: self.sessionKey)
            where record.delivery == .accepted || record.delivery == .pending {
                self.applyCommandStatus(
                    commandID: record.commandID, status: "unknown",
                    failureDetail: String(localized: "chat.delivery.unknown")
                )
            }
        }
    }

    private func ensureEventSubscription(_ client: RemoteClient) {
        guard eventTask == nil else { return }
        let events = client.subscribe(channel: WireProtocol.sessionChannel(sessionKey: sessionKey)) { [weak self] delivery in
            self?.eventDelivery = delivery
        }
        eventTask = Task { [weak self] in
            guard let self else { return }
            for await event in events {
                await self.waitForSnapshotApplication()
                if Task.isCancelled || self.hasStopped { break }
                if self.discardedBySnapshotBoundary(event) { continue }
                await self.handle(event)
            }
        }
    }

    private func discardedBySnapshotBoundary(_ event: RemoteEvent) -> Bool {
        guard let sequence = event.deliverySequence, let delivery = eventDelivery,
              sequence <= delivery.snapshotBoundarySequence,
              (event.data["kind"] as? String)?.lowercased() == "stream" else { return false }
        // The frame may predate capture, follow capture on an older host, or
        // belong to another incarnation of the same stream ID. Re-fetch.
        if snapshotRetryTask == nil { requestCatchUp(fullSnapshot: true) }
        return true
    }

    private func waitForSnapshotApplication() async {
        while pendingSnapshotRevision != nil, !hasStopped, !Task.isCancelled {
            await withCheckedContinuation { continuation in
                if pendingSnapshotRevision == nil || hasStopped {
                    continuation.resume()
                } else {
                    snapshotWaiters.append(continuation)
                }
            }
        }
    }

    private func releaseSnapshotWaiters(for revision: Int? = nil) {
        if let revision, pendingSnapshotRevision != revision { return }
        pendingSnapshotRevision = nil
        let waiters = snapshotWaiters
        snapshotWaiters.removeAll(keepingCapacity: true)
        for waiter in waiters { waiter.resume() }
        if supersededSnapshotNeedsCatchUp {
            supersededSnapshotNeedsCatchUp = false
            if !hasStopped { requestCatchUp(fullSnapshot: true) }
        }
    }

    private func registerReadyHandler(_ client: RemoteClient) {
        guard readyHandlerID == nil else { return }
        readyHandlerID = client.addReadyHandler { [weak self] in
            self?.requestCatchUp()
        }
    }

    /// A gap lost events: the local resume cursor cannot be trusted, so the
    /// catch-up asks for the authoritative tail instead of "after newest".
    private func requestCatchUp(fullSnapshot: Bool = false) {
        guard !hasStopped, client != nil else { return }
        catchUpRequested = true
        if fullSnapshot { catchUpFullSnapshot = true }
        guard catchUpTask == nil else { return }
        let revision = lifecycleRevision
        catchUpTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.lifecycleRevision == revision { self.catchUpTask = nil }
            }
            while self.catchUpRequested, !self.hasStopped,
                  self.lifecycleRevision == revision, !Task.isCancelled {
                self.catchUpRequested = false
                let full = self.catchUpFullSnapshot
                self.catchUpFullSnapshot = false
                await self.repullAfterReconnect(fullSnapshot: full)
            }
        }
    }

    private func repullAfterReconnect(fullSnapshot: Bool = false) async {
        guard let client, !hasStopped else { return }
        let revision = lifecycleRevision
        // 本地 AsyncStream 订阅在重连时保留；只需重新向服务端登记 watch。
        await pullSnapshot(client, resumeCursor: !fullSnapshot)
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await flushPendingModelSwitchIfNeeded()
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await reconcilePendingCommands(client)
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        persistTail()
    }

    private func reconcilePendingCommands(_ client: RemoteClient) async {
        guard client.supportsCommandReceipts, !hostID.isEmpty, !hasStopped else { return }
        let lifecycle = lifecycleRevision
        let pending = PendingCommandStore.unresolved(hostID: hostID, sessionKey: sessionKey)
        for record in pending {
            guard !hasStopped, lifecycle == lifecycleRevision, !Task.isCancelled else { return }
            do {
                let payload: Any
#if DEBUG
                if let commandStatusRequestForTesting {
                    payload = try await commandStatusRequestForTesting(record.commandID)
                } else {
                    payload = try await client.call(WireProtocol.mCommandStatus, params: ["command_id": record.commandID, "key": sessionKey])
                }
#else
                payload = try await client.call(WireProtocol.mCommandStatus, params: ["command_id": record.commandID, "key": sessionKey])
#endif
                guard !hasStopped, lifecycle == lifecycleRevision, !Task.isCancelled else { return }
                if let receipt = CommandStatusResponse.receipt(from: payload),
                   let status = receipt.status {
                    applyCommandStatus(
                        commandID: record.commandID, status: status,
                        failureDetail: receipt.detail
                    )
                }
            } catch {
                guard !hasStopped, lifecycle == lifecycleRevision, !Task.isCancelled else { return }
                // Keep local pending/review state; do not invent a resend.
                continue
            }
        }
    }

    private func pullSnapshot(_ client: RemoteClient, resumeCursor: Bool = false) async {
        guard !hasStopped else { return }
        snapshotRetryTask?.cancel()
        snapshotRetryTask = nil
        snapshotRevision &+= 1
        let requestRevision = snapshotRevision
        pendingSnapshotRevision = requestRevision
        defer { releaseSnapshotWaiters(for: requestRevision) }
        let lifecycle = lifecycleRevision
        var closedStreamEpoch = false
        do {
            var params: [String: Any] = ["key": sessionKey]
            if resumeCursor, forkMessages == nil {
                params["after_seq"] = newestSequence
                params["generation"] = generation
            }
            let stateRevision = attentionRevision
            let watch = try await client.call(
                WireProtocol.mSessionWatch,
                params: params,
                as: SessionMessagesResponse.self,
                onResponse: { [weak self] in
                    guard let self, self.lifecycleRevision == lifecycle, !self.hasStopped else { return }
                    guard self.snapshotRevision == requestRevision else {
                        // The host may have built this older request later, and
                        // its discarded baseline can contain newer stream text.
                        if self.pendingSnapshotRevision == nil {
                            self.requestCatchUp(fullSnapshot: true)
                        } else {
                            self.supersededSnapshotNeedsCatchUp = true
                        }
                        return
                    }
                    self.eventDelivery?.markSnapshotBoundary()
                    closedStreamEpoch = true
                }
            )
#if DEBUG
            await beforeSnapshotApplyForTesting?()
#endif
            try Task.checkCancellation()
            guard !hasStopped, lifecycle == lifecycleRevision,
                  requestRevision == snapshotRevision else { return }
            if attentionRevision == stateRevision {
                applyAuthoritativeHostState(
                    live: watch.live,
                    attention: watch.attention,
                    marker: watch.marker
                )
            }
            let applied = applySnapshot(watch, updateStaleStreams: closedStreamEpoch)
            if closedStreamEpoch && !applied {
                throw RemoteClient.ConnectionError.invalidResponse
            }
            // Prompt fetching can take another round trip; events need only wait
            // for the watch baseline, not for that unrelated request.
            releaseSnapshotWaiters(for: requestRevision)
            snapshotRetryAttempt = 0
            if isLoading {
                isLoading = false
            }
            if loadError != nil {
                loadError = nil
            }
            refreshSessionPrompts(client)
            await loadPrompts()
            guard !hasStopped, lifecycle == lifecycleRevision,
                  requestRevision == snapshotRevision, !Task.isCancelled else { return }
            persistTail()
        } catch {
            guard !hasStopped, lifecycle == lifecycleRevision,
                  requestRevision == snapshotRevision, !Task.isCancelled else { return }
            // Keep cached content visible. A failed decode after closing a
            // stream epoch must also retry even when the cache is nonempty.
            if visibleMessages.isEmpty || closedStreamEpoch {
                if RemoteRecoveryPolicy.classify(error) == .retryable {
                    if loadError != nil {
                        loadError = nil
                    }
                    if visibleMessages.isEmpty && !isLoading {
                        isLoading = true
                    }
                    let delay = RemoteRecoveryPolicy.backoffDuration(attempt: snapshotRetryAttempt)
                    snapshotRetryAttempt += 1
                    snapshotRetryTask = Task { [weak self] in
                        do { try await Task.sleep(for: delay) }
                        catch { return }
                        guard let self, !Task.isCancelled, !self.hasStopped,
                              self.lifecycleRevision == lifecycle else { return }
                        self.snapshotRetryTask = nil
                        await self.pullSnapshot(client, resumeCursor: closedStreamEpoch ? false : resumeCursor)
                    }
                } else {
                    if isLoading {
                        isLoading = false
                    }
                    let message = error.localizedDescription
                    if loadError != message {
                        loadError = message
                    }
                }
            }
        }
    }

    @discardableResult
    func applySnapshot(_ watch: SessionMessagesResponse, updateStaleStreams: Bool = false) -> Bool {
        // A normal tail reply may arrive after a newer same-generation live
        // event or warmed page. It must not replace that newer visible tail.
        // Authoritative resets and new generations still replace it.
        if watch.kind != "history_reset", watch.resume != "replay",
           watch.generation > 0, watch.generation == generation,
           max(watch.newestSeq, watch.messages.last?.seq ?? 0) < newestSequence {
            // A warmed or independently newer durable tail must not rewind,
            // but the matching watch still establishes the ephemeral baseline.
            guard updateStaleStreams else { return false }
            let drafts = makeStreamingDrafts(from: watch.activeStreams, maxOfficialSeq: max(newestSequence, newestOfficialSeq))
            if drafts != streamingDrafts { streamingDrafts = drafts }
            return true
        }
        withBatchedTimelineUpdate {
            let previousGeneration = generation
            let applied = ConversationWatchApply.apply(
                local: messages,
                localOldest: oldestSequence,
                localNewest: newestSequence,
                localHasMore: hasMoreHistory,
                localGeneration: generation,
                incoming: watch.messages,
                incomingOldest: watch.oldestSeq,
                incomingNewest: watch.newestSeq,
                incomingHasMore: watch.hasMore,
                incomingGeneration: watch.generation,
                resume: watch.resume
            )
            // Warm re-watch with identical tails must not invalidate rows: equal
            // assignments still notify Observation and rebuild the timeline.
            if applied.messages != messages {
                messages = applied.messages
            }
            if applied.oldestSequence != oldestSequence {
                oldestSequence = applied.oldestSequence
            }
            if applied.newestSequence != newestSequence {
                newestSequence = applied.newestSequence
            }
            if applied.hasMoreHistory != hasMoreHistory {
                hasMoreHistory = applied.hasMoreHistory
            }
            if applied.generation != generation {
                generation = applied.generation
            }
            if forkMessages != nil, watch.messages.contains(where: { $0.seq > 0 }) {
                forkMessages = nil
            }
            if watch.kind == "history_reset" || (watch.generation > 0 && watch.generation != previousGeneration) {
                streamSeqByID.removeAll(keepingCapacity: true)
            }
            let nextDrafts = makeStreamingDrafts(from: watch.activeStreams, maxOfficialSeq: max(newestSequence, newestOfficialSeq))
            if nextDrafts != streamingDrafts {
                streamingDrafts = nextDrafts
            }
            let hasPendingSwitch = activePendingModelSwitch != nil
            if !hasPendingSwitch {
                if let incomingModel = watch.model, !incomingModel.isEmpty, incomingModel != sessionModel {
                    sessionModel = incomingModel
                }
                if let incomingEffort = watch.reasoningLevel, !incomingEffort.isEmpty, incomingEffort != sessionReasoningLevel {
                    sessionReasoningLevel = incomingEffort
                }
            }
            if let incomingCatalog = watch.modelCatalog {
                let projectedCatalog = hasPendingSwitch
                    ? incomingCatalog.withSelection(model: sessionModel, effort: sessionReasoningLevel)
                    : incomingCatalog
                let incomingIncomplete = projectedCatalog.canSwitchModel && projectedCatalog.models.isEmpty
                let existingPopulated = (modelCatalog?.models.count ?? 0) > 1
                if !(incomingIncomplete && existingPopulated), projectedCatalog != modelCatalog {
                    modelCatalog = projectedCatalog
                }
                cacheModelCatalogIfPopulated(projectedCatalog)
                if !hasPendingSwitch {
                    if (sessionModel?.isEmpty ?? true),
                       let catalogModel = incomingCatalog.currentModel, !catalogModel.isEmpty {
                        sessionModel = catalogModel
                    }
                    if (sessionReasoningLevel?.isEmpty ?? true),
                       let catalogEffort = incomingCatalog.currentEffort, !catalogEffort.isEmpty {
                        sessionReasoningLevel = catalogEffort
                    }
                }
            } else if let catalog = modelCatalog {
                modelCatalog = catalog.withSelection(model: sessionModel, effort: sessionReasoningLevel)
            }
            let needsCatalogFetch = modelCatalog == nil
                || (modelCatalog?.canSwitchModel == true && (modelCatalog?.models.isEmpty == true))
            if needsCatalogFetch, supportsSessionModelSwitch, modelCatalogTask == nil {
                modelCatalogTask = Task { @MainActor [weak self] in
                    defer { self?.modelCatalogTask = nil }
                    _ = await self?.fetchModelCatalog()
                }
            }
            prefetchSkillsIfNeeded()
        }
        return true
    }

    private func waitForActiveHistoryLoad() async {
        while isLoadingHistory, !hasStopped, !Task.isCancelled {
            await withCheckedContinuation { continuation in
                if !isLoadingHistory || hasStopped {
                    continuation.resume()
                } else {
                    historyLoadWaiters.append(continuation)
                }
            }
        }
    }

    private func releaseHistoryLoadWaiters() {
        let waiters = historyLoadWaiters
        historyLoadWaiters.removeAll(keepingCapacity: true)
        for waiter in waiters { waiter.resume() }
    }

    func loadEarlier() async {
        if isLoadingHistory {
            await waitForActiveHistoryLoad()
            return
        }
        guard hasMoreHistory, oldestSequence > 0 else { return }
        guard let client else {
            // Earlier pages already on disk stay visible; only unread older history needs the host.
            if loadError == nil {
                loadError = String(localized: String.LocalizationValue("error.not_connected"))
            }
            return
        }
        guard !hasStopped else {
            deferredLoadEarlierOnStart = true
            return
        }
        deferredLoadEarlierOnStart = false
        historyLoadRevision &+= 1
        let loadRevision = historyLoadRevision
        let requestedBefore = oldestSequence
        let historyGeneration = generation
        isLoadingHistory = true
        defer {
            if loadRevision == historyLoadRevision {
                isLoadingHistory = false
                releaseHistoryLoadWaiters()
            }
        }
        do {
            let page = try await client.call(
                WireProtocol.mSessionMessages,
                params: [
                    "key": sessionKey,
                    "limit": WireProtocol.messagePageLimit,
                    "before_seq": requestedBefore,
                ],
                as: SessionMessagesResponse.self
            )
            try Task.checkCancellation()
            guard !hasStopped, loadRevision == historyLoadRevision else { return }
            if page.generation > 0, historyGeneration > 0, page.generation != historyGeneration {
                requestCatchUp(fullSnapshot: true)
                return
            }
            guard generation == historyGeneration else { return }
            let previousOldest = oldestSequence
            merge(page.messages)
            if page.oldestSeq > 0 {
                if previousOldest == 0 || page.oldestSeq < previousOldest {
                    if page.oldestSeq != oldestSequence {
                        oldestSequence = page.oldestSeq
                    }
                    if page.hasMore != hasMoreHistory {
                        hasMoreHistory = page.hasMore
                    }
                } else if page.oldestSeq == previousOldest {
                    let narrowed = hasMoreHistory && page.hasMore
                    if narrowed != hasMoreHistory {
                        hasMoreHistory = narrowed
                    }
                }
            } else {
                let floored = oldestOfficialSeq
                if floored > 0, previousOldest == 0 || floored < previousOldest {
                    oldestSequence = floored
                }
                if requestedBefore <= previousOldest || previousOldest == 0 {
                    if page.hasMore != hasMoreHistory {
                        hasMoreHistory = page.hasMore
                    }
                }
            }
            if loadError != nil {
                loadError = nil
            }
            persistTail()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, !hasStopped, loadRevision == historyLoadRevision else { return }
            let message = error.localizedDescription
            if loadError != message {
                loadError = message
            }
        }
    }

    /// Pages earlier until `seq` is loaded (a Your prompts jump past the window).
    /// Returns whether it is loaded; stops when history ends or a page fails.
    @discardableResult
    func loadEarlier(through seq: Int) async -> Bool {
        while !messages.contains(where: { $0.seq == seq }) {
            guard hasMoreHistory, oldestSequence > seq, !hasStopped else { break }
            let before = oldestSequence
            await loadEarlier()
            if oldestSequence >= before { break }
        }
        return messages.contains { $0.seq == seq }
    }

    private func refreshSessionPrompts(_ client: RemoteClient) {
        guard client.supportsUserPrompts, forkMessages == nil else { return }
        sessionPromptsTask?.cancel()
        let lifecycle = lifecycleRevision
        sessionPromptsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let response = try await client.call(
                    WireProtocol.mSessionUserPrompts,
                    params: ["key": self.sessionKey],
                    as: SessionUserPromptsResponse.self
                )
                try Task.checkCancellation()
                guard !self.hasStopped, lifecycle == self.lifecycleRevision else { return }
                if response.prompts != self.sessionPrompts {
                    self.sessionPrompts = response.prompts
                }
                if response.generation != self.sessionPromptsGeneration {
                    self.sessionPromptsGeneration = response.generation
                }
            } catch {
                // Keep the previous list; Your prompts falls back to loaded messages.
                return
            }
        }
    }

    private func loadPrompts() async {
        guard let client, !hasStopped else { return }
        promptRequestRevision &+= 1
        let requestRevision = promptRequestRevision
        let lifecycle = lifecycleRevision
        do {
            let response = try await client.call(
                WireProtocol.mSessionPrompts,
                params: ["key": sessionKey],
                as: SessionPromptsResponse.self
            )
            try Task.checkCancellation()
            guard !hasStopped, lifecycle == lifecycleRevision,
                  requestRevision == promptRequestRevision else { return }
            hostPromptsLoaded = true
            applyPrompts(response.prompts)
        } catch {
            guard !hasStopped, lifecycle == lifecycleRevision,
                  requestRevision == promptRequestRevision, !Task.isCancelled else { return }
            extractOptionsFromMessages()
        }
    }

    func submitQuestion(requestID: String, answers: [NativeQuestionAnswer]) async {
        guard !hasStopped else { return }
        questionFailureIsUncertain = false
        let lifecycle = lifecycleRevision
        guard prompts.contains(where: { $0.requestID == requestID }) else {
            questionSubmissionState = .init(requestID: requestID, status: .stale(nil))
            await loadPrompts()
            return
        }
        guard let client else {
            questionSubmissionState = .init(
                requestID: requestID,
                status: .failed(String(localized: String.LocalizationValue("error.not_connected")))
            )
            return
        }

        questionSubmissionState = .init(requestID: requestID, status: .submitting)
        do {
            let response = try await client.call(
                WireProtocol.mInputQuestion,
                params: [
                    "key": sessionKey,
                    "request_id": requestID,
                    "answers": answers.map { $0.wireValue() }
                ],
                as: NativeQuestionAnswerResult.self
            )
            try Task.checkCancellation()
            guard !hasStopped, lifecycle == lifecycleRevision, !Task.isCancelled,
                  prompts.contains(where: { $0.requestID == requestID }) else { return }
            switch response.status {
            case .delivered:
                retiredQuestionRequestIDs.insert(requestID)
                promptRequestRevision &+= 1
                applyPrompts(prompts.filter { $0.requestID != requestID })
                await loadPrompts()
            case .stale:
                questionSubmissionState = .init(requestID: requestID, status: .stale(response.detail))
                await loadPrompts()
            case .unavailable:
                questionSubmissionState = .init(requestID: requestID, status: .unavailable(response.detail))
                await loadPrompts()
            }
        } catch {
            guard !hasStopped, lifecycle == lifecycleRevision, !Task.isCancelled,
                  prompts.contains(where: { $0.requestID == requestID }) else { return }
            let detail = (error as? RemoteCallError)?.message ?? error.localizedDescription
            questionFailureIsUncertain = PendingCommandStore.hostStatusAfterSendFailure(error) != "rejected"
            questionSubmissionState = .init(requestID: requestID, status: .failed(detail))
        }
    }

    private func applyPrompts(_ newPrompts: [SessionPrompt]) {
        let pending = newPrompts.filter { !retiredQuestionRequestIDs.contains($0.requestID) }
        let nextRequestID = pending.first?.requestID
        if nextRequestID != questionSubmissionState?.requestID {
            questionSubmissionState = nil
        }
        let filtered = pending.filter { $0.requestID == nextRequestID }
        if filtered != prompts {
            prompts = filtered
        }
    }

    private func extractOptionsFromMessages() {
        guard !hostPromptsLoaded else { return }
        applyPrompts(ConversationPromptPolicy.pendingPrompts(from: messages))
    }

    func handle(_ event: RemoteEvent) async {
        guard !hasStopped else { return }
        if let raw = event.rawEnvelopeData {
            let expectedSession = sessionKey
            let decoded = await Self.decodeWireEvent(from: raw, expectedSession: expectedSession)
#if DEBUG
            await beforeRawEventApplyForTesting?()
#endif
            // The watch can start or finish while raw event decoding runs on a
            // different executor. Recheck the barrier before mutating state.
            await waitForSnapshotApplication()
            guard !hasStopped, !Task.isCancelled, !discardedBySnapshotBoundary(event) else { return }
            switch decoded {
            case .resync:
                requestCatchUp(fullSnapshot: true)
                return
            case .ignored:
                return
            case let .historyReset(snapshot):
                if snapshot.generation > generation {
                    if snapshot.attention != nil {
                        attentionRevision += 1
                    }
                    applyAuthoritativeHostState(
                        live: snapshot.live,
                        attention: snapshot.attention,
                        marker: snapshot.marker
                    )
                    clearStreamingDrafts()
                    applySnapshot(snapshot)
                    if let client { refreshSessionPrompts(client) }
                }
                return
            case let .metadata(summary, revision):
                applyMetadata(summary: summary, revision: revision)
                return
            case let .stream(streamEvent):
                applyStreamEvent(streamEvent)
                return
            case let .messages(incoming, fromSeq, live, attention, marker):
                if attention != nil {
                    attentionRevision += 1
                }
                applyAuthoritativeHostState(live: live, attention: attention, marker: marker)
                guard !incoming.isEmpty else { return }
                if let fromSeq, newestSequence > 0, fromSeq > newestSequence + 1 {
                    if let client {
                        await pullSnapshot(client)
                    }
                    return
                }
                withBatchedTimelineUpdate {
                    reconcileStreamingDrafts(with: incoming)
                    merge(incoming)
                }
                if forkMessages != nil, let client {
                    await pullSnapshot(client)
                }
                schedulePromptRefresh()
                persistTail()
                return
            case .fallback:
                break
            }
        }
        // A coalesced gap marker: the subscriber lost events, so pull the
        // authoritative tail instead of merging a partial sequence.
        if event.data["resync"] as? Bool == true {
            requestCatchUp(fullSnapshot: true)
            return
        }
        if let eventSession = event.data["session"] as? String, eventSession != sessionKey {
            return
        }
        let kind = (event.data["kind"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        if kind == "attention" {
            let wasWorking = isAssistantWorking
            applyAttention(from: event.data)
            if wasWorking, !isAssistantWorking {
                requestCatchUp()
                Task { @MainActor [weak self] in
                    await self?.flushPendingModelSwitchIfNeeded()
                }
            }
            return
        }
        if kind == "metadata" {
            applyMetadata(from: event.data)
            return
        }
        if kind == "stream" {
            if let parsed = WireStreamEvent(from: event.data) {
                applyStreamEvent(parsed)
            }
            return
        }
        if kind == "echo" {
            applyEcho(from: event.data)
            persistTail()
            return
        }
        if kind == "history_reset" {
            if let snapshot = try? RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: event.data),
               snapshot.generation > generation {
                if snapshot.attention != nil {
                    attentionRevision += 1
                }
                applyAuthoritativeHostState(
                    live: snapshot.live,
                    attention: snapshot.attention,
                    marker: snapshot.marker
                )
                clearStreamingDrafts()
                applySnapshot(snapshot)
                if let client { refreshSessionPrompts(client) }
            }
            return
        }
        if kind == "command" || kind == "command_status" || kind == "receipt" {
            if let commandID = (event.data["command_id"] as? String)
                ?? (event.data["commandID"] as? String),
               let receipt = CommandStatusResponse.receipt(from: event.data),
               let status = receipt.status ?? (event.data["status"] as? String) {
                applyCommandStatus(commandID: commandID, status: status, failureDetail: receipt.detail)
            }
            return
        }
        var incoming: [RichMessage] = []
        if let messageDict = event.data["message"] as? [String: Any],
           let message = try? RemoteJSONDecoder.decode(RichMessage.self, from: messageDict),
           message.seq > 0 {
            incoming.append(message)
        } else if let batch = event.data["messages"] as? [[String: Any]] {
            for item in batch {
                if let message = try? RemoteJSONDecoder.decode(RichMessage.self, from: item),
                   message.seq > 0 {
                    incoming.append(message)
                }
            }
        } else if let batchAny = event.data["messages"] as? [Any] {
            for item in batchAny {
                if let message = try? RemoteJSONDecoder.decode(RichMessage.self, from: item),
                   message.seq > 0 {
                    incoming.append(message)
                }
            }
        }
        let deltaLive = event.data["live"] as? Bool
        let deltaAttention = (event.data["attention"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap(AttentionKind.init(rawValue:))
        let deltaMarker = event.data["marker"] as? String
        if deltaAttention != nil {
            attentionRevision += 1
        }
        applyAuthoritativeHostState(live: deltaLive, attention: deltaAttention, marker: deltaMarker)
        guard !incoming.isEmpty else { return }
        if let fromSequence = event.data["from_seq"] as? Int,
           newestSequence > 0,
           fromSequence > newestSequence + 1 {
            if let client {
                await pullSnapshot(client)
            }
            return
        }
        withBatchedTimelineUpdate {
            reconcileStreamingDrafts(with: incoming)
            merge(incoming)
        }
        // Deltas use destination sequence numbers. Fetch its full current tail
        // before replacing source history, rather than merging unrelated seqs.
        if forkMessages != nil, let client {
            await pullSnapshot(client)
        }
        schedulePromptRefresh()
        persistTail()
    }

    private func applyMetadata(from data: [String: Any]) {
        // Host shape: kind=metadata, session=<key string>, revision, summary=<SessionSummary>.
        guard let summaryDict = data["summary"] as? [String: Any],
              let summary = try? RemoteJSONDecoder.decode(SessionSummary.self, from: summaryDict)
        else { return }
        applyMetadata(summary: summary, revision: SessionListStore.revision(from: data))
    }

    private func applyMetadata(summary: SessionSummary, revision: UInt64?) {
        attentionRevision += 1
        let wasWorking = isAssistantWorking
        applyAuthoritativeAttention(summary.attention)
        if wasWorking, !isAssistantWorking { requestCatchUp() }
        if summary.live != isLive {
            isLive = summary.live
        }
        onSessionMetadata?(summary, revision)
    }

    private func merge(_ incoming: [RichMessage]) {
        let beforeIDs = Set(messages.compactMap(\.commandID))
        let combined = ConversationMessageMerge.combining(messages, with: incoming)
        if combined != messages {
            messages = combined
        }
        let newest = max(newestSequence, newestOfficialSeq)
        if newest != newestSequence {
            newestSequence = newest
        }
        let oldestOfficial = oldestOfficialSeq
        if oldestSequence == 0 {
            if oldestOfficial != oldestSequence {
                oldestSequence = oldestOfficial
            }
        } else if oldestOfficial > 0 {
            let floored = min(oldestSequence, oldestOfficial)
            if floored != oldestSequence {
                oldestSequence = floored
            }
        }
        extractOptionsFromMessages()
        // Official transcript consumed a local echo — drop resolved pending metadata.
        let afterIDs = Set(messages.compactMap(\.commandID))
        let consumed = beforeIDs.subtracting(afterIDs)
        for commandID in consumed where !hostID.isEmpty {
            PendingCommandStore.remove(hostID: hostID, commandID: commandID)
        }
    }

    private var newestOfficialSeq: Int {
        messages.lazy.map(\.seq).filter { $0 > 0 }.max() ?? 0
    }

    private var oldestOfficialSeq: Int {
        messages.lazy.map(\.seq).filter { $0 > 0 }.min() ?? 0
    }

    private func allocateLocalSeq() -> Int {
        let seq = nextLocalSeq
        if nextLocalSeq > Int.min {
            nextLocalSeq -= 1
        }
        return seq
    }

    private func restoreLocalSeqCursor() {
        let minLocal = messages.lazy.map(\.seq).filter { $0 < 0 }.min() ?? 0
        if minLocal < 0 {
            nextLocalSeq = minLocal - 1
        }
    }

    /// Applies a delivery state to the matching local bubble; returns whether
    /// any bubble matched.
    @discardableResult
    private func updateLocalDelivery(
        _ delivery: MessageDelivery,
        text: String? = nil,
        seq: Int? = nil,
        commandID: String? = nil,
        failureDetail: String? = nil
    ) -> Bool {
        let needle = text.map { ConversationMessageMerge.normalizedText($0) }
        for index in messages.indices.reversed() {
            let message = messages[index]
            guard message.isLocal else { continue }
            if let seq, message.seq != seq { continue }
            if let commandID, message.commandID != commandID { continue }
            if let needle, ConversationMessageMerge.normalizedText(message.text) != needle { continue }
            messages[index].delivery = delivery
            if let failureDetail {
                messages[index].failureDetail = failureDetail
            } else if delivery == .sent || delivery == .pending || delivery == .accepted {
                messages[index].failureDetail = nil
            }
            return true
        }
        return false
    }

    private func applyAttention(from data: [String: Any]) {
        let liveFlag = data["live"] as? Bool
        let raw = ((data["attention"] as? String) ?? "none")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let value = AttentionKind(rawValue: raw) ?? .none
        let marker = data["marker"] as? String
        // Host hint right after input was injected: not an authoritative state, so it
        // neither bumps the snapshot guard nor overwrites `attention`.
        if (data["provisional"] as? Bool) == true {
            if let liveFlag, liveFlag != isLive {
                isLive = liveFlag
            }
            if value == .working, attention != .working, attention != .waiting {
                beginProvisionalWorking()
            }
            return
        }
        attentionRevision += 1
        applyAuthoritativeHostState(live: liveFlag, attention: value, marker: marker)
        if attention == .waiting {
            schedulePromptRefresh()
        }
    }

    private func applyEcho(from data: [String: Any]) {
        let rawText: String?
        if let text = data["text"] as? String {
            rawText = text
        } else if let message = data["message"] as? [String: Any] {
            rawText = message["text"] as? String
        } else {
            rawText = nil
        }
        let trimmed = ConversationMessageMerge.normalizedText(rawText)
        guard !trimmed.isEmpty else { return }

        let echoCommandID = (data["command_id"] as? String)
            ?? ((data["message"] as? [String: Any])?["command_id"] as? String)

        if let index = messages.lastIndex(where: { message in
            if let echoCommandID, let localID = message.commandID, !echoCommandID.isEmpty {
                return message.isLocal && localID == echoCommandID
            }
            return message.isLocal
                && message.role.lowercased() == "user"
                && ConversationMessageMerge.normalizedText(message.text) == trimmed
        }) {
            // Prefer honest receipt progression when capability is on; otherwise legacy sent.
            if supportsCommandReceipts {
                if messages[index].delivery == .pending {
                    messages[index].delivery = .accepted
                }
            } else {
                messages[index].delivery = .sent
            }
            if let echoCommandID, messages[index].commandID == nil {
                messages[index].commandID = echoCommandID
            }
            return
        }
        // A watch delta can win the race with the host's input broadcast.
        // The transcript includes upload tokens; the broadcast contains only prose.
        let echoBody = HostPasteAttachment.body(trimmed)
        if messages.reversed().contains(where: { message in
            guard message.seq > 0, message.role.lowercased() == "user" else { return false }
            return ConversationMessageMerge.normalizedText(message.text) == trimmed
                || (!echoBody.isEmpty && ConversationMessageMerge.displayBody(message) == echoBody)
        }) {
            return
        }
        let seq = allocateLocalSeq()
        messages.append(
            RichMessage(
                seq: seq,
                role: "user",
                text: trimmed,
                delivery: supportsCommandReceipts ? .accepted : .sent,
                timestamp: Date().timeIntervalSince1970,
                commandID: echoCommandID,
                localAfterSeq: newestOfficialSeq
            )
        )
    }

    private func persistTail() {
        guard !hostID.isEmpty, tailDirty else { return }
        tailDirty = false
        // Persist every synchronized official page (incl. Load earlier), then bound + recompute cursors.
        // Keep tool bodies out of the reopen cache so warm paint stays text-first.
        let slimMessages = messages.map { message in
            guard let tools = message.tools, !tools.isEmpty else { return message }
            var copy = message
            copy.tools = tools.map { $0.strippingBodies() }
            return copy
        }
        var snapshot = ConversationHistoryBudget.snapshot(
            hostID: hostID,
            sessionKey: sessionKey,
            messages: slimMessages,
            hasMoreHistory: hasMoreHistory,
            generation: generation
        )
        snapshot.forkMessages = forkMessages
        ConversationTailCache.save(snapshot)
        let retainedSeqs = Set(snapshot.messages.map(\.seq))
        // Only the saved cache is bounded. Trimming the open conversation would drop
        // a just-loaded earlier page and make automatic loading fetch it forever.
        guard !messages.contains(where: { $0.seq > 0 && !retainedSeqs.contains($0.seq) }) else { return }
        // Keep in-memory cursors aligned with what was actually retained.
        if snapshot.oldestSequence > 0, snapshot.oldestSequence != oldestSequence {
            oldestSequence = snapshot.oldestSequence
        }
        if snapshot.newestSequence > 0, snapshot.newestSequence != newestSequence {
            newestSequence = snapshot.newestSequence
        }
        if snapshot.hasMoreHistory != hasMoreHistory {
            hasMoreHistory = snapshot.hasMoreHistory
        }
    }

    /// Fetch tool bodies for merged activity cards (one or more host message seqs).
    @discardableResult
    func fetchToolDetails(sourceSeqs: [Int]) async -> [ToolCall]? {
        let seqs = sourceSeqs.filter { $0 > 0 }
        guard !seqs.isEmpty else { return nil }
        var combined: [ToolCall] = []
        var anyFound = false
        for seq in seqs {
            if let tools = await fetchToolDetails(messageSeq: seq) {
                anyFound = true
                combined.append(contentsOf: tools)
            }
        }
        return anyFound ? combined : nil
    }

    /// Fetch tool bodies for one history message when the activity sheet opens.
    @discardableResult
    func fetchToolDetails(messageSeq: Int) async -> [ToolCall]? {
        guard forkMessages == nil, messageSeq > 0, !hasStopped,
              let index = messages.firstIndex(where: { $0.seq == messageSeq }) else { return nil }
        let existing = messages[index].tools ?? []
        if !existing.isEmpty, existing.allSatisfy({ !$0.needsDetailFetch }) {
            return existing
        }
        guard let client else { return existing.isEmpty ? nil : existing }
        let historyGeneration = generation
        let lifecycle = lifecycleRevision
        do {
            let response: SessionToolDetailResponse
#if DEBUG
            if let request = toolDetailRequestForTesting {
                response = try await request(messageSeq)
            } else {
                response = try await requestToolDetails(client, messageSeq: messageSeq)
            }
#else
            response = try await requestToolDetails(client, messageSeq: messageSeq)
#endif
            try Task.checkCancellation()
            guard !hasStopped, lifecycle == lifecycleRevision, generation == historyGeneration,
                  response.seq == 0 || response.seq == messageSeq,
                  let currentIndex = messages.firstIndex(where: { $0.seq == messageSeq })
            else { return nil }
            let current = messages[currentIndex].tools ?? []
            if let reason = response.unavailable, !reason.isEmpty, response.tools.isEmpty {
                return current.isEmpty ? nil : current
            }
            let details = Dictionary(response.tools.map { ($0.callID, $0) }, uniquingKeysWith: { _, latest in latest })
            let requested = Dictionary(existing.map { ($0.callID, $0) }, uniquingKeysWith: { _, latest in latest })
            let merged: [ToolCall]
            if existing.isEmpty, current.isEmpty {
                var seen = Set<String>()
                merged = response.tools.filter { seen.insert($0.callID).inserted }.compactMap { details[$0.callID] }
            } else {
                merged = current.map { tool in
                    guard let original = requested[tool.callID],
                          tool.strippingBodies() == original.strippingBodies(),
                          let detail = details[tool.callID] else { return tool }
                    return tool.mergingDetail(from: detail)
                }
            }
            messages[currentIndex].tools = merged
            return merged
        } catch {
            guard !hasStopped, lifecycle == lifecycleRevision, generation == historyGeneration,
                  let current = messages.first(where: { $0.seq == messageSeq })?.tools else { return nil }
            return current.isEmpty ? nil : current
        }
    }

    private func requestToolDetails(_ client: RemoteClient, messageSeq: Int) async throws -> SessionToolDetailResponse {
        try await client.call(
            WireProtocol.mSessionToolDetail,
            params: ["key": sessionKey, "seq": messageSeq, "limit": 32],
            as: SessionToolDetailResponse.self
        )
    }

    private func allocateStreamSeq(for streamID: String) -> Int {
        if let existing = streamSeqByID[streamID] {
            return existing
        }
        let assigned = nextStreamSeq
        if nextStreamSeq > Int.min {
            nextStreamSeq -= 1
        }
        streamSeqByID[streamID] = assigned
        return assigned
    }

    private func clearStreamingDrafts() {
        streamSeqByID.removeAll(keepingCapacity: true)
        if !streamingDrafts.isEmpty {
            streamingDrafts = []
        }
    }

    private func makeStreamingDrafts(
        from snapshots: [WireStreamDraft]?,
        maxOfficialSeq: Int
    ) -> [StreamingDraft] {
        guard let snapshots, !snapshots.isEmpty else { return [] }
        var result: [StreamingDraft] = []
        for snap in snapshots {
            guard !snap.streamID.isEmpty,
                  !snap.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if snap.complete && maxOfficialSeq > snap.afterSeq {
                continue
            }
            result.append(StreamingDraft(
                streamID: snap.streamID,
                syntheticSeq: allocateStreamSeq(for: snap.streamID),
                text: snap.text,
                rev: snap.rev,
                afterSeq: snap.afterSeq,
                complete: snap.complete,
                timestamp: snap.timestamp
            ))
        }
        return result
    }

    private func applyStreamEvent(_ event: WireStreamEvent) {
        let op = event.op.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch op {
        case "clear":
            guard let sid = event.streamID, !sid.isEmpty else {
                clearStreamingDrafts()
                return
            }
            streamingDrafts.removeAll { $0.streamID == sid }
            streamSeqByID.removeValue(forKey: sid)
        case "replace":
            guard let sid = event.streamID, !sid.isEmpty else { return }
            let nextText = event.text ?? ""
            if let idx = streamingDrafts.firstIndex(where: { $0.streamID == sid }) {
                guard event.rev >= streamingDrafts[idx].rev else { return }
                var draft = streamingDrafts[idx]
                draft.text = nextText
                draft.rev = event.rev
                if let afterSeq = event.afterSeq { draft.afterSeq = afterSeq }
                draft.complete = draft.complete || event.complete
                if let timestamp = event.timestamp { draft.timestamp = timestamp }
                streamingDrafts[idx] = draft
            } else {
                guard !nextText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                let seq = allocateStreamSeq(for: sid)
                streamingDrafts.append(StreamingDraft(
                    streamID: sid,
                    syntheticSeq: seq,
                    text: nextText,
                    rev: event.rev,
                    afterSeq: event.afterSeq ?? newestOfficialSeq,
                    complete: event.complete,
                    timestamp: event.timestamp
                ))
            }
        case "delta":
            guard let sid = event.streamID, !sid.isEmpty else { return }
            let chunk = event.delta ?? ""
            if let idx = streamingDrafts.firstIndex(where: { $0.streamID == sid }) {
                guard event.rev > streamingDrafts[idx].rev else { return }
                if let firstRevision = event.firstRev,
                   (streamingDrafts[idx].rev == Int.max || firstRevision != streamingDrafts[idx].rev + 1) {
                    // A locally or remotely merged batch straddles our baseline
                    // (or contains a gap). Its suffix cannot be recovered safely.
                    requestCatchUp(fullSnapshot: true)
                    return
                }
                var draft = streamingDrafts[idx]
                if !chunk.isEmpty {
                    draft.text += chunk
                }
                draft.rev = event.rev
                if let afterSeq = event.afterSeq { draft.afterSeq = afterSeq }
                draft.complete = draft.complete || event.complete
                if let timestamp = event.timestamp { draft.timestamp = timestamp }
                streamingDrafts[idx] = draft
            } else if (event.firstRev ?? event.rev) == 1 && !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let seq = allocateStreamSeq(for: sid)
                streamingDrafts.append(StreamingDraft(
                    streamID: sid,
                    syntheticSeq: seq,
                    text: chunk,
                    rev: event.rev,
                    afterSeq: event.afterSeq ?? newestOfficialSeq,
                    complete: event.complete,
                    timestamp: event.timestamp
                ))
            } else if event.rev > 1 {
                requestCatchUp(fullSnapshot: true)
            }
        default:
            break
        }
    }

    private func reconcileStreamingDrafts(with incoming: [RichMessage]) {
        guard !streamingDrafts.isEmpty else { return }
        let officialAssistants = incoming.filter {
            $0.seq > 0 && $0.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "assistant"
        }
        guard !officialAssistants.isEmpty else { return }
        let maxSeq = officialAssistants.map(\.seq).max() ?? 0
        var kept: [StreamingDraft] = []
        for draft in streamingDrafts {
            let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let bodyMatched = !trimmed.isEmpty && officialAssistants.contains { msg in
                guard msg.seq > draft.afterSeq || draft.afterSeq == 0 else { return false }
                let body = ConversationMessageMerge.normalizedText(msg.text)
                guard !body.isEmpty else { return false }
                return body == trimmed
                    || body.hasPrefix(trimmed)
                    || (trimmed.count >= 16 && body.contains(trimmed))
            }
            let completedSuperseded = draft.complete && maxSeq > draft.afterSeq
            if bodyMatched || completedSuperseded {
                streamSeqByID.removeValue(forKey: draft.streamID)
            } else {
                kept.append(draft)
            }
        }
        if kept != streamingDrafts {
            streamingDrafts = kept
        }
    }

    private func schedulePromptRefresh() {
        promptRefreshTask?.cancel()
        promptRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.loadPrompts()
        }
    }
}

private nonisolated struct WireStreamEvent: Decodable, Sendable {
    let streamID: String?
    let op: String
    let rev: Int
    let firstRev: Int?
    let text: String?
    let delta: String?
    let afterSeq: Int?
    let complete: Bool
    let timestamp: Double?

    enum CodingKeys: String, CodingKey {
        case streamID = "stream_id"
        case op, rev, text, delta, complete, timestamp
        case firstRev = "first_rev"
        case afterSeq = "after_seq"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        streamID = container.decodeFlexibleOptionalString(forKey: .streamID)
        op = container.decodeFlexibleString(forKey: .op, default: "")
        rev = container.decodeFlexibleInt(forKey: .rev, default: 0)
        firstRev = container.contains(.firstRev) ? container.decodeFlexibleInt(forKey: .firstRev) : nil
        text = container.decodeFlexibleOptionalString(forKey: .text)
        delta = container.decodeFlexibleOptionalString(forKey: .delta)
        afterSeq = container.contains(.afterSeq) ? container.decodeFlexibleInt(forKey: .afterSeq) : nil
        complete = container.decodeFlexibleBool(forKey: .complete)
        timestamp = container.contains(.timestamp) ? container.decodeFlexibleDouble(forKey: .timestamp) : nil
    }

    init?(from dict: [String: Any]) {
        guard let op = dict["op"] as? String, !op.isEmpty else { return nil }
        self.op = op
        self.streamID = dict["stream_id"] as? String
        if let rev = dict["rev"] as? Int {
            self.rev = rev
        } else if let rev = dict["rev"] as? Double {
            self.rev = Int(rev)
        } else {
            self.rev = 0
        }
        self.firstRev = dict["first_rev"] as? Int
        self.text = dict["text"] as? String
        self.delta = dict["delta"] as? String
        if let after = dict["after_seq"] as? Int {
            self.afterSeq = after
        } else if let after = dict["after_seq"] as? Double {
            self.afterSeq = Int(after)
        } else {
            self.afterSeq = nil
        }
        self.complete = (dict["complete"] as? Bool) ?? false
        self.timestamp = dict["timestamp"] as? Double
    }
}

private nonisolated enum DecodedConversationWireEvent: Sendable {
    case resync
    case ignored
    case historyReset(SessionMessagesResponse)
    case metadata(SessionSummary, UInt64?)
    case stream(WireStreamEvent)
    case messages([RichMessage], fromSeq: Int?, live: Bool?, attention: AttentionKind?, marker: String?)
    case fallback
}

private nonisolated struct ConversationEventPayload: Decodable, Sendable {
    let resync: Bool
    let session: String?
    let kind: String?
    let live: Bool?
    let attention: AttentionKind?
    let marker: String?
    let summary: SessionSummary?
    let revision: UInt64?
    let fromSeq: Int?
    let message: RichMessage?
    let messages: [RichMessage]
    let streamID: String?
    let op: String?
    let rev: Int?
    let firstRev: Int?
    let text: String?
    let delta: String?
    let afterSeq: Int?
    let complete: Bool
    let timestamp: Double?

    enum CodingKeys: String, CodingKey {
        case resync, session, kind, live, attention, marker, summary, revision, epoch
        case fromSeq = "from_seq"
        case message, messages
        case streamID = "stream_id"
        case op, rev, text, delta, complete, timestamp
        case firstRev = "first_rev"
        case afterSeq = "after_seq"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resync = container.decodeFlexibleBool(forKey: .resync)
        session = container.decodeFlexibleOptionalString(forKey: .session)
        kind = container.decodeFlexibleOptionalString(forKey: .kind)
        live = container.contains(.live) ? container.decodeFlexibleBool(forKey: .live) : nil
        attention = container.decodeFlexibleOptionalString(forKey: .attention)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap(AttentionKind.init(rawValue:))
        marker = container.contains(.marker) ? container.decodeFlexibleString(forKey: .marker) : nil
        summary = try? container.decodeIfPresent(SessionSummary.self, forKey: .summary)
        if container.contains(.revision) {
            revision = UInt64(max(0, container.decodeFlexibleDouble(forKey: .revision)))
        } else if container.contains(.epoch) {
            revision = UInt64(max(0, container.decodeFlexibleDouble(forKey: .epoch)))
        } else {
            revision = nil
        }
        fromSeq = container.contains(.fromSeq) ? container.decodeFlexibleInt(forKey: .fromSeq) : nil
        message = try? container.decodeIfPresent(RichMessage.self, forKey: .message)
        if let wrapped = try? container.decodeIfPresent([FailableDecodable<RichMessage>].self, forKey: .messages) {
            messages = wrapped.compactMap(\.value).filter { $0.seq > 0 }
        } else {
            messages = []
        }
        streamID = container.decodeFlexibleOptionalString(forKey: .streamID)
        op = container.decodeFlexibleOptionalString(forKey: .op)
        rev = container.contains(.rev) ? container.decodeFlexibleInt(forKey: .rev) : nil
        firstRev = container.contains(.firstRev) ? container.decodeFlexibleInt(forKey: .firstRev) : nil
        text = container.decodeFlexibleOptionalString(forKey: .text)
        delta = container.decodeFlexibleOptionalString(forKey: .delta)
        afterSeq = container.contains(.afterSeq) ? container.decodeFlexibleInt(forKey: .afterSeq) : nil
        complete = container.decodeFlexibleBool(forKey: .complete)
        timestamp = container.contains(.timestamp) ? container.decodeFlexibleDouble(forKey: .timestamp) : nil
    }

    var streamEvent: WireStreamEvent? {
        guard let op, !op.isEmpty else { return nil }
        return WireStreamEvent(from: [
            "op": op,
            "stream_id": streamID as Any,
            "rev": rev ?? 0,
            "first_rev": firstRev as Any,
            "text": text as Any,
            "delta": delta as Any,
            "after_seq": afterSeq as Any,
            "complete": complete,
            "timestamp": timestamp as Any,
        ].compactMapValues { value in
            if case Optional<Any>.none = value { return nil }
            return value
        })
    }
}

private extension ConversationStore {
    @concurrent
    static func decodeWireEvent(from rawEnvelope: Data, expectedSession: String) async -> DecodedConversationWireEvent {
        guard let payload = try? RemoteJSONDecoder.decodeEnvelopeData(ConversationEventPayload.self, from: rawEnvelope) else {
            return .fallback
        }
        if payload.resync { return .resync }
        if let eventSession = payload.session, eventSession != expectedSession { return .ignored }
        let kind = payload.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch kind {
        case "attention", "echo", "command", "command_status", "receipt":
            return .fallback
        case "stream":
            if let stream = payload.streamEvent {
                return .stream(stream)
            }
            return .ignored
        case "history_reset":
            if let snapshot = try? RemoteJSONDecoder.decodeEnvelopeData(SessionMessagesResponse.self, from: rawEnvelope) {
                return .historyReset(snapshot)
            }
            return .ignored
        case "metadata":
            if let summary = payload.summary {
                return .metadata(summary, payload.revision)
            }
            return .ignored
        default:
            if let single = payload.message, single.seq > 0 {
                return .messages(
                    [single],
                    fromSeq: payload.fromSeq,
                    live: payload.live,
                    attention: payload.attention,
                    marker: payload.marker
                )
            }
            if !payload.messages.isEmpty {
                return .messages(
                    payload.messages,
                    fromSeq: payload.fromSeq,
                    live: payload.live,
                    attention: payload.attention,
                    marker: payload.marker
                )
            }
            return .ignored
        }
    }
}
