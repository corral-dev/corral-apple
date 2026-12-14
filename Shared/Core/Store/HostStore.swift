import Foundation
import Observation
import os
import Security

/// 设备身份与已配对开发机持久化。
///
/// 长期私钥放 Keychain（32 字节 X25519），因为丢了这个就要重新配对；
/// 已配对开发机列表放 Application Support JSON，方便备份与调试。
@MainActor
@Observable
final class HostStore {
    #if os(macOS)
    enum DevicePairingMigration {
        private static let key = "corral.pendingDevicePairings"

        static func recordReplacement(hostIDs: [String], defaults: UserDefaults = .standard) {
            defaults.set(hostIDs, forKey: key)
        }

        static func requiresPairing(_ id: String, defaults: UserDefaults = .standard) -> Bool {
            defaults.stringArray(forKey: key)?.contains(id) == true
        }

        static func clear(_ id: String, defaults: UserDefaults = .standard) {
            guard let ids = defaults.stringArray(forKey: key), ids.contains(id) else { return }
            defaults.set(ids.filter { $0 != id }, forKey: key)
        }
    }
    #endif

    static let shared = HostStore()
    private nonisolated static let localHostIDKey = "corral.localHostID"

    /// Explicit host ID of the local daemon running on this Mac, independent of
    /// transient Wi-Fi/VPN IP addresses.
    nonisolated static var storedLocalHostID: String? {
        let raw = UserDefaults.standard.string(forKey: localHostIDKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    nonisolated static func setStoredLocalHostID(_ hostID: String?) {
        let trimmed = hostID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            UserDefaults.standard.set(trimmed, forKey: localHostIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: localHostIDKey)
        }
    }
    /// Tests use coverage directory: nil means the real Application Support path.
    static var directoryOverride: URL?
    /// File writes go here so pairing/rename never blocks the UI thread.
    private static let io = DispatchQueue(label: "com.caozc.corral.paired-hosts", qos: .utility)

    private(set) var hosts: [HostInfo] = []

    private let hostsFileName = "paired-hosts.json"

    /// Pre-decoded hosts loaded off-main before `HostStore.shared` initializes.
    private nonisolated static let preloadedHosts = OSAllocatedUnfairLock<[HostInfo]?>(initialState: nil)

    /// Read and decode `paired-hosts.json` on a background thread during early launch.
    nonisolated static func preloadFromDisk() -> [HostInfo] {
        if let existing = preloadedHosts.withLock({ $0 }) { return existing }
        guard let dir = AppStorageLocation.appDirectoryIfAvailable else { return [] }
        let url = dir.appendingPathComponent("paired-hosts.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = (try? decoder.decode([HostInfo].self, from: data)) ?? []
        preloadedHosts.withLock { $0 = decoded }
        return decoded
    }

    private init() {
        loadHosts()
    }

    // MARK: - 设备身份

    /// 读取或生成设备长期私钥。配对绑的是公钥，换一把就要重新扫二维码。
    func loadOrCreateDevicePrivateKey() throws -> Data {
        if let existing = try readKeychainPrivateKey() {
            return existing
        }
        let key = RemoteCryptoKeys.generatePrivateKey()
        try saveKeychainPrivateKey(key)
        #if os(macOS)
        DevicePairingMigration.recordReplacement(hostIDs: hosts.map(\.hostID))
        #endif
        return key
    }

    /// Load or generate persistent 32-byte FIPS 204 ML-DSA-65 seed for `corral/remote/v3` E2EE.
    func loadOrCreateDeviceMLDSA65Seed() throws -> Data {
        if let existing = try HostKeychain.readDeviceMLDSA65Seed() {
            return existing
        }
        var seed = Data(count: RemotePQCryptoConstants.mldsa65SeedLength)
        let status = seed.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, RemotePQCryptoConstants.mldsa65SeedLength, $0.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw HostKeychainError.keychainWriteFailed(status)
        }
        try HostKeychain.saveDeviceMLDSA65Seed(seed)
        return seed
    }

    /// Pin host's 1952-byte ML-DSA-65 public key once over an authenticated channel (fail-closed).
    func rememberHostPQPublicKey(hostID: String, pqPublicKeyBase64: String) {
        let trimmed = pqPublicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let decoded = Data(base64Encoded: trimmed),
              decoded.count == RemotePQCryptoConstants.mldsa65PublicKeyLength,
              let idx = hosts.firstIndex(where: { $0.hostID == hostID })
        else { return }
        if let existing = hosts[idx].pqPublicKeyBase64?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty
        {
            return
        }
        hosts[idx].pqPublicKeyBase64 = trimmed
        saveHosts()
    }

    func devicePublicKeyHex() throws -> String {
        let privateKey = try loadOrCreateDevicePrivateKey()
        let publicKey = try RemoteCryptoKeys.publicKey(from: privateKey)
        return publicKey.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 已配对开发机

    func host(for hostID: String) -> HostInfo? {
        hosts.first { $0.hostID == hostID }
    }

    func upsertHost(_ host: HostInfo, syncKeychain: Bool? = nil) {
        let previousPublicKey: String?
        if let index = hosts.firstIndex(where: { $0.hostID == host.hostID }) {
            previousPublicKey = hosts[index].publicKeyHex
            hosts[index] = host
        } else {
            previousPublicKey = nil
            hosts.append(host)
        }
        let shouldSyncKeychain = syncKeychain ?? (previousPublicKey != host.publicKeyHex)
        if shouldSyncKeychain, let keyData = host.publicKeyData {
            do {
                try HostKeychain.saveHostPublicKey(hostID: host.hostID, publicKey: keyData)
            } catch {
                // JSON must not claim paired while the NSE cannot decrypt:
                // surface it in diagnostics instead of silently diverging.
                debugTrace("host public key keychain save failed: \(error)")
            }
        }
        saveHosts()
    }

    func removeHost(hostID: String) {
        #if os(macOS)
        DevicePairingMigration.clear(hostID)
        #endif
        hosts.removeAll { $0.hostID == hostID }
        HostKeychain.removeHostPublicKey(hostID: hostID)
        ConversationTailCache.removeAll(hostID: hostID)
        PendingCommandStore.removeAll(hostID: hostID)
        try? PendingSessionCreationStore.removeAll(hostID: hostID)
        SessionListCache.removeAll(hostID: hostID)
        ComposerDraftStore.removeAll(hostID: hostID)
        HostQuotaCache.removeAll(hostID: hostID)
        HostPluginCache.removeAll(hostID: hostID)
        RecentSessionComboStore.removeAll(hostID: hostID)
        SessionDetailModeStore.shared.removeAll(hostID: hostID)
        saveHosts()
    }

    /// 测试夹具：把内存与落盘一起换成给定列表（只用于单测隔离）。
    func replaceAllForTesting(_ hosts: [HostInfo]) {
        self.hosts = hosts
        saveHosts()
    }

    func addFromPairing(_ payload: PairingPayload) {
        // 重扫已配对机器不得丢掉本地别名：先取旧别名再覆盖。
        let existing = host(for: payload.hostID)
        var fresh = HostInfo(from: payload)
        fresh.customName = existing?.customName
        upsertHost(fresh, syncKeychain: true)
        #if os(macOS)
        DevicePairingMigration.clear(payload.hostID)
        #endif
    }

    /// 设置/清除本机自定义别名。空串表示清除，回到开发机下发的默认名。
    /// 别名只存本机，不发给服务端；其它手机不受影响。
    func setCustomName(hostID: String, name: String?) {
        guard var stored = host(for: hostID) else { return }
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let next: String? = trimmed.isEmpty ? nil : String(trimmed.prefix(80))
        guard stored.customName != next else { return }
        stored.customName = next
        upsertHost(stored)
    }

    /// hello 带回开发机默认名：只在用户没设本地别名时跟随，避免覆盖用户改名。
    func applyHelloHostName(hostID: String, name: String?) {
        guard let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              var stored = host(for: hostID)
        else { return }
        let next = String(raw.prefix(80))
        guard stored.name != next else { return }
        // 已设本地别名的机器：默认名照样更新，但显示仍用别名。
        stored.name = next
        upsertHost(stored)
    }

    /// Replace stored LAN hints with a fresh hello/bonjour snapshot.
    func updateLocalHints(hostID: String, hints: [String]) {
        guard var stored = host(for: hostID) else { return }
        let updated = stored.applyingFreshLocalHints(hints)
        guard updated.localHints != stored.localHints else { return }
        stored = updated
        upsertHost(stored)
    }

    /// Remember which LAN endpoint just won — next cold start tries it first.
    func rememberLastLocalHint(hostID: String, hint: String) {
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var stored = host(for: hostID) else { return }
        if stored.lastLocalHint == trimmed { return }
        stored.lastLocalHint = trimmed
        if !stored.localHints.contains(trimmed) {
            stored.localHints = ([trimmed] + stored.localHints)
            if stored.localHints.count > 12 {
                stored.localHints = Array(stored.localHints.prefix(12))
            }
        }
        upsertHost(stored)
    }

    // MARK: - Keychain

    private func readKeychainPrivateKey() throws -> Data? {
        try HostKeychain.readDevicePrivateKey()
    }

    private func saveKeychainPrivateKey(_ key: Data) throws {
        guard key.count == 32 else { throw HostKeychainError.invalidKeyLength }
        try HostKeychain.saveDevicePrivateKey(key)
    }

    // MARK: - JSON 持久化

    private var hostsFileURL: URL {
        if let override = Self.directoryOverride {
            try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override.appendingPathComponent(hostsFileName)
        }
        let dir = AppStorageLocation.appDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(hostsFileName)
    }

    private func loadHosts() {
        if Self.directoryOverride == nil,
           let preloaded = Self.preloadedHosts.withLock({ value -> [HostInfo]? in
               defer { value = nil }
               return value
           }) {
            hosts = preloaded
            return
        }
        guard let data = try? Data(contentsOf: hostsFileURL) else {
            hosts = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        hosts = (try? decoder.decode([HostInfo].self, from: data)) ?? []
    }

    private func saveHosts() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(hosts) else { return }
        let url = hostsFileURL
        // Tests assert the file synchronously via directoryOverride; persist
        // those inline. Production writes go off the main thread.
        if Self.directoryOverride != nil {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else {
            // Encode on the caller (MainActor, tiny payload); write off-thread.
            HostStore.io.async {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }
}

/// 连接走的通路：局域网直连、P2P 打洞或公网中继。
nonisolated enum ConnectionTransport: String, Sendable, Equatable {
    case local
    case p2p
    case relay
}

/// 一条可尝试的连接候选（抢答用）。
nonisolated struct ConnectCandidate: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case direct(URL)
        case p2p(endpointID: String, relayHint: String?)
        case relay(baseURL: URL, hostID: String)
    }

    let kind: Kind

    var transport: ConnectionTransport {
        switch kind {
        case .direct: .local
        case .p2p: .p2p
        case .relay: .relay
        }
    }

    /// 局域网不可达时必须尽快失败，绝不能堵死 P2P / 中继抢答。
    /// 本机回环给 6 秒（扛住内存紧张/swap/worker 重启抖动）；局域网给 3 秒；P2P / 中继 8 秒。
    var timeout: TimeInterval {
        switch kind {
        case let .direct(url):
            if let host = url.host?.lowercased(),
               host == "127.0.0.1" || host == "::1" || host == "localhost" {
                return 6
            }
            return 3
        case .p2p:
            return 8
        case .relay:
            return 8
        }
    }

    var dedupKey: String? {
        switch kind {
        case .direct, .relay:
            return url?.absoluteString
        case let .p2p(endpointID, _):
            return "p2p:\(endpointID)"
        }
    }

    var url: URL? {
        switch kind {
        case let .direct(url):
            return url
        case .p2p:
            return nil
        case let .relay(baseURL, hostID):
            let base = baseURL.absoluteString.hasSuffix("/")
                ? String(baseURL.absoluteString.dropLast())
                : baseURL.absoluteString
            var components = URLComponents(string: "\(base)/v2/device")
            components?.queryItems = [URLQueryItem(name: "host", value: hostID)]
            return components?.url
        }
    }
}

nonisolated extension HostInfo {
    /// 构造 WebSocket 连接地址：优先局域网提示，否则走中继。
    func webSocketURL(preferLocal: Bool = true) -> URL? {
        connectCandidates(includeLocal: preferLocal).first?.url
    }

    /// All candidate addresses for a race.
    ///
    /// Order (fast LAN path): last successful local → fresh static/bonjour
    /// hints (capped) → relay. Dead DHCP leftovers must not pile up; Bonjour
    /// is optional and never blocks the race by itself.
    func connectCandidates(
        includeLocal: Bool = true,
        defaultRelay: String = "",
        bonjourHints: [String] = [],
        round: Int = 0
    ) -> [ConnectCandidate] {
        var result: [ConnectCandidate] = []
        var seen: Set<String> = []

        func append(_ candidate: ConnectCandidate) {
            guard let key = candidate.dedupKey else { return }
            guard seen.insert(key).inserted else { return }
            result.append(candidate)
        }

        func appendDirect(from raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let url: URL?
            if trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://") {
                url = URL(string: trimmed)
            } else {
                url = URL(string: "ws://\(trimmed)")
            }
            if let url {
                append(ConnectCandidate(kind: .direct(url)))
            }
        }

        if includeLocal {
            // A host on this very machine is always reachable over loopback, which
            // survives Wi-Fi address changes, VPN churn and interface sleep.
            let allHints = localHints + [lastLocalHint].compactMap { $0 }
            if let loopback = SameMachineHost.loopbackHint(for: allHints) {
                appendDirect(from: loopback)
            } else if HostStore.storedLocalHostID == hostID {
                let port = LocalHostRecoveryPolicy.extractPort(from: allHints)
                appendDirect(from: "127.0.0.1:\(port)")
            }
            let loopbacks = result
            result = []
            seen = []
            if let last = lastLocalHint { appendDirect(from: last) }
            for hint in localHints + bonjourHints { appendDirect(from: hint) }
            let all = result.filter { candidate in
                !loopbacks.contains { $0.url == candidate.url }
            }
            // Round-robin window over non-loopback hints: each rebind round steps
            // by one full window so every hint is tried across rounds.
            let windowSize = min(3, all.count)
            let start = all.isEmpty ? 0 : (max(round, 0) * windowSize) % all.count
            let window = (0..<windowSize).map { all[(start + $0) % all.count] }
            result = loopbacks + window
            seen = Set(result.compactMap(\.dedupKey))
        }

        if let ep = p2pEndpointID?.trimmingCharacters(in: .whitespacesAndNewlines), !ep.isEmpty {
            let hint = p2pRelayURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            append(ConnectCandidate(kind: .p2p(
                endpointID: ep,
                relayHint: (hint?.isEmpty == false) ? hint : nil
            )))
        }

        var relayStrings: [String] = []
        if let relayURL, !relayURL.isEmpty {
            relayStrings.append(relayURL)
        }
        if !defaultRelay.isEmpty {
            relayStrings.append(defaultRelay)
        }
        for relay in relayStrings {
            guard let base = URL(string: relay) else { continue }
            append(ConnectCandidate(kind: .relay(baseURL: base, hostID: hostID)))
        }
        return result
    }
}

/// Detects a paired host that runs on this machine (Mac client + local `corral remote`).
nonisolated enum SameMachineHost {
    /// `127.0.0.1:<port>` when one of `hints` is an address of this machine.
    static func loopbackHint(for hints: [String], ownAddresses: Set<String> = interfaceAddresses()) -> String? {
        guard !ownAddresses.isEmpty else { return nil }
        for hint in hints {
            guard let (host, port) = split(hint) else { continue }
            if host == "127.0.0.1" || host == "localhost" || ownAddresses.contains(host) {
                return "127.0.0.1:\(port)"
            }
        }
        return nil
    }

    /// `ip:port`, `ws://ip:port[/path]` → (ip, port). IPv6 hints are ignored.
    static func split(_ hint: String) -> (String, Int)? {
        var raw = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["ws://", "wss://"] where raw.hasPrefix(scheme) {
            raw.removeFirst(scheme.count)
        }
        if let slash = raw.firstIndex(of: "/") {
            raw = String(raw[..<slash])
        }
        let parts = raw.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]), port > 0 else { return nil }
        return (String(parts[0]), port)
    }

    /// IPv4 addresses of this machine's interfaces. Only the Mac can host Corral.
    static func interfaceAddresses() -> Set<String> {
        #if os(macOS)
        var result: Set<String> = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST
            )
            if status == 0 {
                result.insert(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
        }
        return result
        #else
        return []
        #endif
    }
}
