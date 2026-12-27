import Foundation
import Observation

extension ConversationStore {
    var activePendingModelSwitch: PendingModelSwitch? {
        modelPreferences.pendingSwitch(hostID: hostID, sessionKey: sessionKey)
    }

    func normalizedModelValue(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    var pendingModelSelection: (model: String?, effort: String?)? {
        if let pending = activePendingModelSwitch {
            return (normalizedModelValue(pending.model), normalizedModelValue(pending.effort))
        }
        if hasLocalPendingSwitch {
            return (normalizedModelValue(localPendingModel), normalizedModelValue(localPendingEffort))
        }
        return nil
    }

    var hasPendingModelSwitch: Bool { pendingModelSelection != nil }

    var canRefreshModelState: Bool {
#if DEBUG
        if modelsRequestForTesting != nil { return true }
#endif
        guard let client, client.state == .ready, supportsSessionModelSwitch else { return false }
        return true
    }

    var needsModelCatalogFetch: Bool {
        modelCatalogTemplate == nil
            || (modelCatalogTemplate?.canSwitchModel == true
                && (modelCatalogTemplate?.models.isEmpty ?? false))
    }

    var needsObservedModelRefresh: Bool {
        !hasPendingModelSwitch && observedSessionModel == nil
    }

    func cacheModelCatalogIfPopulated(_ catalog: SessionModelsResponse) {
        guard !catalog.models.isEmpty, let rt = sessionRuntimeName else { return }
        modelPreferences.saveCatalog(catalog.strippedSelection(), hostID: hostID, runtime: rt)
    }

    func projectModelCatalog() {
        guard let template = modelCatalogTemplate else {
            if modelCatalog != nil { modelCatalog = nil }
            if displayModelCatalog != nil { displayModelCatalog = nil }
            return
        }
        let observedModel = normalizedModelValue(observedSessionModel)
        let observedEfforts = observedModel.flatMap { template.matchingModel($0)?.efforts } ?? template.efforts
        let projected = SessionModelsResponse(
            currentModel: observedModel,
            currentEffort: normalizedModelValue(observedSessionReasoningLevel),
            canSwitchModel: template.canSwitchModel,
            canSwitchEffort: template.canSwitchEffort || observedEfforts.count > 1,
            requiresIdle: template.requiresIdle,
            models: template.models,
            efforts: observedEfforts
        )
        if projected != modelCatalog { modelCatalog = projected }

        let dispModel = normalizedModelValue(displaySessionModel)
        let dispEfforts = dispModel.flatMap { template.matchingModel($0)?.efforts } ?? template.efforts
        let projectedDisplay = SessionModelsResponse(
            currentModel: dispModel,
            currentEffort: normalizedModelValue(displaySessionReasoningLevel),
            canSwitchModel: template.canSwitchModel,
            canSwitchEffort: template.canSwitchEffort || dispEfforts.count > 1,
            requiresIdle: template.requiresIdle,
            models: template.models,
            efforts: dispEfforts
        )
        if projectedDisplay != displayModelCatalog { displayModelCatalog = projectedDisplay }
    }

    func clearDeferredModelSelection() {
        hasDeferredModelSwitch = false
        deferredModel = nil
        deferredEffort = nil
        deferredBaselineModel = nil
        deferredBaselineEffort = nil
    }

    /// Returns true when an incoming host observation merely echoes the pre-switch
    /// baseline (or transient `nil`) while a freshly confirmed `immediate` switch is
    /// still booting its replacement CLI. Clears automatically once the host confirms
    /// the target, switches externally to a third model/effort (e.g. via TUI), or
    /// the bounded grace window expires.
    func shouldIgnoreStalePostSwitchObservation(
        model incomingModel: String?,
        effort incomingEffort: String?
    ) -> Bool {
        guard let hold = recentModelSwitchHold else { return false }
        if Date() >= hold.expiresAt {
            recentModelSwitchHold = nil
            return false
        }
        if incomingModel == hold.targetModel && incomingEffort == hold.targetEffort {
            recentModelSwitchHold = nil
            return false
        }
        let isTransientNil = incomingModel == nil
        let echoesBaseline = incomingModel == hold.baselineModel && incomingEffort == hold.baselineEffort
        if isTransientNil || echoesBaseline {
            return true
        }
        // Host moved to a third model/effort (e.g. direct switch inside TUI): accept immediately.
        recentModelSwitchHold = nil
        return false
    }

    /// Reconciles any host-accepted deferred switch against newly observed host
    /// evidence: clears once observed matches the deferred target OR changes
    /// away from the pre-switch baseline (e.g. an external switch in TUI).
    func reconcileDeferredSelectionWithObserved() {
        guard hasDeferredModelSwitch else { return }
        let obsModel = normalizedModelValue(observedSessionModel)
        let obsEffort = normalizedModelValue(observedSessionReasoningLevel)
        let targetModel = normalizedModelValue(deferredModel)
        let targetEffort = normalizedModelValue(deferredEffort)
        let baseModel = normalizedModelValue(deferredBaselineModel)
        let baseEffort = normalizedModelValue(deferredBaselineEffort)

        let matchesTarget: Bool = {
            let modelMatches = targetModel == nil || obsModel == targetModel
            let effortMatches = targetEffort == nil || obsEffort == targetEffort
            return modelMatches && effortMatches && (targetModel != nil || targetEffort != nil)
        }()
        let changedExternally = obsModel != baseModel || obsEffort != baseEffort
        if matchesTarget || changedExternally {
            clearDeferredModelSelection()
        }
    }

    func updateModelCatalogTemplate(_ incoming: SessionModelsResponse) {
        let stripped = incoming.strippedSelection()
        let incomingIncomplete = stripped.canSwitchModel && stripped.models.isEmpty
        let existingPopulated = (modelCatalogTemplate?.models.count ?? 0) > 1
        if incomingIncomplete && existingPopulated { return }
        if modelCatalogTemplate != stripped {
            modelCatalogTemplate = stripped
            cacheModelCatalogIfPopulated(stripped)
        }
    }

    /// Synchronizes internal offline target (`sessionModel`/`sessionReasoningLevel`)
    /// and optimistic composer display (`displaySessionModel`/`displaySessionReasoningLevel`/
    /// `displayModelCatalog`), keeping `observedSessionModel` strictly host-observed.
    func syncEffectiveModelSelection() {
        var pendingModel: String?
        var pendingEffort: String?
        if let pending = pendingModelSelection {
            pendingModel = pending.model
            pendingEffort = pending.effort
        }
        let nextModel = pendingModel ?? observedSessionModel
        let nextEffort = pendingEffort ?? observedSessionReasoningLevel
        if sessionModel != nextModel { sessionModel = nextModel }
        if sessionReasoningLevel != nextEffort { sessionReasoningLevel = nextEffort }

        let nextDisplayModel: String?
        let nextDisplayEffort: String?
        if let pending = pendingModelSelection {
            nextDisplayModel = pending.model ?? observedSessionModel
            if let explicit = pending.effort {
                nextDisplayEffort = explicit
            } else if pending.model == nil || pending.model == observedSessionModel {
                nextDisplayEffort = observedSessionReasoningLevel
            } else {
                nextDisplayEffort = nil
            }
        } else if hasDeferredModelSwitch {
            nextDisplayModel = deferredModel ?? observedSessionModel
            if let explicit = deferredEffort {
                nextDisplayEffort = explicit
            } else if deferredModel == nil || deferredModel == observedSessionModel {
                nextDisplayEffort = observedSessionReasoningLevel
            } else {
                nextDisplayEffort = nil
            }
        } else {
            nextDisplayModel = observedSessionModel
            nextDisplayEffort = observedSessionReasoningLevel
        }
        if displaySessionModel != nextDisplayModel { displaySessionModel = nextDisplayModel }
        if displaySessionReasoningLevel != nextDisplayEffort {
            displaySessionReasoningLevel = nextDisplayEffort
        }
        projectModelCatalog()
    }

    func applyModelStateResponse(_ response: SessionModelsResponse) {
        let responseModel = normalizedModelValue(response.currentModel)
        let responseEffort = responseModel == nil ? nil : normalizedModelValue(response.currentEffort)
        // A successful keyed session.models reply is authoritative even when it
        // carries no selection, except when it echoes a stale pre-respawn baseline
        // immediately after an accepted `immediate` switch.
        if !shouldIgnoreStalePostSwitchObservation(model: responseModel, effort: responseEffort) {
            if observedSessionModel != responseModel { observedSessionModel = responseModel }
            if observedSessionReasoningLevel != responseEffort {
                observedSessionReasoningLevel = responseEffort
            }
            reconcileDeferredSelectionWithObserved()
        }
        modelStateRevision &+= 1
        updateModelCatalogTemplate(response)
        syncEffectiveModelSelection()
    }

    func applyLiveModelEvent(
        model rawModel: String?,
        reasoningLevel rawReasoning: String?,
        catalog: SessionModelsResponse?
    ) {
        let nextModel = normalizedModelValue(rawModel)
        let nextEffort = nextModel == nil ? nil : normalizedModelValue(rawReasoning)
        if !shouldIgnoreStalePostSwitchObservation(model: nextModel, effort: nextEffort) {
            if observedSessionModel != nextModel { observedSessionModel = nextModel }
            if observedSessionReasoningLevel != nextEffort {
                observedSessionReasoningLevel = nextEffort
            }
            reconcileDeferredSelectionWithObserved()
        }
        modelStateRevision &+= 1
        if let catalog {
            updateModelCatalogTemplate(catalog)
        }
        syncEffectiveModelSelection()
    }

    func hydrateCachedModelCatalogIfNeeded() {
        // Cache only reuses options/capabilities. Selection belongs to a session
        // and must come from its own watch/session.models/setModel evidence.
        if modelCatalogTemplate == nil, let rt = sessionRuntimeName,
           let cached = modelPreferences.loadCatalog(hostID: hostID, runtime: rt) {
            modelCatalogTemplate = cached.strippedSelection()
            cacheModelCatalogIfPopulated(cached)
        }
        syncEffectiveModelSelection()
    }

    func fetchModelStateFromHost() async -> SessionModelsResponse? {
        guard canRefreshModelState else { return nil }
        let requestRevision = modelStateRevision
        do {
            let response: SessionModelsResponse
#if DEBUG
            if let hook = modelsRequestForTesting {
                response = try await hook(["key": sessionKey])
            } else {
                guard let client, supportsSessionModelSwitch else { return nil }
                response = try await client.call(
                    WireProtocol.mSessionModels,
                    params: ["key": sessionKey],
                    as: SessionModelsResponse.self
                )
            }
#else
            guard let client, supportsSessionModelSwitch else { return nil }
            response = try await client.call(
                WireProtocol.mSessionModels,
                params: ["key": sessionKey],
                as: SessionModelsResponse.self
            )
#endif
            try Task.checkCancellation()
            guard !hasStopped else { return nil }
            // Stale response guard: newer watch evidence or a switch landed
            // after this request started; never let it overwrite that state.
            guard requestRevision == modelStateRevision else { return modelCatalog }
            applyModelStateResponse(response)
            return modelCatalog
        } catch {
            return nil
        }
    }

    func fetchModelCatalog() async -> SessionModelsResponse? {
        await fetchModelStateFromHost()
    }

    func requestModelRefresh(force: Bool = false) {
        guard canRefreshModelState else { return }
        if force { modelRefreshRequested = true }
        if modelRefreshTask != nil { return }
        if !force, !needsModelCatalogFetch, !needsObservedModelRefresh { return }
        modelRefreshTask = Task { @MainActor [weak self] in
            await self?.runModelRefreshLoop()
        }
    }

    func runModelRefreshLoop() async {
        var attempts = 0
        while !Task.isCancelled, !hasStopped {
            let forced = modelRefreshRequested
            modelRefreshRequested = false
            if !forced, !needsModelCatalogFetch, !needsObservedModelRefresh { break }
            _ = await fetchModelStateFromHost()
            attempts += 1
            guard !Task.isCancelled, !hasStopped else { break }
            if modelRefreshRequested { continue }
            if !needsModelCatalogFetch, !needsObservedModelRefresh { break }
            guard attempts < Self.maxModelRefreshAttempts else { break }
            let delay = Self.modelRefreshRetryDelays[min(attempts - 1, Self.modelRefreshRetryDelays.count - 1)]
            do { try await Task.sleep(for: delay) } catch { break }
        }
        modelRefreshTask = nil
        if modelRefreshRequested, !hasStopped, !Task.isCancelled {
            modelRefreshRequested = false
            requestModelRefresh(force: true)
        }
    }

    /// Bounded active-chat refresh for stream/message pushes that omit model
    /// fields, plus first-evidence convergence when selection is still unknown.
    func noteActiveChatModelActivity() {
        guard canRefreshModelState else { return }
        if needsModelCatalogFetch || needsObservedModelRefresh {
            requestModelRefresh(force: false)
            return
        }
        let now = Date()
        if let last = lastActiveChatModelRefreshAt, now.timeIntervalSince(last) < 3 { return }
        lastActiveChatModelRefreshAt = now
        requestModelRefresh(force: true)
    }

    /// Focus/TUI-return convergence: refresh even when a selection is known,
    /// because the runtime may have changed it outside Corral.
    func refreshModelState(force: Bool = true) {
        requestModelRefresh(force: force)
    }

    static func isPermanentModelSwitchRejection(_ error: Error) -> Bool {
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
        // Offline-first optimistic desired state: immediately display the user's
        // choice on frame 0 while executing the switch asynchronously in the
        // background; observedSessionModel remains strictly host-observed.
        let requestedModel = normalizedModelValue(model)
        let activeDisplayModel = displaySessionModel ?? sessionModel
        let activeDisplayEffort = displaySessionReasoningLevel ?? sessionReasoningLevel
        let nextModel = requestedModel ?? activeDisplayModel
        let nextEffort: String?
        if let explicitEffort = normalizedModelValue(effort) {
            nextEffort = explicitEffort
        } else if let requestedModel {
            if requestedModel == activeDisplayModel {
                nextEffort = activeDisplayEffort
            } else if requestedModel == observedSessionModel {
                nextEffort = observedSessionReasoningLevel
            } else {
                nextEffort = nil
            }
        } else {
            nextEffort = activeDisplayEffort
        }
        clearDeferredModelSelection()
        recentModelSwitchHold = nil
        let pending = modelPreferences.setPendingSwitch(
            hostID: hostID,
            sessionKey: sessionKey,
            model: nextModel,
            effort: nextEffort
        )
        if pending == nil {
            hasLocalPendingSwitch = true
            localPendingModel = nextModel
            localPendingEffort = nextEffort
        }
        syncEffectiveModelSelection()

        try await syncPendingModelSwitch(
            pending: pending,
            surfacePermanentErrors: true
        )
    }

    /// Silently converges any locally staged model/effort switch once the host
    /// connection is ready or the session transitions out of `working`.
    func flushPendingModelSwitchIfNeeded() async {
        guard let pending = activePendingModelSwitch else { return }
        if let rev = inFlightModelSwitchRevision, rev == pending.revision,
           let task = pendingModelSwitchTask {
            await task.value
            return
        }
        _ = try? await syncPendingModelSwitch(
            pending: pending,
            surfacePermanentErrors: false
        )
    }

    /// Single deduplicated barrier invoked before outgoing `input.text`,
    /// `input.image`, and `input.file` sends so prompts typed during an
    /// asynchronous switch transparently wait for the switch to complete and
    /// never trigger a duplicate `session.setModel` RPC.
    func ensurePendingModelSwitchSettled() async {
        for _ in 0..<4 {
            if let switchTask = pendingModelSwitchTask {
                await switchTask.value
            }
            if let pending = activePendingModelSwitch {
                if let rev = inFlightModelSwitchRevision, rev == pending.revision {
                    continue
                }
                _ = try? await syncPendingModelSwitch(
                    pending: pending,
                    surfacePermanentErrors: false
                )
                continue
            }
            if hasLocalPendingSwitch, !inFlightLocalSwitchActive {
                _ = try? await syncPendingModelSwitch(
                    pending: nil,
                    surfacePermanentErrors: false
                )
                continue
            }
            break
        }
    }

    func syncPendingModelSwitch(
        pending: PendingModelSwitch?,
        surfacePermanentErrors: Bool
    ) async throws {
        let targetModel = pending?.model ?? localPendingModel ?? sessionModel
        let targetEffort = pending?.effort ?? localPendingEffort ?? sessionReasoningLevel
        let targetRevision = pending?.revision

        if let targetRevision, inFlightModelSwitchRevision == targetRevision,
           let existingTask = pendingModelSwitchTask {
            await existingTask.value
            return
        }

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
        if let targetRevision {
            inFlightModelSwitchRevision = targetRevision
        } else {
            inFlightLocalSwitchActive = true
        }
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
        let barrierTask = Task<Void, Never> {
            _ = try? await switchResultTask.value
        }
        pendingModelSwitchTask = barrierTask
        defer {
            if let targetRevision, inFlightModelSwitchRevision == targetRevision {
                inFlightModelSwitchRevision = nil
            } else if targetRevision == nil {
                inFlightLocalSwitchActive = false
            }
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
                hasLocalPendingSwitch = false
                localPendingModel = nil
                localPendingEffort = nil
                let isDeferred = response.applied?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "deferred"
                let responseModel = normalizedModelValue(response.model)
                let responseEffort = normalizedModelValue(response.reasoningLevel)
                if isDeferred {
                    // Host accepted the desired target for idle convergence:
                    // keep displaying the user's chosen model/effort seamlessly
                    // while leaving observed host state unmutated until confirmed.
                    hasDeferredModelSwitch = true
                    deferredModel = responseModel ?? targetModel
                    deferredEffort = responseEffort ?? targetEffort
                    deferredBaselineModel = observedSessionModel
                    deferredBaselineEffort = observedSessionReasoningLevel
                    syncEffectiveModelSelection()
                } else {
                    // Never infer an observed model from the requested target.
                    // If the ok reply omits confirmed model evidence, retain prior
                    // observed values while keeping the optimistic display bridged
                    // until the forced keyed refresh resolves it.
                    if let responseModel {
                        clearDeferredModelSelection()
                        let previousObservedModel = observedSessionModel
                        let previousObservedEffort = observedSessionReasoningLevel
                        let modelChanged = responseModel != previousObservedModel
                        let confirmedEffort: String?
                        if let responseEffort {
                            confirmedEffort = responseEffort
                        } else if modelChanged {
                            // Never attribute the previous model's effort to a newly
                            // confirmed model without matching effort evidence.
                            confirmedEffort = nil
                        } else {
                            confirmedEffort = previousObservedEffort
                        }
                        if responseModel != previousObservedModel || confirmedEffort != previousObservedEffort {
                            recentModelSwitchHold = RecentModelSwitchHold(
                                baselineModel: previousObservedModel,
                                baselineEffort: previousObservedEffort,
                                targetModel: responseModel,
                                targetEffort: confirmedEffort,
                                expiresAt: Date().addingTimeInterval(Self.recentModelSwitchHoldDuration)
                            )
                        } else {
                            recentModelSwitchHold = nil
                        }
                        observedSessionModel = responseModel
                        observedSessionReasoningLevel = confirmedEffort
                    } else if targetModel != nil || targetEffort != nil {
                        recentModelSwitchHold = nil
                        hasDeferredModelSwitch = true
                        deferredModel = targetModel
                        deferredEffort = targetEffort
                        deferredBaselineModel = observedSessionModel
                        deferredBaselineEffort = observedSessionReasoningLevel
                    }
                    modelStateRevision &+= 1
                    syncEffectiveModelSelection()
                    requestModelRefresh(force: true)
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
                if isLatest {
                    hasLocalPendingSwitch = false
                    localPendingModel = nil
                    localPendingEffort = nil
                    clearDeferredModelSelection()
                    recentModelSwitchHold = nil
                    // Pending never mutated observed; keep any newer watch
                    // evidence that arrived during the request and derive the
                    // internal target from that latest observed state.
                    modelStateRevision &+= 1
                    syncEffectiveModelSelection()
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
            let loaded = await self.fetchSkills(query: "", limit: 500)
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
}
