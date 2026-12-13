import Darwin
import Foundation
import Network
import Observation
import os

/// Discovers Corral hosts on the local network (LAN & VPN) via:
/// 1. Bonjour (`_corral._tcp`) using `NWBrowser` (with `-65570` permission denial detection)
/// 2. Bounded active IPv4 `/24` subnet + RFC1918 VPN scan on port `8737` + `GET /v2/discovery`
/// 3. `NWPathMonitor` automatic re-scan on Wi-Fi / VPN changes
@MainActor
@Observable
final class NearbyHostDiscovery {
    enum Source: String, Sendable, Equatable {
        case bonjour
        case lanScan
        case vpnScan
    }

    struct DiscoveredEndpoint: Identifiable, Sendable, Equatable {
        var id: String { hostID }
        let hostID: String
        let hostName: String
        let publicKeyHex: String
        let relayURL: String?
        let localPort: Int
        var addresses: [String]
        var source: Source

        var preferredAddress: String {
            addresses.first ?? ""
        }

        func makePairingPayload(pairingCode: String) throws -> PairingPayload {
            let trimmedCode = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCode.isEmpty else {
                throw PairingParseError.missingField("c")
            }
            let keyData = try PairingPayload.decodePublicKey(publicKeyHex)
            let derived = try RemoteCryptoKeys.routingID(fromX25519: keyData)
            guard derived == hostID else {
                throw PairingParseError.hostIDMismatch
            }
            return PairingPayload(
                version: "2",
                hostID: hostID,
                hostName: hostName,
                hostPublicKey: keyData,
                pairingCode: trimmedCode,
                relayURL: (relayURL?.isEmpty == false) ? relayURL : nil,
                localHints: addresses
            )
        }
    }

    private(set) var hosts: [DiscoveredEndpoint] = []
    private(set) var isScanning = false
    private(set) var isLocalNetworkDenied = false
    private(set) var hasCompletedInitialScan = false

    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var waitingForPermission = false
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastPathFingerprint: String?
    @ObservationIgnored private var subnetScanTask: Task<Void, Never>?
    @ObservationIgnored private var subnetScanGeneration: UInt64 = 0
    @ObservationIgnored private var bonjourProbeTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var services: [String: DiscoveredEndpoint] = [:]
    @ObservationIgnored private var scanned: [DiscoveredEndpoint] = []
    @ObservationIgnored private var rescanTask: Task<Void, Never>?
    @ObservationIgnored private var browserGeneration: UInt64 = 0
    @ObservationIgnored private var permissionDeniedDelayTask: Task<Void, Never>?
    @ObservationIgnored private let monitorQueue = DispatchQueue(label: "com.caozc.corral.nearby.monitor", qos: .utility)

    static let defaultPort: UInt16 = 8737

    private nonisolated static let discoverySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 1.2
        config.timeoutIntervalForResource = 2.0
        #if os(iOS)
        config.connectionProxyDictionary = [:]
        #endif
        return URLSession(configuration: config)
    }()

    func start() {
        guard !isRunning else { return }
        isRunning = true
        startBonjourBrowser()
        startPathMonitor()
        triggerSubnetScan(force: false)
        rescanTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                guard let self, self.isRunning else { return }
                self.triggerSubnetScan(force: false)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        rescanTask?.cancel()
        rescanTask = nil
        browserGeneration &+= 1
        lastPathFingerprint = nil
        services.removeAll()
        replaceScan([])
        hasCompletedInitialScan = false
        waitingForPermission = false
        permissionDeniedDelayTask?.cancel()
        permissionDeniedDelayTask = nil
        browser?.cancel()
        browser = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        subnetScanGeneration &+= 1
        subnetScanTask?.cancel()
        subnetScanTask = nil
        for task in bonjourProbeTasks.values { task.cancel() }
        bonjourProbeTasks.removeAll()
        isScanning = false
    }

    func refresh() async {
        guard isRunning else {
            start()
            await subnetScanTask?.value
            return
        }
        restartBonjourBrowser()
        triggerSubnetScan(force: true)
        await subnetScanTask?.value
    }

    func refreshIfNeededForForeground() {
        guard isRunning else { return }
        guard isLocalNetworkDenied || waitingForPermission || hosts.isEmpty else { return }
        restartBonjourBrowser()
        triggerSubnetScan(force: true)
    }

    // MARK: - Bonjour (`_corral._tcp`)

    private func startBonjourBrowser() {
        permissionDeniedDelayTask?.cancel()
        permissionDeniedDelayTask = nil
        browser?.cancel()
        browserGeneration &+= 1
        let generation = browserGeneration
        for task in bonjourProbeTasks.values { task.cancel() }
        bonjourProbeTasks.removeAll()
        services.removeAll()
        rebuildHosts()
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let newBrowser = NWBrowser(for: .bonjour(type: "_corral._tcp", domain: nil), using: parameters)
        newBrowser.browseResultsChangedHandler = { [weak self] _, changes in
            Task { @MainActor [weak self] in
                guard self?.browserGeneration == generation else { return }
                self?.handleBonjourChanges(changes)
            }
        }
        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard self?.browserGeneration == generation else { return }
                self?.handleBrowserState(state)
            }
        }
        newBrowser.start(queue: monitorQueue)
        browser = newBrowser
    }

    private func restartBonjourBrowser() {
        startBonjourBrowser()
    }

    private func handleBrowserState(_ state: NWBrowser.State) {
        guard isRunning else { return }
        switch state {
        case .ready:
            permissionDeniedDelayTask?.cancel()
            permissionDeniedDelayTask = nil
            let shouldRescan = waitingForPermission || isLocalNetworkDenied
            waitingForPermission = false
            isLocalNetworkDenied = false
            if shouldRescan {
                triggerSubnetScan(force: true)
            }
        case .waiting(let error):
            if Self.isLocalNetworkPolicyDenied(error) {
                waitingForPermission = true
                schedulePermissionDeniedFlag()
            }
        case .failed(let error):
            if Self.isLocalNetworkPolicyDenied(error) {
                permissionDeniedDelayTask?.cancel()
                permissionDeniedDelayTask = nil
                waitingForPermission = false
                isLocalNetworkDenied = true
            }
        default:
            break
        }
    }

    private static func isLocalNetworkPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error {
            return code == kDNSServiceErr_PolicyDenied
        }
        return false
    }

    private func schedulePermissionDeniedFlag() {
        guard permissionDeniedDelayTask == nil else { return }
        permissionDeniedDelayTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled, self.isRunning, self.waitingForPermission else { return }
            self.isLocalNetworkDenied = true
        }
    }

    private func handleBonjourChanges(_ changes: Set<NWBrowser.Result.Change>) {
        guard isRunning else { return }
        for change in changes {
            switch change {
            case .identical:
                continue
            case .added(let result), .changed(old: _, new: let result, flags: _):
                if case .changed(let old, _, _) = change {
                    removeService("\(old.endpoint)")
                }
                let key = "\(result.endpoint)"
                bonjourProbeTasks[key]?.cancel()
                bonjourProbeTasks[key] = Task { [weak self] in
                    guard let self else { return }
                    if let endpoint = await Self.resolveAndProbeBonjour(endpoint: result.endpoint) {
                        guard !Task.isCancelled else { return }
                        self.updateService(key, endpoint: endpoint)
                    }
                }
            case .removed(let result):
                let key = "\(result.endpoint)"
                removeService(key)
            @unknown default:
                break
            }
        }
    }

    // MARK: - Path Monitor & Active `/24` Scan

    private func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let fingerprint = Self.pathFingerprint(for: path)
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                if self.lastPathFingerprint == nil {
                    self.lastPathFingerprint = fingerprint
                    return
                }
                guard self.lastPathFingerprint != fingerprint else { return }
                self.lastPathFingerprint = fingerprint
                self.replaceScan([])
                self.restartBonjourBrowser()
                self.triggerSubnetScan(force: true)
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    private nonisolated static func pathFingerprint(for path: NWPath) -> String {
        let ifaceNames = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
        return "\(path.status):\(ifaceNames)"
    }

    private func triggerSubnetScan(force: Bool) {
        if !force, subnetScanTask != nil { return }
        subnetScanGeneration &+= 1
        let gen = subnetScanGeneration
        subnetScanTask?.cancel()
        isScanning = true
        subnetScanTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.subnetScanGeneration == gen {
                    self.isScanning = false
                    self.hasCompletedInitialScan = true
                    self.subnetScanTask = nil
                }
            }
            let discovered = await Self.scanLocalSubnets(port: Self.defaultPort)
            guard !Task.isCancelled, self.subnetScanGeneration == gen else { return }
            self.replaceScan(discovered)
        }
    }

    func replaceScan(_ items: [DiscoveredEndpoint]) {
        scanned = items
        rebuildHosts()
    }

    func updateService(_ key: String, endpoint: DiscoveredEndpoint) {
        services[key] = endpoint
        rebuildHosts()
    }

    func removeService(_ key: String) {
        bonjourProbeTasks.removeValue(forKey: key)?.cancel()
        services.removeValue(forKey: key)
        rebuildHosts()
    }

    private func rebuildHosts() {
        var observations: [String: DiscoveredEndpoint] = [:]
        for item in scanned + services.values {
            Self.merge(item, into: &observations)
        }
        hosts = observations.values.sorted {
            let order = $0.hostName.localizedCaseInsensitiveCompare($1.hostName)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.hostID < $1.hostID
        }
    }

    private static func merge(_ item: DiscoveredEndpoint, into observations: inout [String: DiscoveredEndpoint]) {
        if var existing = observations[item.hostID] {
            var mergedAddrs = existing.addresses
            for addr in item.addresses where !mergedAddrs.contains(addr) {
                mergedAddrs.append(addr)
            }
            existing = DiscoveredEndpoint(
                hostID: item.hostID,
                hostName: item.hostName.isEmpty ? existing.hostName : item.hostName,
                publicKeyHex: item.publicKeyHex,
                relayURL: item.relayURL ?? existing.relayURL,
                localPort: item.localPort,
                addresses: Self.sortAddresses(mergedAddrs),
                source: (existing.source == .bonjour || item.source == .bonjour) ? .bonjour : item.source
            )
            observations[item.hostID] = existing
        } else {
            var copy = item
            copy.addresses = Self.sortAddresses(item.addresses)
            observations[item.hostID] = copy
        }
    }

    private nonisolated static func sortAddresses(_ addresses: [String]) -> [String] {
        var seen = Set<String>()
        return addresses.filter { seen.insert($0).inserted }.sorted { lhs, rhs in
            let lLoop = lhs.hasPrefix("127.")
            let rLoop = rhs.hasPrefix("127.")
            if lLoop != rLoop { return !lLoop }
            return lhs < rhs
        }
    }

    // MARK: - Nonisolated Probing & Subnet Scan

    private nonisolated static func resolveAndProbeBonjour(endpoint: NWEndpoint) async -> DiscoveredEndpoint? {
        if let ipPort = await resolveEndpoint(endpoint, preferIPv4: true) {
            if let found = await probeDiscoveryHTTP(host: ipPort.host, port: ipPort.port, source: .bonjour) {
                return found
            }
        }
        if let ipPort = await resolveEndpoint(endpoint, preferIPv4: false) {
            return await probeDiscoveryHTTP(host: ipPort.host, port: ipPort.port, source: .bonjour)
        }
        return nil
    }

    private nonisolated static func resolveEndpoint(
        _ endpoint: NWEndpoint,
        preferIPv4: Bool
    ) async -> (host: String, port: UInt16)? {
        await withCheckedContinuation { continuation in
            let params = NWParameters.tcp
            if preferIPv4, let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ip.version = .v4
            }
            let connection = NWConnection(to: endpoint, using: params)
            let gate = OneShotGate<(host: String, port: UInt16)?>(continuation)
            let timeout = Task.detached {
                try? await Task.sleep(for: .seconds(2))
                connection.cancel()
                gate.resume(nil)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    timeout.cancel()
                    let resolved: (String, UInt16)? = {
                        guard let remote = connection.currentPath?.remoteEndpoint,
                              case let .hostPort(host, port) = remote
                        else { return nil }
                        let rawHost: String
                        switch host {
                        case .ipv4(let addr):
                            rawHost = addr.debugDescription.split(separator: "%").first.map(String.init) ?? addr.debugDescription
                        case .ipv6(let addr):
                            let cleaned = addr.debugDescription.split(separator: "%").first.map(String.init) ?? addr.debugDescription
                            // Skip link-local fe80:: for HTTP URL probing unless IPv4 failed, and bracket IPv6 literals.
                            if cleaned.lowercased().hasPrefix("fe80:") {
                                return nil
                            }
                            rawHost = "[\(cleaned)]"
                        case .name(let name, _):
                            rawHost = name
                        default:
                            return nil
                        }
                        return (rawHost, port.rawValue)
                    }()
                    connection.cancel()
                    gate.resume(resolved)
                case .failed, .cancelled:
                    timeout.cancel()
                    gate.resume(nil)
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue.global(qos: .utility))
        }
    }

    private nonisolated static func scanLocalSubnets(port: UInt16) async -> [DiscoveredEndpoint] {
        let targets = localSubnetTargets()
        guard !targets.isEmpty else { return [] }

        let openTargets = await probeTCPBatch(targets: targets, port: port, timeoutMs: 250)
        guard !openTargets.isEmpty, !Task.isCancelled else { return [] }

        var found: [DiscoveredEndpoint] = []
        await withTaskGroup(of: DiscoveredEndpoint?.self) { group in
            for target in openTargets {
                group.addTask {
                    await probeDiscoveryHTTP(host: target.ip, port: port, source: target.source)
                }
            }
            for await item in group {
                if let item { found.append(item) }
            }
        }
        return found
    }

    /// Runs blocking BSD `connect` + `poll` on a dedicated GCD queue rather than Swift's
    /// cooperative thread pool so 64 concurrent probes never starve `MainActor` or `NWBrowser`.
    private nonisolated static func probeTCPBatch(
        targets: [(ip: String, source: Source)],
        port: UInt16,
        timeoutMs: Int32
    ) async -> [(ip: String, source: Source)] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(
                label: "com.caozc.corral.nearby.tcpscan",
                qos: .utility,
                attributes: .concurrent
            )
            let group = DispatchGroup()
            let semaphore = DispatchSemaphore(value: 64)
            let openTargets = OSAllocatedUnfairLock<[(ip: String, source: Source)]>(initialState: [])

            DispatchQueue.global(qos: .utility).async {
                for target in targets {
                    semaphore.wait()
                    group.enter()
                    queue.async {
                        defer {
                            semaphore.signal()
                            group.leave()
                        }
                        if tcpProbe(host: target.ip, port: port, timeoutMs: timeoutMs) {
                            openTargets.withLock { $0.append(target) }
                        }
                    }
                }
                group.wait()
                continuation.resume(returning: openTargets.withLock { $0 })
            }
        }
    }

    private nonisolated static func isPrivateRFC1918(_ ip: UInt32) -> Bool {
        let a = (ip >> 24) & 0xFF
        let b = (ip >> 16) & 0xFF
        if a == 10 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        return false
    }

    private nonisolated static func localSubnetTargets() -> [(ip: String, source: Source)] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var seenSubnets = Set<String>()
        var targets: [(ip: String, source: Source)] = []
        var vpnInterfaceCount = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }

            let name = String(cString: current.pointee.ifa_name)
            let isVPN = name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || name.hasPrefix("zt")
            let isLAN = (name.hasPrefix("en") || name.hasPrefix("bridge")) && (flags & IFF_POINTOPOINT) == 0
            guard isLAN || isVPN else { continue }
            if isVPN && vpnInterfaceCount >= 3 { continue }

            var sin = sockaddr_in()
            memcpy(&sin, addr, MemoryLayout<sockaddr_in>.size)
            let ipVal = UInt32(bigEndian: sin.sin_addr.s_addr)
            // Only scan private RFC1918 ranges (automatically skips 198.18.0.0/15 proxy fake-IP,
            // 169.254.0.0/16 link-local, and 100.64.0.0/10 CGNAT).
            guard isPrivateRFC1918(ipVal) else { continue }

            if isVPN, let maskAddr = current.pointee.ifa_netmask, maskAddr.pointee.sa_family == sa_family_t(AF_INET) {
                var maskSin = sockaddr_in()
                memcpy(&maskSin, maskAddr, MemoryLayout<sockaddr_in>.size)
                let rawMask = UInt32(bigEndian: maskSin.sin_addr.s_addr)
                // Skip /30 TUN/DNS point-to-point placeholders (e.g. 172.19.0.1/30).
                if rawMask == 0xFFFF_FFFC { continue }
            }

            let a = (ipVal >> 24) & 0xFF
            let b = (ipVal >> 16) & 0xFF
            let c = (ipVal >> 8) & 0xFF
            let selfD = ipVal & 0xFF

            let prefix = "\(a).\(b).\(c)"
            guard seenSubnets.insert(prefix).inserted else { continue }
            if isVPN { vpnInterfaceCount += 1 }
            let source: Source = isVPN ? .vpnScan : .lanScan

            for d in UInt32(1)...UInt32(254) where d != selfD {
                targets.append(("\(prefix).\(d)", source))
            }
        }
        return targets
    }

    private nonisolated static func tcpProbe(host: String, port: UInt16, timeoutMs: Int32) -> Bool {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { Darwin.close(sock) }

        let flags = fcntl(sock, F_GETFL, 0)
        guard flags >= 0, fcntl(sock, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRes > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }

        var err: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(sock, SOL_SOCKET, SO_ERROR, &err, &errLen) == 0, err == 0 else { return false }
        return true
    }

    private nonisolated static func probeDiscoveryHTTP(
        host: String,
        port: UInt16,
        source: Source
    ) async -> DiscoveredEndpoint? {
        guard let url = URL(string: "http://\(host):\(port)/v2/discovery") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.2
        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(DiscoveryResponse.self, from: data)
            guard decoded.ok else { return nil }
            return DiscoveredEndpoint(
                hostID: decoded.hostID,
                hostName: decoded.hostName,
                publicKeyHex: decoded.publicKey,
                relayURL: decoded.relayURL.isEmpty ? nil : decoded.relayURL,
                localPort: decoded.localPort,
                addresses: ["\(host):\(port)"],
                source: source
            )
        } catch {
            return nil
        }
    }
}

private nonisolated struct DiscoveryResponse: Decodable {
    let ok: Bool
    let hostID: String
    let hostName: String
    let publicKey: String
    let relayURL: String
    let localPort: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case hostID = "host_id"
        case hostName = "host_name"
        case publicKey = "public_key"
        case relayURL = "relay_url"
        case localPort = "local_port"
    }
}

private nonisolated final class OneShotGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}
