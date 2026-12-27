import Foundation
import Observation

/// 会话对话状态：消息列表、提问选项与错误可见状态。
///
/// 实时底部状态条改由 `TerminalStore` 提供——同一连接上重复 `screen.watch`
/// 会被服务端当成已订阅而返回空首帧，并在 `unwatch` 时误伤仍在看画面的一方。
@MainActor
@Observable
final class ConversationStore {
    var messages: [RichMessage] = [] {
        didSet {
            tailDirty = true
            refreshTimeline()
        }
    }
    var forkMessages: [RichMessage]? {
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

    var streamingDrafts: [StreamingDraft] = [] {
        didSet {
            if oldValue != streamingDrafts {
                refreshStreamingTimeline()
            }
        }
    }
    @ObservationIgnored var historyRowCount = 0
    @ObservationIgnored var nextStreamSeq = -1_000_000
    @ObservationIgnored var streamSeqByID: [String: Int] = [:]
    @ObservationIgnored var suppressTimelineRefresh = false

    func withBatchedTimelineUpdate(_ body: () -> Void) {
        let wasSuppressed = suppressTimelineRefresh
        suppressTimelineRefresh = true
        body()
        suppressTimelineRefresh = wasSuppressed
        if !wasSuppressed {
            refreshTimeline()
        }
    }

    func refreshTimeline() {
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

    func refreshStreamingTimeline() {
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

    func recordTimelineRefresh(changed: Bool) {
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
    var hasRunningTool = false

    func refreshRunningToolFlag() {
        let next = messages.contains {
            ($0.tools ?? []).contains { $0.status == "running" && $0.kind != "question" }
        }
        if next != hasRunningTool {
            hasRunningTool = next
        }
    }
    var prompts: [SessionPrompt] = []
    var sessionModel: String?
    var sessionReasoningLevel: String?
    var modelCatalog: SessionModelsResponse?
    /// Offline-first optimistic model/effort projection rendered immediately in
    /// the composer badge and model picker on frame 0 (including while syncing
    /// asynchronously or host-deferred during an active turn), while
    /// `observedSessionModel` stays strictly host-observed ground truth.
    var displaySessionModel: String?
    var displaySessionReasoningLevel: String?
    var displayModelCatalog: SessionModelsResponse?
    /// Observed host evidence for this session only; pending desired switches
    /// stay separate so neither cached catalogs nor optimistic choices are ever
    /// presented as the session's observed model.
    var observedSessionModel: String?
    var observedSessionReasoningLevel: String?
    @ObservationIgnored var modelCatalogTemplate: SessionModelsResponse?
    @ObservationIgnored var modelRefreshTask: Task<Void, Never>?
    @ObservationIgnored var modelRefreshRequested = false
    @ObservationIgnored var localPendingModel: String?
    @ObservationIgnored var localPendingEffort: String?
    @ObservationIgnored var hasLocalPendingSwitch = false
    /// Desired selection accepted by the host as `deferred` (or `immediate`
    /// awaiting keyed refresh) so the composer keeps showing the user's choice
    /// seamlessly until observed host state catches up or changes externally.
    @ObservationIgnored var deferredModel: String?
    @ObservationIgnored var deferredEffort: String?
    @ObservationIgnored var deferredBaselineModel: String?
    @ObservationIgnored var deferredBaselineEffort: String?
    @ObservationIgnored var hasDeferredModelSwitch = false
    /// Bounded post-switch hold after an `immediate` `session.setModel` reply:
    /// prevents a stale pre-respawn `session.models` / `kind: "model"` / snapshot
    /// echoing the old baseline (or transient `nil`) from flashing the composer
    /// badge back while the replacement CLI finishes booting.
    struct RecentModelSwitchHold {
        let baselineModel: String?
        let baselineEffort: String?
        let targetModel: String?
        let targetEffort: String?
        let expiresAt: Date
    }
    @ObservationIgnored var recentModelSwitchHold: RecentModelSwitchHold?
    static let recentModelSwitchHoldDuration: TimeInterval = 12
    @ObservationIgnored var inFlightModelSwitchRevision: Int?
    @ObservationIgnored var inFlightLocalSwitchActive = false
    @ObservationIgnored var modelStateRevision: UInt64 = 0
    @ObservationIgnored var lastActiveChatModelRefreshAt: Date?
    static let maxModelRefreshAttempts = 4
    static let modelRefreshRetryDelays: [Duration] = [
        .milliseconds(250), .milliseconds(750), .milliseconds(1_500),
    ]
    @ObservationIgnored var pendingModelSwitchTask: Task<Void, Never>?
    @ObservationIgnored let modelPreferences: ModelPreferenceStore = .shared
    var cachedSkills: [ComposerSkillItem] = []
    @ObservationIgnored var skillsLoaded = false
    @ObservationIgnored var skillsFetchTask: Task<Void, Never>?
    var questionSubmissionState: NativeQuestionSubmissionState?
    var questionFailureIsUncertain = false
    /// Host `session.prompts` answered once: its native request identity wins over the
    /// rough message-derived fallback, so incoming messages never reset question drafts.
    @ObservationIgnored var hostPromptsLoaded = false
    @ObservationIgnored var retiredQuestionRequestIDs = Set<String>()
    var isLive = false
    var loadError: String?
    var isLoading = false
    var isLoadingHistory = false
    var hasMoreHistory = false {
        didSet {
            if hasMoreHistory != oldValue { tailDirty = true }
        }
    }
    var oldestSequence = 0
    var newestSequence = 0
    var attention: AttentionKind = .none

    /// Set the instant the user submits text (or the host hints the turn started);
    /// shows Working before the agent's transcript confirms it.
    var provisionalWorkingSince: Date?
    @ObservationIgnored var provisionalExpiryTask: Task<Void, Never>?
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

    var sessionKey: String
    let hostID: String
    @ObservationIgnored weak var client: RemoteClient?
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
        if hasPendingMarkRead {
            Task { [weak self] in
                await self?.flushPendingMarkRead()
            }
        }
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
    @ObservationIgnored var onSessionStateSync: ((String, Bool?, AttentionKind?, String?) -> Void)?
    /// 本地气泡从 -1 递减，永不使用 0（merge 会与缺 seq 的解码默认值撞车）。
    @ObservationIgnored var nextLocalSeq = -1
    @ObservationIgnored var attentionRevision = 0
    @ObservationIgnored var eventTask: Task<Void, Never>?
    @ObservationIgnored weak var eventDelivery: RemoteEventDelivery?
    @ObservationIgnored var receiptPollTask: Task<Void, Never>?
    @ObservationIgnored var readyHandlerID: UUID?
    @ObservationIgnored var catchUpTask: Task<Void, Never>?
    @ObservationIgnored var catchUpRequested = false
    /// The next catch-up must not trust the local resume cursor (event gap).
    @ObservationIgnored var catchUpFullSnapshot = false
    /// Unified durable watch driver for `session.watch` (decouples silent UI cache retention from background retries).
    @ObservationIgnored var watchDriver = DurableWatchDriver()
    /// 将一批实时增量收敛为一次提示选项查询，避免每条消息都占用同一条远程连接。
    @ObservationIgnored var promptRefreshTask: Task<Void, Never>?
    /// 上次成功应用到的历史代次；重连时带给开发机，对不上则改取尾部。
    @ObservationIgnored var generation = 0 {
        didSet {
            if generation != oldValue { tailDirty = true }
        }
    }
    /// Set whenever persisted tail inputs change; avoids redundant disk writes
    /// when a warm pane suspends without receiving new messages.
    @ObservationIgnored var tailDirty = false
    @ObservationIgnored var appliedWarmedTail = false
    @ObservationIgnored var lifecycleRevision = 0
    @ObservationIgnored var historyLoadRevision = 0
    @ObservationIgnored var historyLoadWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var deferredLoadEarlierOnStart = false
    @ObservationIgnored var snapshotRevision = 0
    @ObservationIgnored var pendingSnapshotRevision: Int?
    @ObservationIgnored var supersededSnapshotNeedsCatchUp = false
    @ObservationIgnored var snapshotWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var promptRequestRevision = 0
    @ObservationIgnored var hasStopped = false
    /// Monotonic read-ack generations: guarantees `session.markRead` is never
    /// silently lost on transient disconnects or key promotions and retries
    /// automatically once the host connection becomes ready.
    @ObservationIgnored var markReadRequestedGeneration: UInt64 = 0
    @ObservationIgnored var markReadConfirmedGeneration: UInt64 = 0
    @ObservationIgnored var markReadInFlight = false
    var hasPendingMarkRead: Bool { markReadConfirmedGeneration < markReadRequestedGeneration }
    /// Tail of this conversation's outgoing order (owner requirement 2026-10-11): the
    /// client queues sends, so the host never sees a second input while one is confirming.
    @ObservationIgnored var outboundTail: Task<Void, Never>?
    /// Sends handed to the outgoing order that have not finished their request yet.
    var queuedOutboundCount = 0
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
    /// Tests intercept keyed `session.models` refresh requests (late evidence, active chat, switch convergence).
    var modelsRequestForTesting: (@MainActor ([String: Any]) async throws -> SessionModelsResponse)?
    /// Tests intercept `session.markRead` to verify failure retry, coalescing, and reconnect flush.
    var markReadRequestForTesting: (@MainActor (String) async throws -> Void)?
#endif

    var timelineItems: [ConversationTimelineItem] = []

    /// Manual per-session turn-fold expansion overrides (persisted while the store lives).
    var expandedTurnKeys: Set<String> = []

    func toggleTurnFold(_ turnKey: String) {
        if expandedTurnKeys.contains(turnKey) {
            expandedTurnKeys.remove(turnKey)
        } else {
            expandedTurnKeys.insert(turnKey)
        }
    }

    /// Host list of every human prompt in the session (`session.userPrompts`).
    /// History is paged, but Your prompts covers the whole session.
    var sessionPrompts: [RichMessage] = [] {
        didSet { userPromptsCacheSeqs = nil }
    }
    @ObservationIgnored var sessionPromptsGeneration = 0
    @ObservationIgnored var sessionPromptsTask: Task<Void, Never>?

    /// Your prompts, oldest first: the host's full list merged with loaded
    /// messages (loaded text wins); only the loaded part on hosts without the list.
    /// Bodies read this several times per layout pass; the string-heavy filter
    /// runs only when its inputs actually change (seq-keyed fast path first).
    @ObservationIgnored var userPromptsCacheSeqs: (loaded: [Int], session: [Int], usable: Bool)?
    @ObservationIgnored var userPromptsCacheValue: [RichMessage] = []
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

    var sessionRuntimeName: String? {
        guard let colon = sessionKey.firstIndex(of: ":") else { return nil }
        let rt = String(sessionKey[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rt.isEmpty ? nil : rt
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
}
