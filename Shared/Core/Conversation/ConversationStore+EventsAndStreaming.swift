import Foundation
import Observation

extension ConversationStore {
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
            case let .model(model, reasoningLevel, catalog):
                applyLiveModelEvent(model: model, reasoningLevel: reasoningLevel, catalog: catalog)
                return
            case let .stream(streamEvent):
                applyStreamEvent(streamEvent)
                noteActiveChatModelActivity()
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
                noteActiveChatModelActivity()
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
                requestModelRefresh(force: true)
                Task { @MainActor [weak self] in
                    await self?.flushPendingModelSwitchIfNeeded()
                }
            } else if !wasWorking, isAssistantWorking {
                noteActiveChatModelActivity()
            }
            return
        }
        if kind == "metadata" {
            applyMetadata(from: event.data)
            return
        }
        if kind == "model" {
            let model = event.data["model"] as? String
            let reasoning = event.data["reasoning_level"] as? String
            let catalog: SessionModelsResponse?
            if let rawCatalog = event.data["model_catalog"] as? [String: Any] {
                catalog = try? RemoteJSONDecoder.decode(SessionModelsResponse.self, from: rawCatalog)
            } else {
                catalog = nil
            }
            applyLiveModelEvent(model: model, reasoningLevel: reasoning, catalog: catalog)
            return
        }
        if kind == "stream" {
            if let parsed = WireStreamEvent(from: event.data) {
                applyStreamEvent(parsed)
                noteActiveChatModelActivity()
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
        noteActiveChatModelActivity()
        persistTail()
    }

    func applyMetadata(from data: [String: Any]) {
        // Host shape: kind=metadata, session=<key string>, revision, summary=<SessionSummary>.
        guard let summaryDict = data["summary"] as? [String: Any],
              let summary = try? RemoteJSONDecoder.decode(SessionSummary.self, from: summaryDict)
        else { return }
        applyMetadata(summary: summary, revision: SessionListStore.revision(from: data))
    }

    func applyMetadata(summary: SessionSummary, revision: UInt64?) {
        attentionRevision += 1
        let wasWorking = isAssistantWorking
        applyAuthoritativeAttention(summary.attention)
        if wasWorking, !isAssistantWorking {
            requestCatchUp()
            requestModelRefresh(force: true)
        } else if !wasWorking, isAssistantWorking {
            noteActiveChatModelActivity()
        }
        if summary.live != isLive {
            isLive = summary.live
        }
        onSessionMetadata?(summary, revision)
    }

    func merge(_ incoming: [RichMessage]) {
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

    var newestOfficialSeq: Int {
        messages.lazy.map(\.seq).filter { $0 > 0 }.max() ?? 0
    }

    var oldestOfficialSeq: Int {
        messages.lazy.map(\.seq).filter { $0 > 0 }.min() ?? 0
    }

    func allocateLocalSeq() -> Int {
        let seq = nextLocalSeq
        if nextLocalSeq > Int.min {
            nextLocalSeq -= 1
        }
        return seq
    }

    func restoreLocalSeqCursor() {
        let minLocal = messages.lazy.map(\.seq).filter { $0 < 0 }.min() ?? 0
        if minLocal < 0 {
            nextLocalSeq = minLocal - 1
        }
    }

    /// Applies a delivery state to the matching local bubble; returns whether
    /// any bubble matched.
    @discardableResult
    func updateLocalDelivery(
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

    func applyAttention(from data: [String: Any]) {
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

    func applyEcho(from data: [String: Any]) {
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
                && (ConversationMessageMerge.normalizedText(message.text) == trimmed
                    || ConversationMessageMerge.userEchoMatches(localText: trimmed, official: message))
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
        // The transcript may also normalize tabs/CRs, strip/rewrite upload paths, or clip at 40k chars.
        if messages.reversed().contains(where: { message in
            guard message.seq > 0, message.role.lowercased() == "user" else { return false }
            return ConversationMessageMerge.normalizedText(message.text) == trimmed
                || ConversationMessageMerge.userEchoMatches(localText: trimmed, official: message)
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

    func persistTail() {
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

    func requestToolDetails(_ client: RemoteClient, messageSeq: Int) async throws -> SessionToolDetailResponse {
        try await client.call(
            WireProtocol.mSessionToolDetail,
            params: ["key": sessionKey, "seq": messageSeq, "limit": 32],
            as: SessionToolDetailResponse.self
        )
    }

    func allocateStreamSeq(for streamID: String) -> Int {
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

    func clearStreamingDrafts() {
        streamSeqByID.removeAll(keepingCapacity: true)
        if !streamingDrafts.isEmpty {
            streamingDrafts = []
        }
    }

    func makeStreamingDrafts(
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

    func applyStreamEvent(_ event: WireStreamEvent) {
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

    func reconcileStreamingDrafts(with incoming: [RichMessage]) {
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

    func schedulePromptRefresh() {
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
