import Foundation
import Observation
@testable import Corral
import XCTest

/// Xcode-only: drives the real `AppModel`, which requires the Apple runtime
/// (HostStore, UserDefaults, NWPathMonitor). Excluded from the portable manifest.
/// No network is performed; selection is in-memory only.
@MainActor
final class AppModelIdentityTests: XCTestCase {
    func testSelectingHostNeverRelabelsConnection() {
        let model = AppModel()
        XCTAssertNil(model.connectedHostID)
        let other = HostInfo(hostID: "host-b", name: "B", publicKeyHex: String(repeating: "0", count: 64))
        model.selectHost(other)
        XCTAssertNil(model.connectedHostID, "selecting must not relabel the connection")
        XCTAssertFalse(model.isConnected(to: other))
    }

#if DEBUG
    func testLegacyRelayOnlyPreferenceCannotDisableLocalReconnect() {
        let defaults = UserDefaults.standard
        let key = "corral.preferDirect"
        let saved = defaults.object(forKey: key)
        defaults.set(false, forKey: key)
        defer {
            if let saved {
                defaults.set(saved, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        let model = AppModel()
        let client = RemoteClient(devicePrivateKey: Data(repeating: 9, count: 32))
        defer { model.disconnect() }
        model.observeConnectionForTesting(client, hostID: "host-a")
        model.handleSceneBecameActive()
        XCTAssertTrue(client.reconnectIncludeLocal)
    }

    /// True regression for the relabel bug: the watcher must publish the host
    /// captured at observe time (A), even when the selection moved to B before
    /// the captured client turned ready. The old
    /// `connectedHostID = selectedHostID` line would publish B and fail here.
    func testWatcherKeepsCapturedHostWhenSelectionChanges() async throws {
        let model = AppModel()
        let client = RemoteClient(devicePrivateKey: Data(repeating: 9, count: 32))
        defer { client.disconnect() }
        model.observeConnectionForTesting(client, hostID: "host-a")

        // Selection moves to B while A's connection is still settling.
        model.selectHost(
            HostInfo(hostID: "host-b", name: "B", publicKeyHex: String(repeating: "1", count: 64))
        )

        // The captured client turns ready; the real watcher (200 ms cadence)
        // must publish A, never the current selection B.
        client.controlConfirmed = true
        client.setConnectionStateForTesting(.ready)
        let deadline = Date().addingTimeInterval(5)
        while model.connectedHostID == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.connectedHostID, "host-a")
    }

    func testSteadyReadyWatcherEmitsZeroObservationInvalidationsAndRespectsGrace() async throws {
        let model = AppModel()
        let client = RemoteClient(devicePrivateKey: Data(repeating: 1, count: 32))
        defer {
            model.disconnect()
            client.disconnect()
        }
        client.setConnectionStateForTesting(.ready)
        client.controlConfirmed = true
        client.activeTransport = .local
        model.observeConnectionForTesting(client, hostID: "host-steady")
        XCTAssertEqual(model.connectionState, .connected)

        let invalidations = ObservationCounter()
        withObservationTracking {
            _ = model.connectionState
            _ = model.activeTransport
            _ = model.connectedHostID
            _ = model.connectedAccess
            _ = model.connectedRuntimes
        } onChange: {
            invalidations.increment()
        }
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(invalidations.value, 0)

        client.setConnectionStateForTesting(.ready)
        client.controlConfirmed = true
        client.activeTransport = .local
        XCTAssertEqual(invalidations.value, 0)

        client.controlConfirmed = false
        client.setConnectionStateForTesting(.reconnecting)
        XCTAssertEqual(model.connectionState, .connected)
        try await Task.sleep(for: .seconds(TransientDropPolicy.presentationGrace + 0.15))
        XCTAssertEqual(model.connectionState, .reconnecting)
        XCTAssertGreaterThan(invalidations.value, 0)
    }

    func testSmartListFeedRewatchesOnInPlaceReconnectEventGapAndLifecycle() async throws {
        let model = AppModel()
        let client = RemoteClient(devicePrivateKey: Data(repeating: 4, count: 32))
        defer {
            model.disconnect()
            client.disconnect()
        }
        let host = HostInfo(hostID: "host-smart", name: "SmartHost", publicKeyHex: String(repeating: "2", count: 64))
        client.hostCapabilities.plugins["smartlist"] = RemotePluginCapability(
            version: "0.2.0",
            namespaces: ["smartlist."]
        )
        client.setConnectionStateForTesting(.ready)
        client.controlConfirmed = true
        client.activeTransport = .local
        model.observeConnectionForTesting(client, hostID: host.hostID)

        let tempCache = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-smartlist-feed-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }

        var watchCalls = 0
        let feed = HostSmartListFeed(
            host: host,
            watchRetryDelays: [],
            recheckInterval: .seconds(300),
            lifecycleDebounceInterval: 0,
            cacheDirectoryOverride: tempCache,
            watchRPC: { _ in
                watchCalls += 1
                return try Self.makeSmartSnapshot(revision: watchCalls)
            },
            unwatchRPC: { _ in }
        )
        defer { feed.deactivate() }

        await feed.activate(appModel: model)
        XCTAssertEqual(watchCalls, 1)
        XCTAssertEqual(feed.snapshot?.revision, 1)

        // 1. In-place transport reconnect on the SAME RemoteClient instance must re-watch.
        client.notifyReadyHandlers()
        try await waitUntil { feed.snapshot?.revision == 2 }
        XCTAssertEqual(watchCalls, 2)

        // 2. Explicit event-gap resync marker on chSmartlist must re-watch.
        client.dispatch([
            "t": "evt",
            "c": WireProtocol.chSmartlist,
            "d": ["resync": true, "dropped": 1],
        ])
        try await waitUntil { feed.snapshot?.revision == 3 }
        XCTAssertEqual(watchCalls, 3)

        // 3. Foreground / wake lifecycle hook must re-watch.
        feed.handleLifecycleRewatch(now: Date())
        try await waitUntil { feed.snapshot?.revision == 4 }
        XCTAssertEqual(watchCalls, 4)

        // 4. After deactivate, ready callbacks must NOT re-watch.
        feed.deactivate()
        client.notifyReadyHandlers()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(watchCalls, 4)
    }

    func testSmartListFeedPeriodicRecheckRecoversMissedSnapshots() async throws {
        let model = AppModel()
        let client = RemoteClient(devicePrivateKey: Data(repeating: 5, count: 32))
        defer {
            model.disconnect()
            client.disconnect()
        }
        let host = HostInfo(hostID: "host-smart-periodic", name: "SmartHost", publicKeyHex: String(repeating: "3", count: 64))
        client.hostCapabilities.plugins["smartlist"] = RemotePluginCapability(
            version: "0.2.0",
            namespaces: ["smartlist."]
        )
        client.setConnectionStateForTesting(.ready)
        client.controlConfirmed = true
        client.activeTransport = .local
        model.observeConnectionForTesting(client, hostID: host.hostID)

        let tempCache = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-smartlist-periodic-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }

        var watchCalls = 0
        let feed = HostSmartListFeed(
            host: host,
            watchRetryDelays: [],
            recheckInterval: .milliseconds(80),
            lifecycleDebounceInterval: 0,
            cacheDirectoryOverride: tempCache,
            watchRPC: { _ in
                watchCalls += 1
                return try Self.makeSmartSnapshot(revision: watchCalls)
            },
            unwatchRPC: { _ in }
        )
        defer { feed.deactivate() }

        await feed.activate(appModel: model)
        XCTAssertEqual(feed.snapshot?.revision, 1)

        try await waitUntil { (feed.snapshot?.revision ?? 0) >= 2 }
        XCTAssertGreaterThanOrEqual(watchCalls, 2)
    }

    private func waitUntil(
        timeout: TimeInterval = 3.0,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(condition(), "Timed out waiting for SmartList condition")
    }

    private static func makeSmartSnapshot(revision: Int) throws -> SmartListSnapshot {
        let json = """
        {
          "schema_version": 1,
          "revision": \(revision),
          "generated_at": \(1798272000 + revision),
          "session_ttl_seconds": 129600,
          "staging_new": [],
          "groups": [],
          "fallback_recent": [],
          "pinned_active": [],
          "sections": [],
          "refreshing": false
        }
        """
        return try JSONDecoder().decode(SmartListSnapshot.self, from: Data(json.utf8))
    }
#endif
}

private final class ObservationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
