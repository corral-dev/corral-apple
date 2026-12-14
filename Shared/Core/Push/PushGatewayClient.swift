import Foundation
import OSLog
#if os(iOS)
import DeviceCheck
#endif

/// Configuration for the decoupled stateless HTTP Push Gateway.
///
/// Open-source builds leave `CorralPushGatewayURL` empty so no maintainer domain
/// is ever embedded in public source. Official / self-hosted builds inject the
/// gateway URL via build settings (`CORRAL_PUSH_GATEWAY_URL`).
nonisolated struct PushGatewayConfig: Sendable, Equatable {
    let baseURL: String
    let registerKey: String?

    init?(baseURL: String, registerKey: String? = nil) {
        guard let normalized = Self.normalizeGatewayURL(baseURL) else { return nil }
        self.baseURL = normalized
        if let key = registerKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty,
           !key.hasPrefix("$(") {
            self.registerKey = key
        } else {
            self.registerKey = nil
        }
    }

    static func fromBundle(_ bundle: Bundle = .main) -> PushGatewayConfig? {
        guard let rawURL = bundle.object(forInfoDictionaryKey: "CorralPushGatewayURL") as? String else {
            return nil
        }
        let rawKey = bundle.object(forInfoDictionaryKey: "CorralPushRegisterKey") as? String
        return PushGatewayConfig(baseURL: rawURL, registerKey: rawKey)
    }

    static func normalizeGatewayURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty, !trimmed.hasPrefix("$("), trimmed.count <= 256 else {
            return nil
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return nil
        }
        if scheme == "https" {
            return trimmed
        }
        if scheme == "http" && (host == "127.0.0.1" || host == "localhost" || host == "::1") {
            return trimmed
        }
        return nil
    }
}

/// Cached stateless HMAC push grant bound to one `(gatewayURL, token, env, bundleID)`.
nonisolated struct CachedPushGrant: Codable, Sendable, Equatable {
    let gatewayURL: String
    let token: String
    let env: String
    let bundleID: String
    let grant: String
    let expiresAt: TimeInterval

    func matches(gatewayURL: String, token: String, env: String, bundleID: String) -> Bool {
        self.gatewayURL == gatewayURL
            && self.token.lowercased() == token.lowercased()
            && self.env == env
            && (bundleID.isEmpty || self.bundleID == bundleID)
            && !self.grant.isEmpty
    }

    func needsRefresh(now: Date = Date(), refreshMargin: TimeInterval = 7 * 86_400) -> Bool {
        now.timeIntervalSince1970 + refreshMargin >= expiresAt
    }

    func isUnexpired(now: Date = Date()) -> Bool {
        now.timeIntervalSince1970 + 60 < expiresAt
    }
}

/// Requests and caches stateless HMAC push grants from `POST <gateway>/v2/push/grant`
/// so the host can deliver E2EE APNs notifications directly over HTTPS in pure P2P mode.
actor PushGatewayClient {
    static let shared = PushGatewayClient()

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    typealias DeviceCheckProvider = @Sendable () async -> String?

    private static let cacheKey = "corral.push.gateway.grant.v1"
    private let log = Logger(subsystem: "com.caozc.corral", category: "PushGateway")
    private let defaultsSuiteName: String?
    private let transport: Transport
    private let deviceCheckProvider: DeviceCheckProvider

    init(
        defaultsSuiteName: String? = nil,
        transport: @escaping Transport = { req in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 12
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            return try await session.data(for: req)
        },
        deviceCheckProvider: @escaping DeviceCheckProvider = PushGatewayClient.defaultDeviceCheckToken
    ) {
        self.defaultsSuiteName = defaultsSuiteName
        self.transport = transport
        self.deviceCheckProvider = deviceCheckProvider
    }

    private func resolvedDefaults() -> UserDefaults {
        if let suite = defaultsSuiteName, let custom = UserDefaults(suiteName: suite) {
            return custom
        }
        return .standard
    }

    func resolveGrant(
        config: PushGatewayConfig,
        tokenHex: String,
        env: String,
        bundleID: String,
        now: Date = Date()
    ) async -> CachedPushGrant? {
        let normalizedToken = tokenHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedEnv = env.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedToken.isEmpty, !normalizedEnv.isEmpty else { return nil }

        let cached = loadCachedGrant()
        if let cached,
           cached.matches(gatewayURL: config.baseURL, token: normalizedToken, env: normalizedEnv, bundleID: normalizedBundle),
           !cached.needsRefresh(now: now) {
            return cached
        }

        if let fresh = await fetchGrant(
            config: config,
            tokenHex: normalizedToken,
            env: normalizedEnv,
            bundleID: normalizedBundle
        ) {
            saveCachedGrant(fresh)
            return fresh
        }

        // Network offline or gateway transiently unavailable: keep using an
        // unexpired matching cached grant rather than clearing host delivery.
        if let cached,
           cached.matches(gatewayURL: config.baseURL, token: normalizedToken, env: normalizedEnv, bundleID: normalizedBundle),
           cached.isUnexpired(now: now) {
            return cached
        }
        return nil
    }

    private func fetchGrant(
        config: PushGatewayConfig,
        tokenHex: String,
        env: String,
        bundleID: String
    ) async -> CachedPushGrant? {
        guard let url = URL(string: "\(config.baseURL)/v2/push/grant") else { return nil }
        var body: [String: String] = [
            "token": tokenHex,
            "env": env,
        ]
        if !bundleID.isEmpty {
            body["bundle_id"] = bundleID
        }
        if let dcToken = await deviceCheckProvider(), !dcToken.isEmpty {
            body["device_check_token"] = dcToken
        }
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = config.registerKey {
            request.setValue(key, forHTTPHeaderField: "X-Corral-Push-Register-Key")
        }
        request.httpBody = encoded

        do {
            let (data, response) = try await transport(request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                log.warning("Push grant request failed with HTTP \(code)")
                return nil
            }
            nonisolated struct GrantResponse: Decodable {
                let ok: Bool
                let grant: String
                let expires_at: TimeInterval
                let bundle_id: String?
            }
            let decoded = try JSONDecoder().decode(GrantResponse.self, from: data)
            guard decoded.ok, !decoded.grant.isEmpty else { return nil }
            return CachedPushGrant(
                gatewayURL: config.baseURL,
                token: tokenHex,
                env: env,
                bundleID: decoded.bundle_id?.isEmpty == false ? decoded.bundle_id! : bundleID,
                grant: decoded.grant,
                expiresAt: decoded.expires_at
            )
        } catch {
            log.warning("Push grant fetch error: \(error.localizedDescription)")
            return nil
        }
    }

    private func loadCachedGrant() -> CachedPushGrant? {
        guard let data = resolvedDefaults().data(forKey: Self.cacheKey) else { return nil }
        return try? JSONDecoder().decode(CachedPushGrant.self, from: data)
    }

    private func saveCachedGrant(_ grant: CachedPushGrant) {
        guard let data = try? JSONEncoder().encode(grant) else { return }
        resolvedDefaults().set(data, forKey: Self.cacheKey)
    }

    private static func defaultDeviceCheckToken() async -> String? {
        #if os(iOS) && !targetEnvironment(simulator)
        guard DCDevice.current.isSupported else { return nil }
        return await withCheckedContinuation { continuation in
            DCDevice.current.generateToken { data, _ in
                continuation.resume(returning: data?.base64EncodedString())
            }
        }
        #else
        return nil
        #endif
    }
}
