import Foundation
import Observation

extension ConversationStore {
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
        watchDriver.cancel()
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
        async let pendingRead: Void = flushPendingMarkRead()
        await pullSnapshot(client, resumeCursor: shouldResumeWarmTail)
        await pendingRead
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await flushPendingModelSwitchIfNeeded()
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        await reconcilePendingCommands(client)
        guard lifecycleRevision == revision, !hasStopped, !Task.isCancelled else { return }
        if isLoading && !watchDriver.hasScheduledRetry {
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
        watchDriver.cancel()
        eventTask?.cancel()
        eventTask = nil
        eventDelivery = nil
        releaseSnapshotWaiters()
        clearStreamingDrafts()
        promptRefreshTask?.cancel()
        promptRefreshTask = nil
        modelRefreshTask?.cancel()
        modelRefreshTask = nil
        modelRefreshRequested = false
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
    func applyAuthoritativeAttention(_ value: AttentionKind, now: Date = Date()) {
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

    func applyAuthoritativeHostState(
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
    func inOutboundOrder(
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
    func waitForEarlierDeliveries(ownCommandIDs: [String]) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.outboundSettleTimeout)
        while !hasStopped, clock.now < deadline,
              hasConfirmingSend(now: Date(), ownCommandIDs: ownCommandIDs) {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    func hasConfirmingSend(now: Date, ownCommandIDs: [String]) -> Bool {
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

    func deliverText(_ text: String, submit: Bool, commandID: String?) async throws {
        await ensurePendingModelSwitchSettled()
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
        if startsTurn { noteActiveChatModelActivity() }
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

    func requestInputText(_ params: [String: Any], client: RemoteClient) async throws -> Any {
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

    static func isInputTransportFailure(_ error: Error) -> Bool {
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

    func deliverImage(base64: String, commandID: String?) async throws {
        await ensurePendingModelSwitchSettled()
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

    func deliverFile(filename: String, data: Data, commandID: String?) async throws {
        await ensurePendingModelSwitchSettled()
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

    func settleInputReceipt(payload: Any, commandID: String) throws {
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
        markReadRequestedGeneration &+= 1
        await flushPendingMarkRead()
    }

    func flushPendingMarkRead() async {
        guard !hasStopped, !markReadInFlight else { return }
        while !hasStopped, markReadConfirmedGeneration < markReadRequestedGeneration {
            let targetGeneration = markReadRequestedGeneration
            #if DEBUG
            let testHook = markReadRequestForTesting
            #else
            let testHook: (@MainActor (String) async throws -> Void)? = nil
            #endif
            if testHook == nil {
                guard let client, client.state == .ready else { return }
            }
            let key = sessionKey
            markReadInFlight = true
            do {
                if let testHook {
                    try await testHook(key)
                } else if let client {
                    _ = try await client.call(WireProtocol.mSessionMarkRead, params: ["key": key])
                } else {
                    markReadInFlight = false
                    return
                }
                markReadInFlight = false
                guard !hasStopped else { return }
                if key == sessionKey, markReadConfirmedGeneration < targetGeneration {
                    markReadConfirmedGeneration = targetGeneration
                }
            } catch {
                markReadInFlight = false
                return
            }
        }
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

    func ensureReceiptPolling() {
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
}
