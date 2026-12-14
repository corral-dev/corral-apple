import XCTest
@testable import Corral

nonisolated final class P2PTransportTests: XCTestCase {
    func testPairingURLParsesOptionalP2PEndpointAndRelayHint() throws {
        let priv = RemoteCryptoKeys.generatePrivateKey()
        let pub = try RemoteCryptoKeys.publicKey(from: priv)
        let k = PairingPayload.encodePublicKeyBase64URL(pub)
        let endpointID = String(repeating: "a", count: 64)
        let urlString = "corral://pair?v=2&n=MacBook&k=\(k)&c=TESTCODE&l=192.0.2.5:8737&p=\(endpointID)&pr=https%3A%2F%2Faps1-1.relay.n0.iroh.link%2F"

        let parsed = try PairingPayload.parse(string: urlString)
        XCTAssertEqual(parsed.p2pEndpointID, endpointID)
        XCTAssertEqual(parsed.p2pRelayURL, "https://aps1-1.relay.n0.iroh.link/")

        let host = HostInfo(from: parsed)
        XCTAssertEqual(host.p2pEndpointID, endpointID)
        XCTAssertEqual(host.p2pRelayURL, "https://aps1-1.relay.n0.iroh.link/")

        let candidates = host.connectCandidates(includeLocal: true)
        XCTAssertEqual(candidates.count, 2)
        XCTAssertEqual(candidates[0].transport, .local)
        XCTAssertEqual(candidates[1].transport, .p2p)
        XCTAssertEqual(
            candidates[1].kind,
            .p2p(endpointID: endpointID, relayHint: "https://aps1-1.relay.n0.iroh.link/")
        )
    }

    func testLegacyPairingURLWithoutP2PStillParsesCleanly() throws {
        let priv = RemoteCryptoKeys.generatePrivateKey()
        let pub = try RemoteCryptoKeys.publicKey(from: priv)
        let k = PairingPayload.encodePublicKeyBase64URL(pub)
        let urlString = "corral://pair?v=2&n=MacBook&k=\(k)&c=TESTCODE&l=192.0.2.5:8737"

        let parsed = try PairingPayload.parse(string: urlString)
        XCTAssertNil(parsed.p2pEndpointID)
        XCTAssertNil(parsed.p2pRelayURL)
    }

    func testHelloResponseDecodesP2PMetadata() throws {
        let json = """
        {
          "protocol": 2,
          "paired": true,
          "p2p_enabled": true,
          "p2p_endpoint_id": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
          "p2p_relay_url": "https://iroh.example.com/"
        }
        """
        let decoded = try JSONDecoder().decode(HelloResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.p2pEnabled, true)
        XCTAssertEqual(
            decoded.p2pEndpointID,
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        )
        XCTAssertEqual(decoded.p2pRelayURL, "https://iroh.example.com/")
    }

    func testLocalUpgradePolicyAppliesToP2PAsWellAsRelay() {
        XCTAssertTrue(
            LocalUpgradePolicy.shouldAttemptPeriodicUpgrade(
                isControl: true,
                isUsable: true,
                activeTransport: .p2p,
                reconnectIncludeLocal: true,
                hasPendingUpgrade: false,
                lastAttemptAt: nil
            )
        )
        XCTAssertFalse(
            LocalUpgradePolicy.shouldAttemptPeriodicUpgrade(
                isControl: true,
                isUsable: true,
                activeTransport: .local,
                reconnectIncludeLocal: true,
                hasPendingUpgrade: false,
                lastAttemptAt: nil
            )
        )
    }
}
