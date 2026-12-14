import XCTest
@testable import Corral

final class PushGatewayTests: XCTestCase {
    func testNormalizeGatewayURLRules() {
        XCTAssertEqual(
            PushGatewayConfig.normalizeGatewayURL("https://push.example.com/"),
            "https://push.example.com"
        )
        XCTAssertEqual(
            PushGatewayConfig.normalizeGatewayURL("http://127.0.0.1:8788/"),
            "http://127.0.0.1:8788"
        )
        XCTAssertNil(PushGatewayConfig.normalizeGatewayURL("http://push.example.com"))
        XCTAssertNil(PushGatewayConfig.normalizeGatewayURL("$(CORRAL_PUSH_GATEWAY_URL)"))
        XCTAssertNil(PushGatewayConfig.normalizeGatewayURL(""))
    }

    func testGrantCachingAndRefresh() async {
        let suiteName = "corral.test.pushgateway.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        actor Counter {
            var calls = 0
            func inc() -> Int {
                calls += 1
                return calls
            }
        }
        let counter = Counter()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        let client = PushGatewayClient(
            defaultsSuiteName: suiteName,
            transport: { req in
                let call = await counter.inc()
                XCTAssertEqual(req.httpMethod, "POST")
                XCTAssertEqual(req.url?.absoluteString, "https://push.example.com/v2/push/grant")
                XCTAssertEqual(req.value(forHTTPHeaderField: "X-Corral-Push-Register-Key"), "secret-reg")
                let exp = baseDate.timeIntervalSince1970 + 30 * 86_400
                let json = """
                {"ok":true,"grant":"v1.grant.\(call)","expires_at":\(exp),"bundle_id":"com.caozc.corral"}
                """
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(json.utf8), resp)
            },
            deviceCheckProvider: { "dc-tok-1" }
        )

        let config = PushGatewayConfig(baseURL: "https://push.example.com/", registerKey: "secret-reg")!
        let tokenHex = String(repeating: "ab", count: 32)

        // First call fetches from gateway.
        let first = await client.resolveGrant(
            config: config,
            tokenHex: tokenHex,
            env: "production",
            bundleID: "com.caozc.corral",
            now: baseDate
        )
        XCTAssertEqual(first?.grant, "v1.grant.1")
        XCTAssertEqual(first?.gatewayURL, "https://push.example.com")

        // Second call within 23 days hits cache (no extra network call).
        let second = await client.resolveGrant(
            config: config,
            tokenHex: tokenHex,
            env: "production",
            bundleID: "com.caozc.corral",
            now: baseDate.addingTimeInterval(5 * 86_400)
        )
        XCTAssertEqual(second?.grant, "v1.grant.1")
        let countAfterCache = await counter.calls
        XCTAssertEqual(countAfterCache, 1)

        // Call within 7-day refresh window triggers refresh.
        let refreshed = await client.resolveGrant(
            config: config,
            tokenHex: tokenHex,
            env: "production",
            bundleID: "com.caozc.corral",
            now: baseDate.addingTimeInterval(24 * 86_400)
        )
        XCTAssertEqual(refreshed?.grant, "v1.grant.2")
        let countAfterRefresh = await counter.calls
        XCTAssertEqual(countAfterRefresh, 2)
    }
}
