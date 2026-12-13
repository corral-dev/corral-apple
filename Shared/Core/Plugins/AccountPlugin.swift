import Observation
import SwiftUI

/// Open-core client extension contract for user account authentication & Pro membership.
/// Open-source builds use `DisabledAccountPlugin`; official Pro builds register `CorralAccountPlugin`.
@MainActor
protocol AccountPlugin: AnyObject {
    var isAvailable: Bool { get }
    var isSignedIn: Bool { get }
    var isEntitled: Bool { get }
    var statusSummary: String { get }

    func validAccessToken(forceRefresh: Bool) async -> String?
    func makeAccountSettingsView() -> AnyView
    func makeOverviewSection() -> AnyView
    func makeUpgradeSheet() -> AnyView
}

@MainActor
final class DisabledAccountPlugin: AccountPlugin {
    let isAvailable = false
    let isSignedIn = false
    let isEntitled = false
    let statusSummary = ""

    func validAccessToken(forceRefresh: Bool) async -> String? { nil }
    func makeAccountSettingsView() -> AnyView { AnyView(EmptyView()) }
    func makeOverviewSection() -> AnyView { AnyView(EmptyView()) }
    func makeUpgradeSheet() -> AnyView { AnyView(EmptyView()) }
}

@MainActor
@Observable
final class AccountPluginRegistry {
    static let shared = AccountPluginRegistry()

    private(set) var plugin: any AccountPlugin = DisabledAccountPlugin()
    var isAvailable: Bool { plugin.isAvailable }

    func register(_ plugin: any AccountPlugin) {
        self.plugin = plugin
    }
}
