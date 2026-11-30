import Foundation
import Testing
@testable import Corral

@Suite("PluginModelsAndCache")
struct PluginModelsTests {
    @Test("HostCapabilities decodes plugin_management and plugins map and preserves legacy hosts")
    func hostCapabilitiesPluginDecoding() throws {
        let legacyData = Data(#"{"command_receipts":true,"tool_detail":true}"#.utf8)
        let legacy = try JSONDecoder().decode(HostCapabilities.self, from: legacyData)
        #expect(!legacy.pluginManagement)
        #expect(legacy.plugins.isEmpty)

        let modernData = Data(
            #"{"command_receipts":true,"tool_detail":true,"plugin_management":true,"plugins":{"workflow":{"version":"0.1.0","namespaces":["workflow."]}}}"#.utf8
        )
        let modern = try JSONDecoder().decode(HostCapabilities.self, from: modernData)
        #expect(modern.pluginManagement)
        #expect(modern.plugins["workflow"] == RemotePluginCapability(version: "0.1.0", namespaces: ["workflow."]))
    }

    @Test("HostPluginsSnapshot decodes installed, catalog, path plugins, and operation states")
    func pluginsSnapshotDecoding() throws {
        let payload: [String: Any] = [
            "version": "1764223000.1",
            "healthy": true,
            "skill_sync_backend": "agentsync",
            "plugins": [
                [
                    "name": "workflow",
                    "version": "0.1.0",
                    "description": "Multi-stage workflow orchestration.",
                    "enabled": true,
                    "commands": ["workflow", "wf"],
                    "runtime": "python-venv",
                    "status": "ready",
                    "remote_namespaces": ["workflow."],
                    "skills": ["corral-workflow"],
                ],
            ],
            "catalog": [
                [
                    "name": "a2a",
                    "latest_version": "0.1.0",
                    "description": "Peer messaging.",
                    "installed": false,
                    "commands": ["peers", "send", "a2a"],
                    "operation": [
                        "op_id": "op_123",
                        "kind": "install",
                        "stage": "provisioning",
                    ],
                ],
            ],
            "path_plugins": [
                [
                    "command": "flex",
                    "entrypoint": "/opt/homebrew/bin/corral-flex",
                ],
            ],
        ]

        let snapshot = try HostPluginsSnapshot.decode(from: payload)
        #expect(snapshot.healthy)
        #expect(snapshot.skillSyncBackend == "agentsync")
        #expect(snapshot.plugins.count == 1)
        #expect(snapshot.plugins[0].isHealthy)
        #expect(snapshot.plugins[0].commands == ["workflow", "wf"])
        #expect(snapshot.catalog.count == 1)
        #expect(snapshot.catalog[0].operation?.isRunning == true)
        #expect(snapshot.pathPlugins == [PathPluginItem(command: "flex", entrypoint: "/opt/homebrew/bin/corral-flex")])
    }

    @MainActor
    @Test("HostPluginCache saves per hostID and clears on HostStore.removeHost")
    func hostPluginCacheLifecycle() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-plugin-cache-\(UUID().uuidString)", isDirectory: true)
        let savedPluginDir = HostPluginCache.directoryOverride
        let savedHostDir = HostStore.directoryOverride
        let savedHosts = HostStore.shared.hosts
        HostPluginCache.directoryOverride = dir
        HostStore.directoryOverride = dir
        HostStore.shared.replaceAllForTesting([])
        defer {
            HostStore.shared.replaceAllForTesting(savedHosts)
            HostPluginCache.directoryOverride = savedPluginDir
            HostStore.directoryOverride = savedHostDir
            try? FileManager.default.removeItem(at: dir)
        }

        let hostID = "host-plugin-test-1"
        let host = HostInfo(hostID: hostID, name: "Max", publicKeyHex: String(repeating: "ab", count: 32))
        HostStore.shared.upsertHost(host)

        let snap = HostPluginsSnapshot(
            version: "1.1",
            healthy: true,
            skillSyncBackend: "agentsync",
            plugins: [HostPluginItem(name: "workflow", version: "0.1.0", enabled: true, commands: ["workflow", "wf"])]
        )
        HostPluginCache.save(hostID: hostID, snapshot: snap)

        let loaded = HostPluginCache.load(hostID: hostID)
        #expect(loaded?.snapshot == snap)

        HostStore.shared.removeHost(hostID: hostID)
        #expect(HostPluginCache.load(hostID: hostID) == nil)
    }

    @MainActor
    @Test("RemoteClient updates hostCapabilities.plugins on capabilities event")
    func capabilitiesEventUpdatesPlugins() {
        let client = RemoteClient(devicePrivateKey: Data(repeating: 1, count: 32))
        defer { client.disconnect() }
        var stateNotifications = 0
        _ = client.addStateChangeHandler { stateNotifications += 1 }

        let eventPayload: [String: Any] = [
            "t": "evt",
            "c": WireProtocol.chCapabilities,
            "d": [
                "capabilities": [
                    "plugins": [
                        "workflow": [
                            "version": "0.1.0",
                            "namespaces": ["workflow."],
                        ],
                    ],
                ],
            ],
        ]
        client.dispatch(eventPayload)
        #expect(client.hostCapabilities.plugins["workflow"] == RemotePluginCapability(version: "0.1.0", namespaces: ["workflow."]))

        let emptyPayload: [String: Any] = [
            "t": "evt",
            "c": WireProtocol.chCapabilities,
            "d": [
                "capabilities": [
                    "plugins": [:] as [String: Any],
                    WireProtocol.capabilityQuotas: false,
                ],
            ],
        ]
        client.dispatch(emptyPayload)
        #expect(client.hostCapabilities.plugins.isEmpty)
        #expect(client.hostCapabilities.quotas == false)
        #expect(client.hostCapabilities.hasSubswapPlugin == false)

        let subswapPayload: [String: Any] = [
            "t": "evt",
            "c": WireProtocol.chCapabilities,
            "d": [
                "capabilities": [
                    "plugins": [
                        "subswap": [
                            "version": "0.1.0",
                            "namespaces": ["quotas."],
                        ],
                    ],
                    WireProtocol.capabilityQuotas: true,
                ],
            ],
        ]
        client.dispatch(subswapPayload)
        #expect(client.hostCapabilities.quotas == true)
        #expect(client.hostCapabilities.hasSubswapPlugin == true)
        #expect(stateNotifications >= 3)
    }

    @Test("HostCapabilities.hasSubswapPlugin respects plugin_management and legacy quotas fallback")
    func subswapPluginCapabilityGating() throws {
        let legacyJSON = Data(#"{"quotas": true}"#.utf8)
        let legacy = try JSONDecoder().decode(HostCapabilities.self, from: legacyJSON)
        #expect(legacy.pluginManagement == false)
        #expect(legacy.hasSubswapPlugin == true)

        let modernOffJSON = Data(#"{"plugin_management": true, "quotas": false, "plugins": {}}"#.utf8)
        let modernOff = try JSONDecoder().decode(HostCapabilities.self, from: modernOffJSON)
        #expect(modernOff.hasSubswapPlugin == false)

        let modernOnJSON = Data(#"{"plugin_management": true, "quotas": true, "plugins": {"subswap": {"version": "0.1.0", "namespaces": ["quotas."]}}}"#.utf8)
        let modernOn = try JSONDecoder().decode(HostCapabilities.self, from: modernOnJSON)
        #expect(modernOn.hasSubswapPlugin == true)
    }
}
