import Foundation
@testable import Corral
import XCTest

@MainActor
final class FulltextSearchStoreTests: XCTestCase {
    private func makeClient() -> RemoteClient {
        RemoteClient(devicePrivateKey: Data(repeating: 7, count: 32))
    }

    private func makeResponse(key: String = "codex:abc") throws -> FulltextSearchResponse {
        let json = """
        {
          "query": "GPT 语",
          "total": 1,
          "offset": 0,
          "has_more": false,
          "matches": [
            {
              "key": "\(key)",
              "title": "Test session",
              "total_hits": 1,
              "lines": [
                { "role": "user", "text": "GPT 语音测试", "ts": 1700000000 }
              ]
            }
          ]
        }
        """
        return try JSONDecoder().decode(FulltextSearchResponse.self, from: Data(json.utf8))
    }

    func testSyncWhenNotReadyNeverSticksSpinner() {
        let store = FulltextSearchStore()
        let client = makeClient()
        defer { client.disconnect() }

        store.sync(
            query: "GPT 语",
            runtimes: ["claude", "codex"],
            client: client,
            ready: false,
            debounce: .milliseconds(50)
        ) { $0 === client }

        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.result)
    }

    func testSyncWithCachedResultPreservesMatchesAndDoesNotSpin() throws {
        let store = FulltextSearchStore()
        let client = makeClient()
        defer { client.disconnect() }
        let response = try makeResponse()

        store.seedResultForTesting(response, query: "GPT 语", runtimes: ["codex", "claude"], client: client)

        store.sync(
            query: "GPT 语",
            runtimes: ["claude", "codex"],
            client: client,
            ready: true,
            debounce: .milliseconds(50)
        ) { $0 === client }

        XCTAssertFalse(store.isSearching)
        XCTAssertEqual(store.result?.matches.map(\.key), ["codex:abc"])
    }

    func testPrepareWithEmptyRuntimesDoesNotWipeCachedResultOrStickSpinner() throws {
        let store = FulltextSearchStore()
        let client = makeClient()
        defer { client.disconnect() }
        let response = try makeResponse()

        store.seedResultForTesting(response, query: "GPT 语", runtimes: ["antigravity", "claude", "codex"], client: client)

        // Regression: previously calling prepare(query, client:) with default runtimes: []
        // failed normalizedRuntimes == resultRuntimes, wiped result to nil, and set isSearching = true forever.
        store.prepare("GPT 语", client: client)

        XCTAssertFalse(store.isSearching)
        XCTAssertEqual(store.result?.matches.map(\.key), ["codex:abc"])
    }

    func testCancelPendingStopsDebouncedSyncAndClearsSpinner() {
        let store = FulltextSearchStore()
        let client = makeClient()
        defer { client.disconnect() }

        store.sync(
            query: "GPT 语",
            runtimes: ["codex"],
            client: client,
            ready: true,
            debounce: .seconds(5)
        ) { $0 === client }

        XCTAssertTrue(store.isSearching)

        store.cancelPending()

        XCTAssertFalse(store.isSearching)
    }

    func testSyncWithEmptyQueryClearsResultAndSpinner() throws {
        let store = FulltextSearchStore()
        let client = makeClient()
        defer { client.disconnect() }
        let response = try makeResponse()

        store.seedResultForTesting(response, query: "GPT 语", runtimes: ["codex"], client: client)

        store.sync(
            query: "   ",
            runtimes: ["codex"],
            client: client,
            ready: true,
            debounce: .milliseconds(50)
        ) { $0 === client }

        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.result)
    }
}
