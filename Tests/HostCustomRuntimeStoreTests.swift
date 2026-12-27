import Foundation
@testable import Corral
import XCTest

@MainActor
final class HostCustomRuntimeStoreTests: XCTestCase {
    private func makeClient(customRuntimes: Bool = true) -> RemoteClient {
        let client = RemoteClient(devicePrivateKey: Data(repeating: 9, count: 32))
        if customRuntimes {
            var caps = HostCapabilities.empty
            caps.customRuntimes = true
            client.hostCapabilities = caps
        }
        return client
    }

    private func listJSON(customID: String, baseID: String) -> Data {
        let json = """
        {
          "custom_runtimes": [
            {
              "id": "\(customID)",
              "name": "\(customID)",
              "base_runtime": "\(baseID)",
              "model": "gpt-5",
              "extra_args": [],
              "enabled": true
            }
          ],
          "base_runtimes": [
            {
              "id": "\(baseID)",
              "label": "\(baseID)",
              "installed": true
            }
          ]
        }
        """
        return Data(json.utf8)
    }

    private func mutationJSON(customID: String, baseID: String) -> Data {
        let json = """
        {
          "custom_runtimes": [
            {
              "id": "\(customID)",
              "name": "\(customID)",
              "base_runtime": "\(baseID)",
              "model": "gpt-5",
              "extra_args": [],
              "enabled": true
            }
          ]
        }
        """
        return Data(json.utf8)
    }

    func testHostSwitchUnblocksRefreshAndIgnoresStaleResponse() async {
        let clientA = makeClient()
        let clientB = makeClient()
        defer {
            clientA.disconnect()
            clientB.disconnect()
        }

        var continuationA: CheckedContinuation<Data, Error>?
        var startedA = false

        let store = HostCustomRuntimeStore { client, method, _ in
            XCTAssertEqual(method, WireProtocol.mCustomRuntimesList)
            let data: Data
            if client === clientA {
                startedA = true
                data = try await withCheckedThrowingContinuation { cont in
                    continuationA = cont
                }
            } else {
                data = self.listJSON(customID: "host-b-rt", baseID: "codex")
            }
            return try JSONSerialization.jsonObject(with: data)
        }

        store.attach(client: clientA, hostID: "host-a")
        let taskA = Task { await store.refresh() }

        while !startedA || continuationA == nil {
            await Task.yield()
        }
        XCTAssertTrue(store.isRefreshing)

        // Switch to host B while host A's refresh RPC is still in flight.
        store.attach(client: clientB, hostID: "host-b")
        XCTAssertFalse(store.isRefreshing, "Switching hosts must reset isRefreshing")
        XCTAssertEqual(store.state, .loading)

        await store.refresh()
        XCTAssertEqual(store.state, .loaded)
        XCTAssertEqual(store.customRuntimes.map(\.id), ["host-b-rt"])
        XCTAssertEqual(store.baseRuntimes.map(\.id), ["codex"])

        // Deliver host A's delayed response; host B's state must not be overwritten.
        continuationA?.resume(returning: listJSON(customID: "host-a-stale", baseID: "claude"))
        await taskA.value

        XCTAssertEqual(store.state, .loaded)
        XCTAssertEqual(store.customRuntimes.map(\.id), ["host-b-rt"])
        XCTAssertEqual(store.baseRuntimes.map(\.id), ["codex"])
        XCTAssertFalse(store.isRefreshing)
    }

    func testHostSwitchDropsStaleLoadModelsResponse() async {
        let clientA = makeClient()
        let clientB = makeClient()
        defer {
            clientA.disconnect()
            clientB.disconnect()
        }

        var continuationA: CheckedContinuation<Data, Error>?
        var startedA = false

        let store = HostCustomRuntimeStore { client, method, _ in
            XCTAssertEqual(method, WireProtocol.mRuntimeModels)
            let data: Data
            if client === clientA {
                startedA = true
                data = try await withCheckedThrowingContinuation { cont in
                    continuationA = cont
                }
            } else {
                data = Data(#"{"models":[]}"#.utf8)
            }
            return try JSONSerialization.jsonObject(with: data)
        }

        store.attach(client: clientA, hostID: "host-a")
        let taskA = Task { await store.loadModels(for: "codex") }

        while !startedA || continuationA == nil {
            await Task.yield()
        }

        store.attach(client: clientB, hostID: "host-b")

        continuationA?.resume(returning: Data(#"{"models":[{"id":"stale-model","label":"Stale Model"}]}"#.utf8))
        let staleResult = await taskA.value

        XCTAssertTrue(staleResult.isEmpty)
        XCTAssertNil(store.modelsByRuntime["codex"])
    }

    func testHostSwitchUnblocksMutationsAndIgnoresStaleSaveOrRemove() async {
        let clientA = makeClient()
        let clientB = makeClient()
        defer {
            clientA.disconnect()
            clientB.disconnect()
        }

        var continuationA: CheckedContinuation<Data, Error>?
        var startedA = false

        let store = HostCustomRuntimeStore { client, _, _ in
            let data: Data
            if client === clientA {
                startedA = true
                data = try await withCheckedThrowingContinuation { cont in
                    continuationA = cont
                }
            } else {
                data = self.mutationJSON(customID: "host-b-saved", baseID: "codex")
            }
            return try JSONSerialization.jsonObject(with: data)
        }

        store.attach(client: clientA, hostID: "host-a")
        let itemA = CustomRuntimeItem(
            id: "host-a-item",
            name: "Host A",
            baseRuntime: "claude",
            model: "claude-sonnet",
            effort: nil,
            extraArgs: [],
            enabled: true
        )
        let saveTaskA = Task { await store.save(itemA) }

        while !startedA || continuationA == nil {
            await Task.yield()
        }
        XCTAssertTrue(store.isMutating)

        store.attach(client: clientB, hostID: "host-b")
        XCTAssertFalse(store.isMutating, "Switching hosts must reset isMutating")

        let itemB = CustomRuntimeItem(
            id: "host-b-saved",
            name: "Host B",
            baseRuntime: "codex",
            model: "gpt-5",
            effort: nil,
            extraArgs: [],
            enabled: true
        )
        let errB = await store.save(itemB)
        XCTAssertNil(errB)
        XCTAssertEqual(store.customRuntimes.map(\.id), ["host-b-saved"])

        // Delayed failure from host A must not pollute host B's state or actionError.
        continuationA?.resume(throwing: RemoteCallError(code: "INTERNAL", message: "stale host A error", hint: ""))
        let errA = await saveTaskA.value
        XCTAssertNil(errA)
        XCTAssertEqual(store.customRuntimes.map(\.id), ["host-b-saved"])
        XCTAssertNil(store.actionError)
        XCTAssertFalse(store.isMutating)
    }
}
