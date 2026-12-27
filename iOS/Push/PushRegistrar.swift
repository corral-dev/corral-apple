#if os(iOS)
import Foundation
import Observation
import OSLog
import UIKit
import UserNotifications

/// APNs registration and push.register upload; notification quick-reply.
///
/// Authorization is on-demand (after pairing / settings), never on cold launch.
@MainActor
@Observable
final class PushRegistrar: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PushRegistrar()

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var deviceToken: Data?
    @ObservationIgnored private var appIconBadgeCount: Int?
    @ObservationIgnored private var pendingAppIconBadgeCount: Int?
    @ObservationIgnored private var isWritingAppIconBadge = false
    @ObservationIgnored private let badgeLog = Logger(subsystem: "com.caozc.corral", category: "AppIconBadge")
    /// Mirrored for settings UI; refreshed on configure / request / foreground.
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    /// Pending notification-tap open request, consumed by the host split container.
    private(set) var pendingOpen = PendingNotificationOpen()

    private override init() {
        super.init()
    }

    func configure(appModel: AppModel) {
        self.appModel = appModel
        UNUserNotificationCenter.current().delegate = self
        registerCategories()
        // Replay a tap that arrived before the model attached (cold launch):
        // the request was stored without validation; now validate and connect.
        kickPendingHostConnection()
        Task { await refreshAuthorizationStatus() }
    }

    /// Ask once when undetermined; if already authorized, register for APNs.
    /// Denied: do not re-prompt — caller should offer Open Settings.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> UNAuthorizationStatus {
        #if DEBUG
        // Inspection launches photograph screens; avoid UNUserNotificationCenter IPC/prompts.
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-CorralInspect") }) {
            return authorizationStatus
        }
        #endif
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        switch settings.authorizationStatus {
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            authorizationStatus = granted ? .authorized : .denied
            if granted {
                UIApplication.shared.registerForRemoteNotifications()
                if let appIconBadgeCount { updateAppIconBadge(appIconBadgeCount) }
            }
        case .authorized, .provisional, .ephemeral:
            UIApplication.shared.registerForRemoteNotifications()
        case .denied:
            break
        @unknown default:
            break
        }
        return authorizationStatus
    }

    /// Foreground recheck: if user enabled notifications in Settings, pick up the token.
    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            UIApplication.shared.registerForRemoteNotifications()
            if let client = appModel?.client {
                await registerIfNeeded(client: client)
            }
        default:
            break
        }
    }

    /// Keep only the latest pending count and never overlap system writes.
    func updateAppIconBadge(_ count: Int) {
        appIconBadgeCount = count
        pendingAppIconBadgeCount = count
        guard !isWritingAppIconBadge else { return }
        isWritingAppIconBadge = true
        Task {
            let center = UNUserNotificationCenter.current()
            while let count = pendingAppIconBadgeCount {
                pendingAppIconBadgeCount = nil
                guard await center.notificationSettings().badgeSetting == .enabled,
                      pendingAppIconBadgeCount == nil else { continue }
                do { try await center.setBadgeCount(count) }
                catch { badgeLog.debug("Could not update app icon badge: \(error.localizedDescription)") }
            }
            isWritingAppIconBadge = false
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func registerIfNeeded(client: RemoteClient) async {
        guard let token = deviceToken else { return }
        // Environment comes from the actual signature, never the build
        // configuration. Unknown means skip the upload rather than misregister.
        guard let environment = PushEnvironment.current() else {
            CompletionNotificationPreferences.shared.registrationError = String(localized: "settings.notifications.registration_failed")
            return
        }
        let preferences = CompletionNotificationPreferences.shared
        let tokenHex = token.map { String(format: "%02x", $0) }.joined()
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        var params: [String: Any] = [
            "token": tokenHex,
            "env": environment.rawValue,
            "notify_completed": preferences.completed,
            "notify_aborted": preferences.aborted,
            "notify_transient": preferences.transient,
            "notify_quota_recovered": preferences.quotaRecovered,
        ]
        if !bundleID.isEmpty {
            params["bundle_id"] = bundleID
        }
        if let gatewayConfig = PushGatewayConfig.fromBundle(),
           let grant = await PushGatewayClient.shared.resolveGrant(
               config: gatewayConfig,
               tokenHex: tokenHex,
               env: environment.rawValue,
               bundleID: bundleID
           ) {
            params["push_gateway_url"] = grant.gatewayURL
            params["push_grant"] = grant.grant
        }
        do {
            _ = try await client.call(WireProtocol.mPushRegister, params: params)
            preferences.registrationError = nil
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectNotifications") {
                let status = await UNUserNotificationCenter.current().notificationSettings()
                let received = await UNUserNotificationCenter.current().deliveredNotifications()
                var report: [String: Any] = ["registered": true, "environment": environment.rawValue,
                    "completed": preferences.completed, "aborted": preferences.aborted,
                    "transient": preferences.transient,
                    "authorization": status.authorizationStatus.rawValue, "delivered": received.count]
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "-CorralNotificationExpectedSessionKey"),
                   index + 1 < arguments.count {
                    let key = arguments[index + 1]
                    let matching = received.filter { $0.request.content.userInfo["session_key"] as? String == key }
                    report["matchingNotifications"] = matching.count
                    report["acceptanceBodyMatches"] = matching.contains {
                        $0.request.content.body.contains("CORRAL_FINAL_NOTIFICATION_ACCEPTANCE")
                    }
                }
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
                    try? data.write(to: AppStorageLocation.appDirectory.appendingPathComponent("notification-inspection.json"), options: .atomic)
                }
            }
            #endif
        } catch {
            preferences.registrationError = String(localized: "settings.notifications.registration_failed")
        }
    }

    private func registerCategories() {
        let reply = UNTextInputNotificationAction(
            identifier: "REPLY",
            title: String(localized: String.LocalizationValue("composer.send")),
            options: [],
            textInputButtonTitle: String(localized: String.LocalizationValue("composer.send")),
            textInputPlaceholder: String(localized: String.LocalizationValue("composer.placeholder"))
        )
        let category = UNNotificationCategory(
            identifier: "CORRAL_WAITING",
            actions: [reply],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func didFailToRegister() {
        CompletionNotificationPreferences.shared.registrationError = String(localized: "settings.notifications.registration_failed")
    }

    func didRegister(deviceToken: Data) {
        self.deviceToken = deviceToken
        Task {
            if let client = appModel?.client {
                await registerIfNeeded(client: client)
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
        let content = response.notification.request.content
        let userInfo = content.userInfo
        let sessionKey = userInfo["session_key"] as? String
        let hostID = (userInfo["host_id"] as? String) ?? (userInfo["host"] as? String)
        let title = content.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let runtime = content.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let keys = userInfo.keys.map { String(describing: $0) }.sorted().joined(separator: ",")
        let finish = UnsafeCompletion(completionHandler)
        Task { @MainActor in
            defer { finish.call() }
            NotificationTapTrace.log(
                "didReceive action=\(actionID) host=\(hostID?.prefix(8) ?? "nil") key=\(sessionKey?.prefix(16) ?? "nil") keys=[\(keys)]"
            )
            switch NotificationReply.route(
                actionIdentifier: actionID,
                hostID: hostID,
                sessionKey: sessionKey,
                text: text
            ) {
            case let .reply(hostID, key, text):
                await NotificationReply.send(
                    hostID: hostID,
                    sessionKey: key,
                    text: text,
                    resolveHost: { id in self.appModel?.hosts.first { $0.hostID == id } },
                    isConnected: { self.appModel?.isConnected(to: $0) == true },
                    connect: { await self.appModel?.connect(to: $0) },
                    currentClient: { self.appModel?.client },
                    supportsReceipts: { $0.supportsCommandReceipts },
                    send: { client, params in _ = try await client.call(WireProtocol.mInputText, params: params) }
                )
            case let .open(hostID, key):
                self.handleNotificationOpen(
                    hostID: hostID,
                    sessionKey: key,
                    title: title.isEmpty ? nil : title,
                    runtime: runtime.isEmpty ? nil : runtime
                )
            case .ignore:
                NotificationTapTrace.log("didReceive ignored")
                return
            }
        }
    }

    /// Deep-link navigation entry point: reuses the notification-open pipeline
    /// (cold launch, host switch, cache hit or `session.get` fallback) with
    /// optional view hints. Strictly read-only navigation; never sends input.
    func openDeepLink(
        hostID: String,
        sessionKey: String,
        preferredView: CorralDeepLink.ViewMode? = nil,
        openInSplit: Bool = false
    ) {
        pendingOpen.store(
            hostID: hostID,
            sessionKey: sessionKey,
            preferredView: preferredView,
            openInSplit: openInSplit
        )
        NotificationTapTrace.log("deepLink.open ticket=\(pendingOpen.ticket) host=\(hostID.prefix(8)) key=\(sessionKey.prefix(16))")
        NotificationCenter.default.post(name: .corralPendingNotificationOpen, object: nil)
        kickPendingHostConnection()
    }

    /// Navigation-only tap: record the pending request, signal the navigation path,
    /// and kick the connection without awaiting it; the completion handler fires
    /// immediately via the caller's defer. Never emits input.
    private func handleNotificationOpen(
        hostID: String,
        sessionKey: String,
        title: String? = nil,
        runtime: String? = nil
    ) {
        // Store first, unconditionally: the delegate may fire before configure()
        // attaches the model (cold launch). Paired-host validation and the
        // connection kick are deferred to kickPendingHostConnection(), which runs
        // here and is replayed on every configure().
        pendingOpen.store(hostID: hostID, sessionKey: sessionKey, title: title, runtime: runtime)
        NotificationTapTrace.log("handleOpen ticket=\(pendingOpen.ticket) host=\(hostID.prefix(8)) key=\(sessionKey.prefix(16))")
        NotificationCenter.default.post(name: .corralPendingNotificationOpen, object: nil)
        kickPendingHostConnection()
    }

    /// Validate the stored request against the paired hosts and kick the
    /// connection. Safe to call before the model attaches (no-op) and on every
    /// configure() (idempotent): an unpaired host stays stored-but-harmless until
    /// the root routing clears it, never navigating or synthesizing input.
    func kickPendingHostConnection() {
        guard let request = pendingOpen.request, let model = appModel,
              NotificationReply.routablePendingHost(
                  requestHostID: request.hostID,
                  pairedHostIDs: model.hosts.map(\.hostID)
              ) != nil,
              let host = model.hosts.first(where: { $0.hostID == request.hostID }) else { return }
        if model.isConnected(to: host) != true {
            Task { await self.appModel?.connect(to: host) }
        }
    }

    /// Pending request for this host, if the tap named it.
    func pendingRequest(for hostID: String) -> NotificationOpenRequest? {
        guard let request = pendingOpen.request, request.hostID == hostID else { return nil }
        return request
    }

    /// Session key pending for this host, if the tap named it.
    func pendingSessionKey(for hostID: String) -> String? {
        pendingOpen.sessionKey(for: hostID)
    }

    /// Compare-and-clear at push time; returns true only for the matching request.
    @discardableResult
    func consumePendingOpen(hostID: String, sessionKey: String) -> Bool {
        pendingOpen.consume(hostID: hostID, sessionKey: sessionKey)
    }

    /// Drop the pending request, e.g. when its host is no longer paired.
    func clearPendingOpen(hostID: String) {
        pendingOpen.clear(hostID: hostID)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let hostID = notification.request.content.userInfo["host_id"] as? String
        let sessionKey = notification.request.content.userInfo["session_key"] as? String
        Task { @MainActor [weak self] in
            self?.appModel?.client?.refreshAfterNotification(hostID: hostID, sessionKey: sessionKey)
        }
        #if DEBUG
        let content = notification.request.content
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectNotifications"),
           content.body.contains("CORRAL_FINAL_NOTIFICATION_ACCEPTANCE") {
            let report: [String: Any] = ["sessionKey": content.userInfo["session_key"] as? String ?? "",
                "hostID": content.userInfo["host_id"] as? String ?? "", "acceptanceBodyMatches": true,
                "source": "foregroundNotificationDelegate"]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
                try? data.write(to: AppStorageLocation.appDirectory.appendingPathComponent("notification-received.json"), options: .atomic)
            }
        }
        #endif
        completionHandler([.banner, .sound, .list])
    }
}

private nonisolated struct UnsafeCompletion: @unchecked Sendable {
    private let handler: () -> Void
    nonisolated init(_ handler: @escaping () -> Void) { self.handler = handler }
    nonisolated func call() { handler() }
}

/// Bounded, secret-free diagnostic trace for notification-tap routing on device.
@MainActor
enum NotificationTapTrace {
    private static let maxLines = 120
    private static var lines: [String] = []
    private static var url: URL {
        AppStorageLocation.appDirectory.appendingPathComponent("notification-tap-trace.log")
    }

    static func log(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        lines.append("\(stamp) \(message)")
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
