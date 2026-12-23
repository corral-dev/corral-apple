import Foundation

@MainActor extension RemoteClient {
    // MARK: - RPC

    /// Speculation stays on the attached data plane. Never open a connection,
    /// register a session watcher, or occupy the legacy control socket for it.
    func warmRecentConversationTail(_ sessions: [SessionSummary]) {
        guard isUsable, hasDataPlane, dataPlaneConfirmed else { return }
        conversationTailWarmup.offer(sessions) { [weak self] key, limit in
            guard let self, self.isUsable, self.hasDataPlane, self.dataPlaneConfirmed,
                  !self.pendingRequests.values.contains(where: { $0.method == WireProtocol.mSessionWatch }) else {
                throw ConnectionError.notConnected
            }
            return try await self.call(WireProtocol.mSessionMessages,
                                       params: ["key": key, "limit": limit], as: SessionMessagesResponse.self)
        }
    }

    @discardableResult
    func call(_ method: String, params: [String: Any] = [:]) async throws -> Any {
        let message = try await callRaw(method, params: params)
        if let ok = message["ok"] as? Bool, !ok {
            if let error = RemoteCallError(from: message) {
                throw error
            }
            throw ConnectionError.invalidResponse
        }
        return message["d"] ?? [:]
    }

    /// Typed responses decode off the main actor; callers already re-check their
    /// request revision after this `await`.
    func call<T: Decodable & Sendable>(
        _ method: String,
        params: [String: Any] = [:],
        as type: T.Type,
        onResponse: (() -> Void)? = nil
    ) async throws -> T {
        let box = try await callBox(method, params: params, onResponse: onResponse)
        if let rawData = box.rawData {
            if box.header?.ok == false {
                if let error = (try? JSONDecoder().decode(WireErrorEnvelope.self, from: rawData))?.callError {
                    throw error
                }
                throw ConnectionError.invalidResponse
            }
            return try await RemoteJSONDecoder.decodeEnvelopeDataOffMain(type, from: rawData)
        }
        let message = box.message
        if let ok = message["ok"] as? Bool, !ok {
            if let error = RemoteCallError(from: message) {
                throw error
            }
            throw ConnectionError.invalidResponse
        }
        return try await RemoteJSONDecoder.decodeOffMain(type, from: JSONValueBox(value: message["d"] ?? [:]))
    }

    func callRaw(
        _ method: String,
        params: [String: Any],
        plane: PlaneIO? = nil,
        timeout timeoutSeconds: TimeInterval = 20
    ) async throws -> [String: Any] {
        try await callBox(method, params: params, plane: plane, timeout: timeoutSeconds).message
    }

    private func callBox(
        _ method: String,
        params: [String: Any],
        plane: PlaneIO? = nil,
        timeout timeoutSeconds: TimeInterval = 20,
        onResponse: (() -> Void)? = nil
    ) async throws -> WireResponseBox {
        if state != .ready {
            try await waitForTransientReconnect()
        }
        let target: PlaneIO
        if let plane {
            target = plane
        } else {
            target = try preferredPlane(for: method)
        }
        nextRequestID += 1
        let requestID = nextRequestID
        let caps: [String: Any] = compressionEnabled ? [:] : [
            "compression": ["deflate"],
        ]
        let compress = method != WireProtocol.mHello && compressionEnabled
        let requestParams = WireProtocol.applyingTerminalTheme(
            terminalThemeProvider?(),
            to: params,
            method: method
        )
        var message = WireMessage.request(
            id: requestID,
            method: method,
            params: requestParams,
            caps: caps
        )
        message[WireProtocol.clientInstanceKey] = Self.clientInstanceID

        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        if let pending = self?.pendingRequests.removeValue(forKey: requestID) {
                            pending.continuation.resume(throwing: ConnectionError.timeout)
                        }
                    }
                }
                // 先登记再发送：低延迟响应可能在 `send` 返回前抵达，反过来会被收包循环丢弃。
                pendingRequests[requestID] = (continuation, timeout, ObjectIdentifier(target), method, onResponse)
                do {
                    // Encrypt + queue is one ordered step on the plane's single writer;
                    // never hand frames to the socket from separate tasks.
                    try target.enqueue(message, compress: compress) { [weak self] error in
                        Task { @MainActor in
                            guard let pending = self?.pendingRequests.removeValue(forKey: requestID) else { return }
                            pending.timeout.cancel()
                            pending.continuation.resume(throwing: error)
                        }
                    }
                } catch {
                    if error is PlaneIOError {
                        // The frame was never admitted: this plane is resetting, so
                        // report the honest transport state rather than delivery.
                        diagnose(.planeOverload, isControl: target === controlPlane, error: error)
                    }
                    if let pending = pendingRequests.removeValue(forKey: requestID) {
                        pending.timeout.cancel()
                        let failure = error is PlaneIOError
                            ? ConnectionError.notConnected
                            : error
                        pending.continuation.resume(throwing: failure)
                    }
                }
            }
        }, onCancel: {
            Task { [weak self] in
                await MainActor.run {
                    if let pending = self?.pendingRequests.removeValue(forKey: requestID) {
                        pending.timeout.cancel()
                        pending.continuation.resume(throwing: CancellationError())
                    }
                }
            }
        })
    }

    /// A request issued while an automatic reconnect is in flight waits briefly
    /// for it (see `TransientDropPolicy`) instead of failing at once.
    private func waitForTransientReconnect() async throws {
        let deadline = Date().addingTimeInterval(TransientDropPolicy.requestWait)
        while state != .ready {
            guard allowReconnect, state != .disconnected, Date() < deadline else {
                throw ConnectionError.notConnected
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func preferredPlane(for method: String) throws -> PlaneIO {
        if let dataPlane, dataPlaneConfirmed, WireProtocol.usesDataPlane(method) {
            return dataPlane
        }
        if let controlPlane {
            return controlPlane
        }
        throw ConnectionError.notConnected
    }

    func pair(code: String, name: String, platform: String = "ios") async throws -> [String: Any] {
        var params: [String: Any] = [
            "code": code,
            "name": name,
            "platform": platform,
        ]
        if let pqKey = devicePQPublicKeyBase64, !pqKey.isEmpty {
            params["pq_public_key"] = pqKey
        }
        let data = try await call(WireProtocol.mPair, params: params) as? [String: Any]
        return data ?? [:]
    }

    func hello(name: String) async throws -> HelloResponse {
        guard let source = controlPlane else { throw ConnectionError.notConnected }
        lastHelloName = name
        let raw = try await callRaw(
            WireProtocol.mHello,
            params: WireProtocol.controlHelloParams(name: name, pqPublicKeyBase64: devicePQPublicKeyBase64)
        )
        guard isCurrentPlane(source, isControl: true), !Task.isCancelled else { throw CancellationError() }
        if let ok = raw["ok"] as? Bool, !ok {
            if let error = RemoteCallError(from: raw) { throw error }
            throw ConnectionError.invalidResponse
        }
        let payload = raw["d"] as? [String: Any] ?? [:]
        let hello = try RemoteJSONDecoder.decode(HelloResponse.self, from: payload)
        try applyHelloResponse(hello, payload: payload, source: source, name: name, prewarmedDataTask: nil)
        guard isCurrentPlane(source, isControl: true), !Task.isCancelled else { throw CancellationError() }
        return hello
    }

    func applyHelloResponse(
        _ hello: HelloResponse,
        payload: [String: Any],
        source: PlaneIO,
        name: String,
        prewarmedDataTask: Task<LaunchHandshakePrewarmer.AuthenticatedDataPlane, Error>?
    ) throws {
        try confirmControl(hello, source: source)
        var caps = hello.capabilities
        if !caps.commandReceipts, WireProtocol.supportsCommandReceipts(fromHelloPayload: payload) {
            caps.commandReceipts = true
        }
        if !caps.toolDetail, WireProtocol.supportsToolDetail(fromHelloPayload: payload) {
            caps.toolDetail = true
        }
        if !caps.chatStreaming, WireProtocol.supportsChatStreaming(fromHelloPayload: payload) {
            caps.chatStreaming = true
        }
        if !caps.quotas, WireProtocol.supportsQuotas(fromHelloPayload: payload) {
            caps.quotas = true
        }
        if !caps.pluginManagement, WireProtocol.supportsPluginManagement(fromHelloPayload: payload) {
            caps.pluginManagement = true
        }
        hostCapabilities = caps
        if let pqKey = hello.hostPQPublicKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pqKey.isEmpty,
           let hostID = reconnectHost?.hostID
        {
            HostStore.shared.rememberHostPQPublicKey(hostID: hostID, pqPublicKeyBase64: pqKey)
            if var updated = reconnectHost, (updated.pqPublicKeyBase64 ?? "").isEmpty {
                updated.pqPublicKeyBase64 = pqKey
                reconnectHost = updated
            }
        }
        if let runtimes = hello.runtimes {
            hostRuntimeCatalog = runtimes
        }
        supportsMediaImage = WireProtocol.supportsMediaImage(fromHelloPayload: payload)
        supportsMediaFile = WireProtocol.supportsMediaFile(fromHelloPayload: payload)
        supportsInputFile = WireProtocol.supportsInputFile(fromHelloPayload: payload)
        connectionGeneration &+= 1
        let bind = WireProtocol.dataBind(fromHelloPayload: payload)
        hostOffersDataPlane = WireProtocol.shouldAttachDataPlane(dataBind: bind)
        if !hasDataPlane, let prewarmedDataTask {
            dataAttachmentGeneration += 1
            let generation = dataAttachmentGeneration
            Task { @MainActor [weak self] in
                do {
                    let attached = try await prewarmedDataTask.value
                    guard let self, self.state == .ready,
                          self.isCurrentPlane(source, isControl: true),
                          self.allowReconnect,
                          self.dataAttachmentGeneration == generation,
                          !Task.isCancelled else {
                        attached.close()
                        return
                    }
                    self.adoptPrewarmedDataPlane(attached)
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, self.isCurrentPlane(source, isControl: true), !Task.isCancelled else { return }
                    self.lastDataPlaneError = error.localizedDescription
                    self.scheduleDataPlaneRebind()
                }
            }
        } else if !hasDataPlane, WireProtocol.shouldAttachDataPlane(dataBind: bind), let bind {
            // Attach data plane concurrently so control-plane RPCs (sessions.watch,
            // layout.watch, runtimes) start immediately without waiting on a second
            // WebSocket handshake. `preferredPlane` routes seamlessly over controlPlane
            // until `dataPlaneConfirmed` flips true.
            Task { @MainActor [weak self] in
                guard let self, self.isCurrentPlane(source, isControl: true), !Task.isCancelled else { return }
                do {
                    try await self.bindDataPlaneOnce(bind: bind, name: name)
                } catch is CancellationError {
                    return
                } catch {
                    guard self.isCurrentPlane(source, isControl: true), !Task.isCancelled else { return }
                    // 数据面失败时控制面继续可用；留下 hasDataPlane == false 并按退避重绑。
                    self.lastDataPlaneError = error.localizedDescription
                    self.scheduleDataPlaneRebind()
                }
            }
        }
    }

    func quotasSnapshot(refresh: Bool = false) async throws -> HostQuotaResponse {
        let payload = try await call(WireProtocol.mQuotasSnapshot, params: ["refresh": refresh])
        return try HostQuotaResponse.decode(from: payload)
    }

    func quotasWatch() async throws -> HostQuotaResponse {
        let payload = try await call(WireProtocol.mQuotasWatch, params: [:])
        return try HostQuotaResponse.decode(from: payload)
    }

    func quotasUnwatch() async throws {
        _ = try await call(WireProtocol.mQuotasUnwatch, params: [:])
    }

    func pluginsList() async throws -> HostPluginsSnapshot {
        let payload = try await call(WireProtocol.mPluginList, params: [:])
        return try HostPluginsSnapshot.decode(from: payload)
    }

    func pluginsWatch() async throws -> HostPluginsSnapshot {
        let payload = try await call(WireProtocol.mPluginWatch, params: [:])
        return try HostPluginsSnapshot.decode(from: payload)
    }

    func pluginsUnwatch() async throws {
        _ = try await call(WireProtocol.mPluginUnwatch, params: [:])
    }

    @discardableResult
    func pluginSetEnabled(name: String, enabled: Bool) async throws -> HostPluginsSnapshot? {
        let payload = try await call(
            WireProtocol.mPluginSetEnabled,
            params: ["name": name, "enabled": enabled]
        )
        if let dict = payload as? [String: Any], let snap = dict["snapshot"] {
            return try? HostPluginsSnapshot.decode(from: snap)
        }
        return nil
    }

    func pluginInstall(spec: String, version: String? = nil) async throws -> String? {
        var params: [String: Any] = ["spec": spec]
        if let version, !version.isEmpty {
            params["version"] = version
        }
        let payload = try await call(WireProtocol.mPluginInstall, params: params)
        return (payload as? [String: Any])?["op_id"] as? String
    }

    func pluginUpgrade(name: String? = nil, all: Bool = false) async throws -> String? {
        var params: [String: Any] = ["all": all]
        if let name, !name.isEmpty {
            params["name"] = name
        }
        let payload = try await call(WireProtocol.mPluginUpgrade, params: params)
        return (payload as? [String: Any])?["op_id"] as? String
    }

    @discardableResult
    func pluginRemove(name: String, purgeState: Bool = false) async throws -> HostPluginsSnapshot? {
        let payload = try await call(
            WireProtocol.mPluginRemove,
            params: ["name": name, "purge_state": purgeState]
        )
        if let dict = payload as? [String: Any], let snap = dict["snapshot"] {
            return try? HostPluginsSnapshot.decode(from: snap)
        }
        return nil
    }

    nonisolated struct PluginDoctorResult: Sendable, Equatable {
        let healthy: Bool
        let repaired: [String]
        let issues: [String]
    }

    func pluginDoctor(fix: Bool = false) async throws -> PluginDoctorResult {
        let payload = try await call(WireProtocol.mPluginDoctor, params: ["fix": fix])
        guard let dict = payload as? [String: Any] else {
            return PluginDoctorResult(healthy: true, repaired: [], issues: [])
        }
        let healthy = dict["healthy"] as? Bool ?? true
        let repaired = dict["repaired"] as? [String] ?? []
        var issues = dict["issues"] as? [String] ?? []
        if issues.isEmpty, let checks = dict["checks"] as? [[String: Any]] {
            for check in checks {
                let enabled = check["enabled"] as? Bool ?? true
                let ok = check["ok"] as? Bool ?? true
                guard enabled && !ok else { continue }
                let name = check["name"] as? String ?? "plugin"
                var parts: [String] = []
                if check["entrypoint_exists"] as? Bool == false {
                    parts.append("entrypoint missing")
                } else if check["entrypoint_executable"] as? Bool == false {
                    parts.append("entrypoint not executable")
                }
                if let deps = check["missing_dependencies"] as? [String], !deps.isEmpty {
                    parts.append("missing dependencies: \(deps.joined(separator: ", "))")
                }
                if parts.isEmpty { parts.append("unhealthy") }
                issues.append("\(name): \(parts.joined(separator: "; "))")
            }
        }
        return PluginDoctorResult(healthy: healthy, repaired: repaired, issues: issues)
    }
}
