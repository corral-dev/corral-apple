import Foundation
import Testing
@testable import Corral

@MainActor
struct NearbyHostDiscoveryTests {
    private func endpoint(_ address: String, _ source: NearbyHostDiscovery.Source) -> NearbyHostDiscovery.DiscoveredEndpoint {
        .init(hostID: "host", hostName: "Mac", publicKeyHex: "key", relayURL: nil,
              localPort: 8737, addresses: [address], source: source)
    }

    @Test func removesOnlyExpiredAddresses() {
        let discovery = NearbyHostDiscovery()
        discovery.replaceScan([endpoint("lan", .lanScan), endpoint("vpn", .vpnScan)])
        discovery.updateService("one", endpoint: endpoint("lan", .bonjour))
        discovery.updateService("two", endpoint: endpoint("other", .bonjour))
        #expect(discovery.hosts.first?.addresses == ["lan", "other", "vpn"])
        discovery.replaceScan([])
        #expect(discovery.hosts.first?.addresses == ["lan", "other"])
        discovery.removeService("one")
        #expect(discovery.hosts.first?.addresses == ["other"])
        discovery.replaceScan([endpoint("new", .lanScan)])
        discovery.removeService("two")
        #expect(discovery.hosts.first?.addresses == ["new"])
        discovery.replaceScan([])
        #expect(discovery.hosts.isEmpty)
    }

    #if os(macOS)
    @Test func pairingOneHostPreservesOtherPendingHosts() throws {
        let name = "com.caozc.corral.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        typealias Migration = HostStore.DevicePairingMigration
        #expect(!Migration.requiresPairing("local", defaults: defaults))
        Migration.recordReplacement(hostIDs: ["local", "remote"], defaults: defaults)
        Migration.clear("local", defaults: defaults)
        #expect(!Migration.requiresPairing("local", defaults: defaults))
        #expect(Migration.requiresPairing("remote", defaults: defaults))
        Migration.clear("remote", defaults: defaults)
        #expect(!Migration.requiresPairing("remote", defaults: defaults))
    }
    #endif
}
