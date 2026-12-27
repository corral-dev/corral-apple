import Foundation
import Observation

extension ConversationStore {
    func ensureEventSubscription(_ client: RemoteClient) {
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

    func discardedBySnapshotBoundary(_ event: RemoteEvent) -> Bool {
        guard let sequence = event.deliverySequence, let delivery = eventDelivery,
              sequence <= delivery.snapshotBoundarySequence,
              (event.data["kind"] as? String)?.lowercased() == "stream" else { return false }
        // The frame may predate capture, follow capture on an older host, or
        // belong to another incarnation of the same stream ID. Re-fetch.
        if !watchDriver.hasScheduledRetry { requestCatchUp(fullSnapshot: true) }
        return true
    }

    func waitForSnapshotApplication() async {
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

    func releaseSnapshotWaiters(for revision: Int? = nil) {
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

    func registerReadyHandler(_ client: RemoteClient) {
        guard readyHandlerID == nil else { return }
        readyHandlerID = client.addReadyHandler { [weak self] in
            self?.requestCatchUp()
        }
    }

    /// A gap lost events: the local resume cursor cannot be trusted, so the
    /// catch-up asks for the authoritative tail instead of "after newest".
    func requestCatchUp(fullSnapshot: Bool = false) {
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

    func repullAfterReconnect(fullSnapshot: Bool = false) async {
        guard let client, !hasStopped else { return }
        let revision = lifecycleRevision
        // 本地 AsyncStream 订阅在重连时保留；只需重新向服务端登记 watch。
        async let pendingRead: Void = flushPendingMarkRead()
        await pullSnapshot(client, resumeCursor: !fullSnapshot)
        await pendingRead
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await flushPendingModelSwitchIfNeeded()
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await reconcilePendingCommands(client)
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        persistTail()
    }

    func reconcilePendingCommands(_ client: RemoteClient) async {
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

    func pullSnapshot(_ client: RemoteClient, resumeCursor: Bool = false) async {
        guard !hasStopped else { return }
        let lifecycle = lifecycleRevision
        var forceFullOnRetry = false
        await watchDriver.run(
            isStillActive: { [weak self] in
                guard let self else { return false }
                return !self.hasStopped && self.lifecycleRevision == lifecycle
            },
            attempt: { [weak self] attempt in
                guard let self else { return }
                self.snapshotRevision &+= 1
                let requestRevision = self.snapshotRevision
                self.pendingSnapshotRevision = requestRevision
                defer { self.releaseSnapshotWaiters(for: requestRevision) }
                var closedStreamEpoch = false
                var params: [String: Any] = ["key": self.sessionKey]
                let effectiveResume = attempt == 0 ? resumeCursor : (resumeCursor && !forceFullOnRetry)
                if effectiveResume, self.forkMessages == nil {
                    params["after_seq"] = self.newestSequence
                    params["generation"] = self.generation
                }
                let stateRevision = self.attentionRevision
                let modelEvidenceRevision = self.modelStateRevision
                do {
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
                    await self.beforeSnapshotApplyForTesting?()
#endif
                    try Task.checkCancellation()
                    guard !self.hasStopped, self.lifecycleRevision == lifecycle,
                          requestRevision == self.snapshotRevision else { return }
                    if self.attentionRevision == stateRevision {
                        self.applyAuthoritativeHostState(
                            live: watch.live,
                            attention: watch.attention,
                            marker: watch.marker
                        )
                    }
                    let applied = self.applySnapshot(
                        watch,
                        updateStaleStreams: closedStreamEpoch,
                        modelEvidenceRevisionAtRequest: modelEvidenceRevision
                    )
                    if closedStreamEpoch && !applied {
                        forceFullOnRetry = true
                        throw RemoteClient.ConnectionError.invalidResponse
                    }
                    // Prompt fetching can take another round trip; events need only wait
                    // for the watch baseline, not for that unrelated request.
                    self.releaseSnapshotWaiters(for: requestRevision)
                    if self.isLoading {
                        self.isLoading = false
                    }
                    if self.loadError != nil {
                        self.loadError = nil
                    }
                    self.refreshSessionPrompts(client)
                    await self.loadPrompts()
                    guard !self.hasStopped, self.lifecycleRevision == lifecycle,
                          requestRevision == self.snapshotRevision, !Task.isCancelled else { return }
                    self.persistTail()
                } catch {
                    if closedStreamEpoch {
                        forceFullOnRetry = true
                    }
                    guard !self.hasStopped, self.lifecycleRevision == lifecycle,
                          requestRevision == self.snapshotRevision, !Task.isCancelled else {
                        throw CancellationError()
                    }
                    throw error
                }
            },
            onFailure: { [weak self] error, kind in
                guard let self, !self.hasStopped, self.lifecycleRevision == lifecycle else { return }
                switch kind {
                case .retryable(_, willRetry: true):
                    // Keep cached content visible while DurableWatchDriver retries silently
                    // in the background; only empty views display a loading indicator.
                    if self.visibleMessages.isEmpty {
                        if self.loadError != nil {
                            self.loadError = nil
                        }
                        if !self.isLoading {
                            self.isLoading = true
                        }
                    }
                case .retryable(_, willRetry: false), .terminal:
                    if self.isLoading {
                        self.isLoading = false
                    }
                    if self.visibleMessages.isEmpty {
                        let message = error.localizedDescription
                        if self.loadError != message {
                            self.loadError = message
                        }
                    }
                }
            }
        )
    }

    @discardableResult
    func applySnapshot(
        _ watch: SessionMessagesResponse,
        updateStaleStreams: Bool = false,
        modelEvidenceRevisionAtRequest: UInt64? = nil
    ) -> Bool {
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
            let hasEvidence = watch.hasModelField || watch.hasReasoningLevelField || watch.hasModelCatalogField
            let evidenceFresh = modelEvidenceRevisionAtRequest == nil
                || modelEvidenceRevisionAtRequest == modelStateRevision
            if hasEvidence, evidenceFresh {
                let incomingCatalog = watch.modelCatalog
                let catalogModel = normalizedModelValue(incomingCatalog?.currentModel)
                let catalogEffort = normalizedModelValue(incomingCatalog?.currentEffort)
                let nextObservedModel: String?
                if watch.hasModelField {
                    // An explicit watch model field is authoritative even when
                    // null; do not substitute a catalog selection from elsewhere.
                    nextObservedModel = normalizedModelValue(watch.model)
                } else if watch.hasModelCatalogField {
                    nextObservedModel = catalogModel
                } else {
                    nextObservedModel = observedSessionModel
                }
                let nextObservedEffort: String?
                if nextObservedModel == nil {
                    // Null/unknown model means no stale effort can survive.
                    nextObservedEffort = nil
                } else if let explicitEffort = watch.hasReasoningLevelField
                    ? normalizedModelValue(watch.reasoningLevel) : nil {
                    nextObservedEffort = explicitEffort
                } else if watch.hasModelCatalogField,
                          let catalogModel, catalogModel == nextObservedModel,
                          let catalogEffort {
                    // Catalog effort is only valid when it belongs to the same
                    // observed model as the explicit watch model.
                    nextObservedEffort = catalogEffort
                } else if watch.hasReasoningLevelField || watch.hasModelCatalogField
                            || nextObservedModel != observedSessionModel {
                    nextObservedEffort = nil
                } else {
                    nextObservedEffort = observedSessionReasoningLevel
                }
                if !shouldIgnoreStalePostSwitchObservation(
                    model: nextObservedModel,
                    effort: nextObservedEffort
                ) {
                    if observedSessionModel != nextObservedModel { observedSessionModel = nextObservedModel }
                    if observedSessionReasoningLevel != nextObservedEffort {
                        observedSessionReasoningLevel = nextObservedEffort
                    }
                    reconcileDeferredSelectionWithObserved()
                }
                modelStateRevision &+= 1
                if let incomingCatalog {
                    updateModelCatalogTemplate(incomingCatalog)
                }
                syncEffectiveModelSelection()
            }
            if canRefreshModelState, needsModelCatalogFetch || needsObservedModelRefresh {
                requestModelRefresh(force: false)
            }
            prefetchSkillsIfNeeded()
        }
        return true
    }

    func waitForActiveHistoryLoad() async {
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

    func releaseHistoryLoadWaiters() {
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

    func refreshSessionPrompts(_ client: RemoteClient) {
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

    func loadPrompts() async {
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

    func applyPrompts(_ newPrompts: [SessionPrompt]) {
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

    func extractOptionsFromMessages() {
        guard !hostPromptsLoaded else { return }
        applyPrompts(ConversationPromptPolicy.pendingPrompts(from: messages))
    }
}
