import SwiftUI
#if canImport(CorralAccountPlugin)
import CorralAccountPlugin
#endif

@MainActor
enum ProAccountPluginBootstrap {
    static func registerIfAvailable() {
        #if canImport(CorralAccountPlugin)
        AccountPluginRegistry.shared.register(CorralAccountPluginAdapter())
        #endif
    }
}

#if canImport(CorralAccountPlugin)
@MainActor
private final class CorralAccountPluginAdapter: AccountPlugin {
    let isAvailable = true
    private let account = CorralAccountManager.shared

    var isSignedIn: Bool { account.accountState.isSignedIn }
    var isEntitled: Bool { account.accountState.isEntitled }
    var statusSummary: String { account.statusSummaryText }

    func validAccessToken(forceRefresh: Bool) async -> String? {
        await account.validAccessToken(forceRefresh: forceRefresh)
    }

    func makeAccountSettingsView() -> AnyView {
        AnyView(CorralAccountSettingsView(account: account))
    }

    func makeOverviewSection() -> AnyView {
        AnyView(CorralAccountOverviewSection(account: account))
    }

    func makeUpgradeSheet() -> AnyView {
        AnyView(CorralProPaywallSheet(account: account))
    }
}
#endif
