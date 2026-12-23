import Darwin
import Foundation
import Observation

/// Sets up the Corral host on this Mac from the pairing screen: find the CLI,
/// install it with Homebrew when missing, then pair through its own
/// `remote pair --json` link. Every step that changes the machine runs only
/// on an explicit user action. Unavailable inside the App Sandbox.
@MainActor
@Observable
final class MacLocalHostSetup {
    enum Step: Equatable {
        case installing
        case connecting
    }

    enum State: Equatable {
        case checking
        /// Already paired, or this build cannot run other programs.
        case hidden
        case ready(corral: URL)
        case needsInstall(brew: URL)
        case needsScriptInstall
        case needsHomebrew
        case running(Step)
        case failed(String)
    }

    private(set) var state: State = .checking
    private(set) var errorDetails: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isFixed = false
    @ObservationIgnored private var generation = 0

    init() {}

    #if DEBUG
    /// Inspection captures render one state without touching the machine.
    init(inspectionState: State, inspectionErrorDetails: String? = nil) {
        state = inspectionState
        errorDetails = inspectionErrorDetails
        isFixed = true
    }
    #endif

    static let homebrewURL = URL(string: "https://brew.sh")!

    /// Read-only detection; never installs or starts anything.
    func refresh(pairedHostIDs: Set<String>) async {
        guard !isFixed, task == nil else { return }
        guard !MacHostCommand.isSandboxed else {
            state = .hidden
            return
        }
        if MacCLISync.shared.isMutating {
            state = .running(.installing)
            return
        }
        generation &+= 1
        let current = generation
        errorDetails = nil
        state = .checking
        if let corral = await MacHostCommand.locateCorral() {
            guard generation == current else { return }
            let hostID = await MacHostCommand.localHostID(corral: corral)
            guard generation == current else { return }
            state = hostID.map(pairedHostIDs.contains) == true ? .hidden : .ready(corral: corral)
        } else if let brew = MacHostCommand.locateHomebrew() {
            guard generation == current else { return }
            state = .needsInstall(brew: brew)
        } else if await MacHostCommand.hasScriptInstallPrerequisites() {
            guard generation == current else { return }
            state = .needsScriptInstall
        } else {
            guard generation == current else { return }
            state = .needsHomebrew
        }
    }

    func connect(corral: URL, appModel: AppModel, onPaired: @escaping @MainActor () -> Void) {
        state = .running(.connecting)
        start(onPaired: onPaired) { [weak self] in
            try await self?.pair(corral: corral, appModel: appModel)
        }
    }

    func install(brew: URL, appModel: AppModel, onPaired: @escaping @MainActor () -> Void) {
        state = .running(.installing)
        start(onPaired: onPaired) { [weak self] in
            try await MacHostCommand.installCorral(brew: brew)
            try Task.checkCancellation()
            guard let corral = await MacHostCommand.locateCorral() else {
                throw MacHostCommand.Failure.message(String(localized: "mac.pairing.corral_missing_after_install"))
            }
            try await self?.pair(corral: corral, appModel: appModel)
        }
    }

    func installWithScript(appModel: AppModel, onPaired: @escaping @MainActor () -> Void) {
        state = .running(.installing)
        start(onPaired: onPaired) { [weak self] in
            let target = MacHostCommand.appMarketingVersion
            try await MacHostCommand.installCorralWithScript(version: target)
            try Task.checkCancellation()
            guard let corral = await MacHostCommand.locateCorral() else {
                throw MacHostCommand.Failure.message(String(localized: "mac.pairing.corral_missing_after_install"))
            }
            try await self?.pair(corral: corral, appModel: appModel)
        }
    }

    /// Stops the running Homebrew or pairing process and everything it started.
    func cancel(pairedHostIDs: Set<String>) {
        if task != nil {
            task?.cancel()
            task = nil
        } else if MacCLISync.shared.isMutating {
            MacCLISync.shared.cancel()
        }
        errorDetails = nil
        generation &+= 1
        Task { await refresh(pairedHostIDs: pairedHostIDs) }
    }

    private func start(onPaired: @escaping @MainActor () -> Void,
                       _ work: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        errorDetails = nil
        generation &+= 1
        let current = generation
        task = Task { [weak self] in
            let outcome: Result<Void, Error>
            do {
                try await work()
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            // A cancelled or superseded run never overwrites the newer state.
            guard let self, self.generation == current else { return }
            self.task = nil
            switch outcome {
            case .success:
                self.errorDetails = nil
                self.state = .hidden
                onPaired()
            case .failure(let error) where !(error is CancellationError):
                if let failure = error as? MacHostCommand.Failure {
                    self.errorDetails = failure.diagnosticDetails
                } else {
                    self.errorDetails = error.localizedDescription
                }
                self.state = .failed(error.localizedDescription)
            case .failure:
                break
            }
        }
    }

    private func pair(corral: URL, appModel: AppModel) async throws {
        state = .running(.connecting)
        let link = try await MacHostCommand.pairingLink(corral: corral)
        let payload = try PairingPayload.parse(string: link)
        do {
            _ = try await appModel.completePairing(payload, deviceName: UIDeviceName.current)
        } catch is CancellationError {
            // Superseded by the window's own connection once the machine appears.
        }
    }
}

/// Runs the host CLI and Homebrew outside the main actor. GUI apps inherit a
/// minimal PATH, so known install locations are searched before a bounded
/// login-shell lookup.
nonisolated enum MacHostCommand {
    enum Failure: LocalizedError {
        case message(String)
        case detailed(summary: String, details: String)

        var errorDescription: String? {
            switch self {
            case .message(let text): text
            case .detailed(let summary, _): summary
            }
        }

        var diagnosticDetails: String? {
            switch self {
            case .message(let text): text
            case .detailed(_, let details): details.isEmpty ? nil : details
            }
        }
    }

    struct Output: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    private static let homebrewPrefixes = ["/opt/homebrew", "/usr/local"]

    private actor ShellPathCache {
        private var cached: String?
        private var inFlight: Task<String, Never>?

        func resolve() async -> String {
            if let cached { return cached }
            if let inFlight { return await inFlight.value }
            let task = Task.detached(priority: .utility) { () -> String in
                let shell = MacHostCommand.loginShellPath()
                let cmd = HostShellPathPolicy.probeCommand(forShell: shell)
                let probeEnv = [
                    "TERM": "dumb",
                    "NO_COLOR": "1",
                    "CORRAL_PATH_PROBE": "1",
                ]
                var probed: String?
                for (flags, timeout) in [
                    (["-l", "-i", "-c", cmd], TimeInterval(3)),
                    (["-l", "-c", cmd], TimeInterval(2)),
                ] {
                    if let output = try? await MacHostCommand.run(
                        URL(fileURLWithPath: shell),
                        flags,
                        timeout: timeout,
                        extraEnv: probeEnv,
                        useResolvedPath: false
                    ),
                       output.status == 0,
                       let extracted = HostShellPathPolicy.extractSentinelPath(from: output.stdout) {
                        probed = extracted
                        break
                    }
                }
                let home = FileManager.default.homeDirectoryForCurrentUser
                let common = HostShellPathPolicy.commonToolBinDirectories(home: home)
                let inherited = HostShellPathPolicy.splitPath(ProcessInfo.processInfo.environment["PATH"])
                let probedParts = HostShellPathPolicy.splitPath(probed)
                return HostShellPathPolicy.mergePaths([probedParts, inherited, common])
            }
            inFlight = task
            let value = await task.value
            cached = value
            inFlight = nil
            return value
        }
    }

    private static let shellPathCache = ShellPathCache()

    static func resolvedUserPath() async -> String {
        await shellPathCache.resolve()
    }

    private static func loginShellPath() -> String {
        if let pw = getpwuid(getuid()), let raw = pw.pointee.pw_shell {
            let candidate = String(cString: raw)
            if !candidate.isEmpty, FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
           !envShell.isEmpty,
           FileManager.default.isExecutableFile(atPath: envShell) {
            return envShell
        }
        return "/bin/zsh"
    }

    static var appMarketingVersion: String {
        let raw = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        return CLIVersionSyncPolicy.normalizedVersion(raw)
    }

    static func locateHomebrew() -> URL? {
        homebrewPrefixes.map { URL(fileURLWithPath: $0).appending(path: "bin/brew") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Resolves known install locations and resolved PATH directories first; when
    /// multiple copies coexist (for example `~/.local/bin/corral` alongside
    /// Homebrew), asks the login shell so developer checkouts keep precedence.
    static func locateCorral() async -> URL? {
        let userPath = await resolvedUserPath()
        return await Task.detached(priority: .utility) {
            let home = FileManager.default.homeDirectoryForCurrentUser
            var candidates: [URL] = [
                // Pure-Rust standalone install (`install.sh` -> `~/.local/bin/corral`).
                home.appending(path: ".local/bin/corral"),
                // Legacy Python venv install path kept only as a fallback for older hosts.
                home.appending(path: ".local/share/corral/venv/bin/corral"),
            ] + homebrewPrefixes.map { URL(fileURLWithPath: $0).appending(path: "bin/corral") }
            var seenPaths = Set(candidates.map(\.path))
            for dir in HostShellPathPolicy.splitPath(userPath) {
                let candidate = URL(fileURLWithPath: dir).appending(path: "corral")
                if seenPaths.insert(candidate.path).inserted {
                    candidates.append(candidate)
                }
            }
            let hits = candidates.filter { FileManager.default.isExecutableFile(atPath: $0.path) }
            if hits.count == 1 {
                return hits[0]
            }
            let shell = loginShellPath()
            for flags in [["-ilc", "command -v corral"], ["-lc", "command -v corral"]] {
                if let output = try? await run(URL(fileURLWithPath: shell), flags, timeout: 4),
                   output.status == 0,
                   let path = String(data: output.stdout, encoding: .utf8)?
                    .split(whereSeparator: \.isNewline).last.map(String.init),
                   path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) {
                    return URL(fileURLWithPath: path)
                }
            }
            return hits.first
        }.value
    }

    static func inspectCorral(corral: URL) async -> (snapshot: CLIStatusSnapshot?, supportsVersionFlag: Bool) {
        if let output = try? await run(corral, ["update", "--status", "--json"], timeout: 10),
           output.status == 0,
           let snapshot = CLIVersionSyncPolicy.parseCLIStatusJSON(output.stdout) {
            return (snapshot, true)
        }
        guard let output = try? await run(corral, ["--version"], timeout: 10),
              output.status == 0 else {
            return (nil, false)
        }
        let combined = String(data: output.stdout + output.stderr, encoding: .utf8) ?? ""
        guard let version = CLIVersionSyncPolicy.parsePlainVersionOutput(combined) else {
            return (nil, false)
        }
        let resolved = corral.resolvingSymlinksInPath().path
        let channel: CLIChannel?
        let editableLike: Bool
        if resolved.contains("/target/debug/") || resolved.contains("/target/release/") {
            channel = .dev
            editableLike = true
        } else if resolved.contains("/Cellar/") || resolved.contains("/homebrew/") || resolved.contains("/linuxbrew/") {
            channel = .brew
            editableLike = false
        } else if resolved.contains("pipx/venvs") {
            channel = .pipx
            editableLike = false
        } else {
            channel = nil
            editableLike = false
        }
        return (CLIStatusSnapshot(version: version, channel: channel, editableLike: editableLike), false)
    }

    /// On macOS, `install.sh` installs prebuilt pure-Rust `corral` binaries
    /// (`corral-rs` + `corral-tui-rs`) and self-bootstraps static `tmux` with
    /// zero Python, Homebrew, or Xcode CLT dependency, so only `curl` is required.
    static func hasScriptInstallPrerequisites() async -> Bool {
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/curl") {
            return true
        }
        let envURL = URL(fileURLWithPath: "/usr/bin/env")
        guard let whichCurl = try? await run(envURL, ["which", "curl"], timeout: 5) else {
            return false
        }
        return whichCurl.status == 0
    }

    static func installCorral(brew: URL) async throws {
        let output = try await run(
            brew,
            ["install", "x0c/tap/corral"],
            timeout: nil,
            extraEnv: ["CORRAL_UPDATE_NO_MAC": "1"],
            unsetEnv: ["HOMEBREW_NO_AUTO_UPDATE"]
        )
        guard output.status == 0 else {
            let summary = lastLine(output.stderr) ?? lastLine(output.stdout) ?? String(localized: "error.unknown")
            throw Failure.detailed(summary: summary, details: combinedOutput(output))
        }
    }

    static func installCorralWithScript(version: String) async throws {
        let target = CLIVersionSyncPolicy.normalizedVersion(version)
        let script = """
        set -euo pipefail
        tmp="$(mktemp -t corral-install.XXXXXX)"
        trap 'rm -f "$tmp"' EXIT
        if curl -fsSL "https://raw.githubusercontent.com/corral-dev/corral-tui/v$1/install.sh" -o "$tmp" 2>/dev/null; then
          CORRAL_VERSION="v$1" bash "$tmp"
          exit $?
        fi
        curl -fsSL "https://raw.githubusercontent.com/corral-dev/corral-tui/main/install.sh" | bash
        """
        let output = try await run(
            URL(fileURLWithPath: "/bin/bash"),
            ["-c", script, "--", target],
            timeout: 600,
            extraEnv: ["CORRAL_UPDATE_NO_MAC": "1"]
        )
        guard output.status == 0 else {
            let summary = lastLine(output.stderr) ?? lastLine(output.stdout) ?? String(localized: "error.unknown")
            throw Failure.detailed(summary: summary, details: combinedOutput(output))
        }
    }

    static func upgradeCorral(
        corral: URL,
        targetVersion: String,
        channel: CLIChannel?,
        viaVersionFlag: Bool
    ) async throws {
        let target = CLIVersionSyncPolicy.normalizedVersion(targetVersion)
        if viaVersionFlag {
            let output = try await run(
                corral,
                ["update", "--version", target, "--no-mac", "--json"],
                timeout: 300,
                extraEnv: ["CORRAL_UPDATE_NO_MAC": "1"],
                unsetEnv: ["HOMEBREW_NO_AUTO_UPDATE"]
            )
            if output.status == 0 {
                return
            }
            if let obj = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
               let msg = obj["message"] as? String, !msg.isEmpty {
                throw Failure.message(msg)
            }
            throw Failure.message(lastLine(output.stderr) ?? lastLine(output.stdout) ?? String(localized: "error.unknown"))
        }
        if channel == .brew, let brew = locateHomebrew() {
            _ = try? await run(
                brew, ["update"], timeout: 120,
                extraEnv: ["CORRAL_UPDATE_NO_MAC": "1"],
                unsetEnv: ["HOMEBREW_NO_AUTO_UPDATE"]
            )
            let upgrade = try await run(
                brew, ["upgrade", "x0c/tap/corral"], timeout: 600,
                extraEnv: ["CORRAL_UPDATE_NO_MAC": "1"],
                unsetEnv: ["HOMEBREW_NO_AUTO_UPDATE"]
            )
            guard upgrade.status == 0 else {
                throw Failure.message(lastLine(upgrade.stderr) ?? lastLine(upgrade.stdout) ?? String(localized: "error.unknown"))
            }
            return
        }
        let fallback = try await run(
            corral, ["update"], timeout: 300,
            extraEnv: ["CORRAL_UPDATE_NO_MAC": "1"],
            unsetEnv: ["HOMEBREW_NO_AUTO_UPDATE"]
        )
        guard fallback.status == 0 else {
            throw Failure.message(lastLine(fallback.stderr) ?? lastLine(fallback.stdout) ?? String(localized: "error.unknown"))
        }
    }

    /// Invokes the CLI's existing idempotent `remote on` LaunchAgent sync and
    /// migration path when the local daemon is running and either reports a
    /// stale version or its launchd property list still lacks the Corral app
    /// association. Never uses `--force`, so an already-current daemon and
    /// plist perform no restart or local-network probe. Never restarts a daemon
    /// newer than `targetVersion`.
    static func syncLocalRemoteLaunchAgentIfNeeded(
        corral: URL,
        targetVersion: String,
        waitForDaemonSettle: Bool = false
    ) async {
        if waitForDaemonSettle {
            await waitForLocalRemoteVersionToSettle(corral: corral, targetVersion: targetVersion)
        }
        guard let output = try? await run(corral, ["remote", "status", "--json"], timeout: 10),
              output.status == 0,
              let data = try? envelopeData(output.stdout) else {
            return
        }
        let running = (data["running"] as? Bool) == true
        let wanted = (data["wanted"] as? Bool) == true
        guard running, wanted else { return }
        let hostVersion = data["version"] as? String
        let associatesBundle = await localRemoteLaunchAgentAssociatesBundle()
        guard LocalRemoteLaunchAgentPolicy.shouldInvokeRemoteOn(
            running: running,
            wanted: wanted,
            hostVersion: hostVersion,
            targetVersion: targetVersion,
            launchAgentAssociatesBundle: associatesBundle
        ) else {
            return
        }
        _ = try? await run(corral, ["remote", "on", "--json"], timeout: 30)
    }

    /// After a CLI upgrade the CLI itself may have restarted the daemon through
    /// `remote on --force`. Wait briefly for its status snapshot to publish the
    /// new version before deciding whether the app needs to trigger `remote on`.
    private static func waitForLocalRemoteVersionToSettle(
        corral: URL,
        targetVersion: String
    ) async {
        for attempt in 0..<4 {
            if Task.isCancelled { return }
            guard let output = try? await run(corral, ["remote", "status", "--json"], timeout: 10),
                  output.status == 0,
                  let data = try? envelopeData(output.stdout) else {
                return
            }
            let running = (data["running"] as? Bool) == true
            let wanted = (data["wanted"] as? Bool) == true
            guard running, wanted else { return }
            let hostVersion = data["version"] as? String
            if let hostVersion,
               let comparison = CLIVersionSyncPolicy.compareVersions(hostVersion, targetVersion),
               comparison != .orderedAscending {
                return
            }
            if attempt < 3 {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private static func localRemoteLaunchAgentAssociatesBundle() async -> Bool {
        await Task.detached(priority: .utility) {
            let url = FileManager.default.homeDirectoryForCurrentUser
                .appending(path: LocalRemoteLaunchAgentPolicy.launchAgentPlistRelativePath)
            let data = try? Data(contentsOf: url)
            return LocalRemoteLaunchAgentPolicy.associatesBundle(data)
        }.value
    }

    /// This machine's host ID when its remote service has one; nil otherwise.
    static func localHostID(corral: URL) async -> String? {
        guard let output = try? await run(corral, ["remote", "status", "--json"], timeout: 20),
              let data = try? envelopeData(output.stdout) else { return nil }
        return (data["host_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func localRemoteStatus(corral: URL) async -> (running: Bool, wanted: Bool)? {
        guard let output = try? await run(corral, ["remote", "status", "--json"], timeout: 10),
              output.status == 0,
              let data = try? envelopeData(output.stdout) else {
            return nil
        }
        let running = (data["running"] as? Bool) == true
        let wanted = (data["wanted"] as? Bool) == true
        return (running, wanted)
    }

    static func ensureLocalRemoteStarted(corral: URL, force: Bool) async {
        let args = force
            ? ["remote", "on", "--force", "--json"]
            : ["remote", "on", "--json"]
        _ = try? await run(corral, args, timeout: 30)
    }

    /// Grants only an explicitly chosen local folder, guarded by the host identity.
    static func allowProject(_ folder: URL, hostID: String, corral: URL) async throws -> String {
        let output = try await run(corral, ["remote", "allow-project", folder.path,
                                          "--host-id", hostID, "--json"], timeout: 20)
        let data = try envelopeData(output.stdout, fallback: output.stderr)
        guard output.status == 0, data["host_id"] as? String == hostID,
              let path = data["path"] as? String, !path.isEmpty else {
            throw Failure.message(String(localized: "error.unknown"))
        }
        return path
    }

    /// Turns the remote service on (it registers its own login autostart) and
    /// returns a fresh pairing link.
    static func pairingLink(corral: URL) async throws -> String {
        let output = try await run(corral, ["remote", "pair", "--json"], timeout: 300)
        let data = try envelopeData(output.stdout, fallback: output.stderr)
        guard let url = data["url"] as? String, !url.isEmpty else {
            throw Failure.message(lastLine(output.stderr) ?? String(localized: "error.unknown"))
        }
        return url
    }

    struct PairingSessionInfo: Sendable, Equatable {
        let url: String
        let code: String
        let hostName: String
        let mode: String
        let ttlSecs: Int
    }

    static func pairingSession(
        corral: URL,
        mode: String = "full",
        ttlSecs: Int = 300
    ) async throws -> PairingSessionInfo {
        let output = try await run(
            corral,
            ["remote", "pair", "--mode", mode, "--ttl-secs", String(ttlSecs), "--json"],
            timeout: 300
        )
        let data = try envelopeData(output.stdout, fallback: output.stderr)
        guard let url = data["url"] as? String, !url.isEmpty else {
            throw Failure.message(lastLine(output.stderr) ?? String(localized: "error.unknown"))
        }
        let code = (data["code"] as? String) ?? ""
        let hostName = (data["host_name"] as? String) ?? Host.current().localizedName ?? "Mac"
        let resolvedMode = (data["mode"] as? String) ?? mode
        let resolvedTTL = (data["ttl_secs"] as? Int) ?? ttlSecs
        return PairingSessionInfo(
            url: url,
            code: code,
            hostName: hostName,
            mode: resolvedMode,
            ttlSecs: resolvedTTL
        )
    }

    /// The `data` object of the CLI's JSON envelope, or its error message.
    private static func envelopeData(_ stdout: Data, fallback: Data = Data()) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else {
            throw Failure.message(lastLine(fallback) ?? lastLine(stdout) ?? String(localized: "error.unknown"))
        }
        if object["ok"] as? Bool == true, let data = object["data"] as? [String: Any] {
            return data
        }
        let message = (object["error"] as? [String: Any])?["message"] as? String
        throw Failure.message(message ?? String(localized: "error.unknown"))
    }

    private static func lastLine(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)?
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
    }

    private static func combinedOutput(_ output: Output) -> String {
        let out = String(data: output.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let err = String(data: output.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [out, err].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Runs a program to completion off the main actor; cancelling the task
    /// terminates the process tree in the background.
    ///
    /// Pipes use `O_NONBLOCK` + `DispatchSourceRead` on a utility queue rather
    /// than `FileHandle.availableData` (which blocks synchronously on `read(2)`).
    /// After exit, a short grace window drains any lingering descendant output
    /// without hanging forever if a child inherits the pipes.
    static func run(
        _ executable: URL,
        _ arguments: [String],
        timeout: TimeInterval?,
        extraEnv: [String: String] = [:],
        unsetEnv: [String] = [],
        useResolvedPath: Bool = true,
        isolatedEnvironment: [String: String]? = nil,
        standardInput: Data? = nil
    ) async throws -> Output {
        let resolvedPath = useResolvedPath ? await resolvedUserPath() : HostShellPathPolicy.minimalBasePath
        let job = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try await runOffMain(
                executable,
                arguments,
                timeout: timeout,
                resolvedPath: resolvedPath,
                extraEnv: extraEnv,
                unsetEnv: unsetEnv,
                isolatedEnvironment: isolatedEnvironment,
                standardInput: standardInput
            )
        }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }

    private final class SubprocessCancelState: @unchecked Sendable {
        private let lock = NSLock()
        var pid: pid_t = 0
        var cancelled = false
        var collector: SubprocessPipeCollector?

        func attach(_ collector: SubprocessPipeCollector) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            self.collector = collector
            return cancelled
        }

        func setPID(_ value: pid_t) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            pid = value
            return cancelled
        }

        func markCancelled() -> (pid: pid_t, collector: SubprocessPipeCollector?) {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            return (pid, collector)
        }
    }

    private final class SubprocessPipeCollector: @unchecked Sendable {
        let ioQueue = DispatchQueue(label: "com.caozc.corral.hostcmd.io", qos: .utility)
        private let outHandle: FileHandle
        private let errHandle: FileHandle
        private let continuation: OneShotThrowingContinuation<Output>
        private var outSource: DispatchSourceRead?
        private var errSource: DispatchSourceRead?
        private var outData = Data()
        private var errData = Data()
        private var outDone = false
        private var errDone = false
        private var processExited = false
        private var exitStatus: Int32 = 0
        private var finished = false
        private var timeoutWork: DispatchWorkItem?
        private var graceWork: DispatchWorkItem?

        init(outHandle: FileHandle, errHandle: FileHandle, continuation: OneShotThrowingContinuation<Output>) {
            self.outHandle = outHandle
            self.errHandle = errHandle
            self.continuation = continuation
        }

        func startSources() {
            let outFD = outHandle.fileDescriptor
            let errFD = errHandle.fileDescriptor
            let outSrc = DispatchSource.makeReadSource(fileDescriptor: outFD, queue: ioQueue)
            let errSrc = DispatchSource.makeReadSource(fileDescriptor: errFD, queue: ioQueue)
            outSource = outSrc
            errSource = errSrc

            outSrc.setCancelHandler { [outHandle] in try? outHandle.close() }
            errSrc.setCancelHandler { [errHandle] in try? errHandle.close() }

            outSrc.setEventHandler { [weak self] in
                guard let self, !self.finished else { return }
                if Self.drainPipe(self.outHandle, into: &self.outData) {
                    self.outDone = true
                    self.outSource?.cancel()
                    if self.processExited && self.errDone { self.finishSuccess() }
                }
            }
            errSrc.setEventHandler { [weak self] in
                guard let self, !self.finished else { return }
                if Self.drainPipe(self.errHandle, into: &self.errData) {
                    self.errDone = true
                    self.errSource?.cancel()
                    if self.processExited && self.outDone { self.finishSuccess() }
                }
            }

            outSrc.resume()
            errSrc.resume()
        }

        func handleProcessExit(status: Int32) {
            ioQueue.async { [self] in
                guard !self.finished else { return }
                self.processExited = true
                self.exitStatus = status
                if !self.outDone, Self.drainPipe(self.outHandle, into: &self.outData) {
                    self.outDone = true
                    self.outSource?.cancel()
                }
                if !self.errDone, Self.drainPipe(self.errHandle, into: &self.errData) {
                    self.errDone = true
                    self.errSource?.cancel()
                }
                if self.outDone && self.errDone {
                    self.finishSuccess()
                    return
                }
                let grace = DispatchWorkItem { [weak self] in
                    guard let self, !self.finished else { return }
                    if !self.outDone { _ = Self.drainPipe(self.outHandle, into: &self.outData) }
                    if !self.errDone { _ = Self.drainPipe(self.errHandle, into: &self.errData) }
                    self.finishSuccess()
                }
                self.graceWork = grace
                self.ioQueue.asyncAfter(deadline: .now() + .milliseconds(150), execute: grace)
            }
        }

        func scheduleTimeout(_ seconds: TimeInterval, pid: pid_t) {
            ioQueue.async { [self] in
                guard !self.finished else { return }
                let item = DispatchWorkItem { [weak self] in
                    guard let self, !self.finished else { return }
                    DispatchQueue.global(qos: .utility).async { MacHostCommand.terminateTree(pid) }
                }
                self.timeoutWork = item
                self.ioQueue.asyncAfter(deadline: .now() + seconds, execute: item)
            }
        }

        func fail(_ error: Error) {
            ioQueue.async { self.finishFailure(error) }
        }

        private func closeSources() {
            if let outSource, !outSource.isCancelled { outSource.cancel() }
            if let errSource, !errSource.isCancelled { errSource.cancel() }
        }

        private func finishSuccess() {
            guard !finished else { return }
            finished = true
            timeoutWork?.cancel()
            graceWork?.cancel()
            closeSources()
            continuation.resume(returning: Output(status: exitStatus, stdout: outData, stderr: errData))
        }

        private func finishFailure(_ error: Error) {
            guard !finished else { return }
            finished = true
            timeoutWork?.cancel()
            graceWork?.cancel()
            closeSources()
            continuation.resume(throwing: error)
        }

        private static func drainPipe(_ handle: FileHandle, into buffer: inout Data) -> Bool {
            var chunk = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = chunk.withUnsafeMutableBytes { raw in
                    Darwin.read(handle.fileDescriptor, raw.baseAddress!, raw.count)
                }
                if count > 0 {
                    buffer.append(contentsOf: chunk[..<count])
                } else if count == 0 {
                    return true
                } else {
                    let code = errno
                    if code == EINTR { continue }
                    if code == EAGAIN || code == EWOULDBLOCK { return false }
                    return true
                }
            }
        }
    }

    private static func runOffMain(
        _ executable: URL,
        _ arguments: [String],
        timeout: TimeInterval?,
        resolvedPath: String,
        extraEnv: [String: String],
        unsetEnv: [String],
        isolatedEnvironment: [String: String]?,
        standardInput: Data?
    ) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = isolatedEnvironment ?? ProcessInfo.processInfo.environment
        for key in unsetEnv {
            environment.removeValue(forKey: key)
        }
        environment["PATH"] = resolvedPath
        for (key, value) in extraEnv {
            environment[key] = value
        }
        process.environment = environment
        if let standardInput {
            guard standardInput.count <= 4096 else { throw Failure.message("Subprocess input is too large.") }
            let input = Pipe()
            try input.fileHandleForWriting.write(contentsOf: standardInput)
            try input.fileHandleForWriting.close()
            process.standardInput = input
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let cancelState = SubprocessCancelState()
        let outHandle = stdout.fileHandleForReading
        let errHandle = stderr.fileHandleForReading
        setNonBlocking(outHandle.fileDescriptor)
        setNonBlocking(errHandle.fileDescriptor)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { rawContinuation in
                let continuation = OneShotThrowingContinuation<Output>(rawContinuation)
                let collector = SubprocessPipeCollector(
                    outHandle: outHandle,
                    errHandle: errHandle,
                    continuation: continuation
                )
                if cancelState.attach(collector) {
                    collector.fail(CancellationError())
                    return
                }
                process.terminationHandler = { proc in
                    collector.handleProcessExit(status: proc.terminationStatus)
                }
                collector.startSources()

                do {
                    try process.run()
                } catch {
                    collector.fail(error)
                    return
                }

                let pid = process.processIdentifier
                if cancelState.setPID(pid) {
                    collector.fail(CancellationError())
                    DispatchQueue.global(qos: .utility).async { terminateTree(pid) }
                    return
                }

                if let timeout, timeout > 0 {
                    collector.scheduleTimeout(timeout, pid: pid)
                }
            }
        } onCancel: {
            let (pid, collector) = cancelState.markCancelled()
            collector?.fail(CancellationError())
            if pid > 0 {
                DispatchQueue.global(qos: .utility).async { terminateTree(pid) }
            }
        }
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    /// Homebrew starts downloads and builds as child processes that would keep
    /// running (and keep the output pipes open) after only the parent stops.
    /// Children first, so none is reparented before it is signalled; survivors
    /// get SIGKILL after a grace period. Never signals PID 1 or ourselves.
    static func terminateTree(_ pid: pid_t) {
        guard pid > 1, pid != getpid() else { return }
        var tree = [pid]
        collectTree(pid, into: &tree)
        for member in tree.reversed() { kill(member, SIGTERM) }
        usleep(500_000)
        for member in tree.reversed() where kill(member, 0) == 0 { kill(member, SIGKILL) }
    }

    private static func collectTree(_ pid: pid_t, into tree: inout [pid_t]) {
        for child in childProcesses(of: pid) {
            tree.append(child)
            collectTree(child, into: &tree)
        }
    }

    private static func childProcesses(of pid: pid_t) -> [pid_t] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 16)
        size = processes.count * stride
        guard sysctl(&mib, 4, &processes, &size, nil, 0) == 0 else { return [] }
        return processes.prefix(size / stride)
            .filter { $0.kp_eproc.e_ppid == pid }
            .map(\.kp_proc.p_pid)
    }
}
