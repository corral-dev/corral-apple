import Foundation
import XCTest
@testable import Corral

final class CorralDeepLinkTests: XCTestCase {
    private func makeHost(id: String, name: String) -> HostInfo {
        HostInfo(
            hostID: id,
            name: name,
            publicKeyHex: String(repeating: "0", count: 64),
            relayURL: nil,
            localHints: [],
            pairedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func makeSession(runtime: String, id: String) -> SessionSummary {
        SessionSummary(
            key: "\(runtime):\(id)",
            runtime: runtime,
            sessionID: id,
            corralID: CorralID.derive(runtime: runtime, sessionID: id),
            title: "Test \(id)"
        )
    }

    func testBuildAndParseStandardSessionLink() throws {
        let session = makeSession(runtime: "codex", id: "s1")
        let raw = CorralDeepLink.sessionURLString(for: session, hostID: "ABCDEF1234567890")
        XCTAssertEqual(raw, "corral://session/codex:nk5wt3ph?host=abcdef12")

        let url = try XCTUnwrap(URL(string: raw))
        let parsed = try CorralDeepLink.parse(url: url)
        XCTAssertEqual(
            parsed,
            .session(CorralDeepLink.SessionTarget(
                sessionRef: "codex:nk5wt3ph",
                hostHint: "abcdef12",
                preferredView: nil,
                openInSplit: false
            ))
        )
    }

    func testParseSupportsOptionsQueryKeyAndCoco() throws {
        let url1 = try XCTUnwrap(URL(string: "corral://session/claude:5kg6jhqf?view=terminal&mode=split"))
        XCTAssertEqual(
            try CorralDeepLink.parse(url: url1),
            .session(CorralDeepLink.SessionTarget(
                sessionRef: "claude:5kg6jhqf",
                hostHint: nil,
                preferredView: .terminal,
                openInSplit: true
            ))
        )

        let url2 = try XCTUnwrap(URL(string: "corral://session?key=codex:nk5wt3ph&h=11223344"))
        XCTAssertEqual(
            try CorralDeepLink.parse(url: url2),
            .session(CorralDeepLink.SessionTarget(
                sessionRef: "codex:nk5wt3ph",
                hostHint: "11223344",
                preferredView: nil,
                openInSplit: false
            ))
        )

        let cocoURL = try XCTUnwrap(URL(string: "corral://coco?host=11223344"))
        XCTAssertEqual(try CorralDeepLink.parse(url: cocoURL), .coco(hostHint: "11223344"))
    }

    func testShellSessionProducesEmptyLink() {
        let shell = SessionSummary(key: "shell:main", runtime: "shell", sessionID: "main")
        XCTAssertEqual(CorralDeepLink.sessionURLString(for: shell, hostID: "12345678"), "")
    }

    func testResolveHostByPrefixExactAndCacheFallback() {
        let hostA = makeHost(id: "aaaa11119999", name: "Mac Studio")
        let hostB = makeHost(id: "bbbb22229999", name: "MacBook Pro")
        let sessB = makeSession(runtime: "codex", id: "s1")

        // Explicit 8-char prefix
        XCTAssertEqual(
            CorralDeepLink.resolveHost(
                hostHint: "bbbb2222",
                sessionRef: "codex:nk5wt3ph",
                hosts: [hostA, hostB],
                selectedHostID: hostA.hostID,
                cachedSessionsForHost: { _ in [] }
            ),
            .resolved(hostB)
        )

        // Unknown host fails explicitly
        XCTAssertEqual(
            CorralDeepLink.resolveHost(
                hostHint: "deadbeef",
                sessionRef: "codex:nk5wt3ph",
                hosts: [hostA, hostB],
                selectedHostID: hostA.hostID,
                cachedSessionsForHost: { _ in [] }
            ),
            .hostNotFound("deadbeef")
        )

        // Omitted host finds unique cache hit on non-selected host
        XCTAssertEqual(
            CorralDeepLink.resolveHost(
                hostHint: nil,
                sessionRef: "codex:nk5wt3ph",
                hosts: [hostA, hostB],
                selectedHostID: hostA.hostID,
                cachedSessionsForHost: { hostID in hostID == hostB.hostID ? [sessB] : [] }
            ),
            .resolved(hostB)
        )

        // Ambiguous prefix fails explicitly
        let hostA2 = makeHost(id: "aaaa11118888", name: "Mac Mini")
        XCTAssertEqual(
            CorralDeepLink.resolveHost(
                hostHint: "aaaa1111",
                sessionRef: "codex:nk5wt3ph",
                hosts: [hostA, hostA2],
                selectedHostID: hostA.hostID,
                cachedSessionsForHost: { _ in [] }
            ),
            .ambiguousHost("aaaa1111")
        )
    }

    func testMatchesSessionByKeyAndCorralID() {
        let session = makeSession(runtime: "codex", id: "s1")
        XCTAssertTrue(CorralDeepLink.matchesSession(session, ref: "codex:s1"))
        XCTAssertTrue(CorralDeepLink.matchesSession(session, ref: "codex:nk5wt3ph"))
        XCTAssertFalse(CorralDeepLink.matchesSession(session, ref: "claude:nk5wt3ph"))
    }
}
