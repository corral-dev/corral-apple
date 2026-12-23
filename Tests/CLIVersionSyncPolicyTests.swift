import Foundation
import Testing
@testable import Corral

@Suite("CLI version sync policy")
struct CLIVersionSyncPolicyTests {
    @Test("Compares padded semantic versions numerically")
    func comparesVersions() {
        #expect(CLIVersionSyncPolicy.compareVersions("v1.0.2", "1.0.10") == .orderedAscending)
        #expect(CLIVersionSyncPolicy.compareVersions("1.0", "1.0.0") == .orderedSame)
        #expect(CLIVersionSyncPolicy.compareVersions("1.1.0", "1.0.99") == .orderedDescending)
    }

    @Test("Parses corral update --status --json payload and --version fallback")
    func parsesStatusAndFallback() {
        let json = """
        {"ok":true,"cli":{"version":"1.0.0","channel":"pipx","editable_like":false}}
        """
        let snap = CLIVersionSyncPolicy.parseCLIStatusJSON(Data(json.utf8))
        #expect(snap == CLIStatusSnapshot(version: "1.0.0", channel: .pipx, editableLike: false))
        #expect(CLIVersionSyncPolicy.parsePlainVersionOutput("corral 0.24.300 (/opt/homebrew)") == "0.24.300")
    }

    @Test("Missing CLI selects brew, script, or needsHomebrew based on prerequisites")
    func missingInstallDecisions() {
        #expect(
            CLIVersionSyncPolicy.decide(
                appVersion: "1.0.1",
                snapshot: nil,
                supportsVersionUpdateFlag: false,
                hasHomebrew: true,
                hasScriptPrerequisites: true
            ) == .install(targetVersion: "1.0.1", method: .brew)
        )
        #expect(
            CLIVersionSyncPolicy.decide(
                appVersion: "1.0.1",
                snapshot: nil,
                supportsVersionUpdateFlag: false,
                hasHomebrew: false,
                hasScriptPrerequisites: true
            ) == .install(targetVersion: "1.0.1", method: .script)
        )
        #expect(
            CLIVersionSyncPolicy.decide(
                appVersion: "1.0.1",
                snapshot: nil,
                supportsVersionUpdateFlag: false,
                hasHomebrew: false,
                hasScriptPrerequisites: false
            ) == .install(targetVersion: "1.0.1", method: .needsHomebrew)
        )
    }

    @Test("Protects dev editable installs and newer CLIs from overwrite or downgrade")
    func protectsDevAndNewer() {
        let devSnap = CLIStatusSnapshot(version: "1.0.0", channel: .dev, editableLike: true)
        #expect(
            CLIVersionSyncPolicy.decide(
                appVersion: "1.0.5",
                snapshot: devSnap,
                supportsVersionUpdateFlag: true,
                hasHomebrew: true,
                hasScriptPrerequisites: true
            ) == .devCheckout(cliVersion: "1.0.0")
        )
        let newerSnap = CLIStatusSnapshot(version: "1.0.8", channel: .pipx, editableLike: false)
        #expect(
            CLIVersionSyncPolicy.decide(
                appVersion: "1.0.5",
                snapshot: newerSnap,
                supportsVersionUpdateFlag: true,
                hasHomebrew: true,
                hasScriptPrerequisites: true
            ) == .ahead(cliVersion: "1.0.8")
        )
    }

    @Test("Older managed CLI schedules upgrade matching Mac version")
    func upgradesOlderManagedCLI() {
        let olderSnap = CLIStatusSnapshot(version: "1.0.0", channel: .pipx, editableLike: false)
        #expect(
            CLIVersionSyncPolicy.decide(
                appVersion: "1.0.1",
                snapshot: olderSnap,
                supportsVersionUpdateFlag: true,
                hasHomebrew: false,
                hasScriptPrerequisites: false
            ) == .upgrade(targetVersion: "1.0.1", channel: .pipx, viaVersionFlag: true)
        )
    }

    @Test("Restarts local remote daemon only when older or explicitly forced after upgrade")
    func restartLocalRemoteDecision() {
        #expect(CLIVersionSyncPolicy.shouldRestartLocalRemote(hostVersion: nil, targetVersion: "1.0.15") == false)
        #expect(CLIVersionSyncPolicy.shouldRestartLocalRemote(hostVersion: "", targetVersion: "1.0.15") == false)
        #expect(
            CLIVersionSyncPolicy.shouldRestartLocalRemote(
                hostVersion: nil,
                targetVersion: "1.0.15",
                forceWhenVersionUnknown: true
            ) == true
        )
        #expect(CLIVersionSyncPolicy.shouldRestartLocalRemote(hostVersion: "1.0.13", targetVersion: "1.0.15") == true)
        #expect(CLIVersionSyncPolicy.shouldRestartLocalRemote(hostVersion: "1.0.15", targetVersion: "1.0.15") == false)
        #expect(CLIVersionSyncPolicy.shouldRestartLocalRemote(hostVersion: "1.0.16", targetVersion: "1.0.15") == false)
    }

    @Test("Recognizes AssociatedBundleIdentifiers in the LaunchAgent plist")
    func launchAgentBundleAssociation() {
        let arrayPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>AssociatedBundleIdentifiers</key>
            <array>
                <string>com.caozc.corral</string>
            </array>
        </dict>
        </plist>
        """
        #expect(LocalRemoteLaunchAgentPolicy.associatesBundle(Data(arrayPlist.utf8)))

        let stringPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>AssociatedBundleIdentifiers</key>
            <string>com.caozc.corral</string>
        </dict>
        </plist>
        """
        #expect(LocalRemoteLaunchAgentPolicy.associatesBundle(Data(stringPlist.utf8)))

        let wrongBundle = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>AssociatedBundleIdentifiers</key>
            <array>
                <string>com.example.other</string>
            </array>
        </dict>
        </plist>
        """
        #expect(!LocalRemoteLaunchAgentPolicy.associatesBundle(Data(wrongBundle.utf8)))

        let missingKey = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>com.x0c.corral.remote</string>
        </dict>
        </plist>
        """
        #expect(!LocalRemoteLaunchAgentPolicy.associatesBundle(Data(missingKey.utf8)))
        #expect(!LocalRemoteLaunchAgentPolicy.associatesBundle(Data("not a plist".utf8)))
        #expect(!LocalRemoteLaunchAgentPolicy.associatesBundle(nil))
    }

    @Test("Invokes only the idempotent LaunchAgent sync when stale or unassociated")
    func launchAgentSyncDecision() {
        #expect(
            !LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: false,
                wanted: true,
                hostVersion: "1.1.2",
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: false
            )
        )
        #expect(
            !LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: true,
                wanted: false,
                hostVersion: "1.1.2",
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: false
            )
        )
        #expect(
            LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: true,
                wanted: true,
                hostVersion: "1.1.2",
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: true
            )
        )
        #expect(
            LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: true,
                wanted: true,
                hostVersion: "1.1.3",
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: false
            )
        )
        #expect(
            !LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: true,
                wanted: true,
                hostVersion: "1.1.3",
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: true
            )
        )
        #expect(
            LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: true,
                wanted: true,
                hostVersion: nil,
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: true
            )
        )
        #expect(
            LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: true,
                wanted: true,
                hostVersion: "",
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: true
            )
        )
        #expect(
            !LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
                running: true,
                wanted: true,
                hostVersion: "1.1.4",
                targetVersion: "1.1.3",
                launchAgentAssociatesBundle: false
            )
        )
    }

    @Test("Local host recovery policy distinguishes worker startup, dead daemon, and wedged daemon")
    func localHostRecoveryDecisions() {
        let healthy = LocalHostRecoveryPolicy.parseHealthz(
            Data(#"{"ok":true,"worker_ready":true,"version":"1.0.16","local_port":8737}"#.utf8)
        )
        #expect(healthy == LocalHostRecoveryPolicy.GatewayHealth(ok: true, workerReady: true, version: "1.0.16", localPort: 8737))
        #expect(
            LocalHostRecoveryPolicy.decide(healthz: healthy, daemonRunning: nil, daemonWanted: nil, canAttemptRestart: true)
                == .reconnectOnly
        )

        let starting = LocalHostRecoveryPolicy.GatewayHealth(ok: true, workerReady: false, version: "1.0.16", localPort: 8737)
        #expect(
            LocalHostRecoveryPolicy.decide(healthz: starting, daemonRunning: nil, daemonWanted: nil, canAttemptRestart: true)
                == .waitForWorkerAndReconnect
        )

        #expect(
            LocalHostRecoveryPolicy.decide(healthz: nil, daemonRunning: false, daemonWanted: true, canAttemptRestart: true)
                == .startDaemon
        )
        #expect(
            LocalHostRecoveryPolicy.decide(healthz: nil, daemonRunning: false, daemonWanted: false, canAttemptRestart: true)
                == .none
        )
        #expect(
            LocalHostRecoveryPolicy.decide(healthz: nil, daemonRunning: true, daemonWanted: true, canAttemptRestart: true)
                == .forceRestartWedgedDaemon
        )
        #expect(
            LocalHostRecoveryPolicy.decide(healthz: nil, daemonRunning: true, daemonWanted: true, canAttemptRestart: false)
                == .none
        )
        #expect(LocalHostRecoveryPolicy.extractPort(from: ["203.0.113.5:9999"]) == 9999)
        #expect(LocalHostRecoveryPolicy.extractPort(from: []) == 8737)
    }

    @Test("Explicit stored local host ID always prepends loopback candidate with 6s timeout")
    func storedLocalHostIDPrependsLoopback() {
        let previous = HostStore.storedLocalHostID
        defer { HostStore.setStoredLocalHostID(previous) }
        HostStore.setStoredLocalHostID("host-local-explicit")
        let host = HostInfo(
            hostID: "host-local-explicit",
            name: "Mac",
            publicKeyHex: String(repeating: "a", count: 64),
            relayURL: "wss://relay.example.com",
            localHints: ["203.0.113.42:8737"]
        )
        let candidates = host.connectCandidates(includeLocal: true)
        #expect(candidates.first?.url?.absoluteString == "ws://127.0.0.1:8737")
        #expect(candidates.first?.timeout == 6)
        #expect(PathProbeDecision.probeTimeout == 6)
    }

    @Test("Extracts sentinel-wrapped PATH ignoring shell startup noise")
    func extractsSentinelPath() {
        let noisy = Data(
            """
            Welcome to zsh
            __CORRAL_PATH_BEGIN__/stale/path__CORRAL_PATH_END__
            initializing nvm
            __CORRAL_PATH_BEGIN__/opt/test-fixtures/nodejs/current-v22/bin:/opt/homebrew/bin__CORRAL_PATH_END__
            done
            """.utf8
        )
        #expect(
            HostShellPathPolicy.extractSentinelPath(from: noisy)
                == "/opt/test-fixtures/nodejs/current-v22/bin:/opt/homebrew/bin"
        )
        #expect(HostShellPathPolicy.extractSentinelPath(from: Data("plain output".utf8)) == nil)
        #expect(HostShellPathPolicy.probeCommand(forShell: "/opt/homebrew/bin/fish").contains("string join : $PATH"))
        #expect(HostShellPathPolicy.probeCommand(forShell: "/bin/zsh").contains("\"$PATH\""))
    }

    @Test("Merges PATH lists preserving order and discovers tool-manager bins")
    func mergesAndDiscoversToolBins() throws {
        let merged = HostShellPathPolicy.mergePaths([
            ["/shell/bin", "/opt/homebrew/bin", ""],
            ["/opt/homebrew/bin", "/usr/bin"],
            ["/bin"],
        ])
        #expect(merged == "/shell/bin:/opt/homebrew/bin:/usr/bin:/bin")

        let fm = FileManager.default
        let rawRoot = fm.temporaryDirectory.appending(path: "corral-path-test-\(UUID().uuidString)")
        try fm.createDirectory(at: rawRoot, withIntermediateDirectories: true)
        let root = rawRoot.resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: root) }
        let node22 = root.appending(path: ".local/share/nodejs/current-v22/bin")
        let corralVenv = root.appending(path: ".local/share/corral/venv/bin")
        let userPython = root.appending(path: "Library/Python/3.12/bin")
        let bun = root.appending(path: ".bun/bin")
        let claude = root.appending(path: ".claude/local/bin")
        for dir in [node22, corralVenv, userPython, bun, claude] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let discovered = HostShellPathPolicy.commonToolBinDirectories(home: root, fileManager: fm)
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        #expect(discovered.contains(corralVenv.resolvingSymlinksInPath().path))
        #expect(discovered.contains(userPython.resolvingSymlinksInPath().path))
        #expect(discovered.contains(node22.resolvingSymlinksInPath().path))
        #expect(discovered.contains(bun.resolvingSymlinksInPath().path))
        #expect(discovered.contains(claude.resolvingSymlinksInPath().path))
        #expect(!discovered.contains(root.appending(path: ".volta/bin").resolvingSymlinksInPath().path))
        #expect(discovered.contains("/opt/homebrew/bin"))
    }
}
