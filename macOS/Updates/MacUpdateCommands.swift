#if CORRAL_DIRECT_DOWNLOAD
import SwiftUI

struct MacUpdateCommands: Commands {
    @State private var updater = MacUpdater.shared

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("mac.updates.check") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        }
    }
}

struct MacUpdateSettings: View {
    @State private var updater = MacUpdater.shared
    @State private var cliSync = MacCLISync.shared
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        MacSettingsCard("mac.updates.title") {
            MacSettingsToggleRow(
                title: "mac.updates.automatic_checks",
                isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.setAutomaticChecks($0) }
                )
            )

            if updater.automaticallyChecksForUpdates && updater.allowsAutomaticUpdates {
                MacSettingsDivider()
                MacSettingsToggleRow(
                    title: "mac.updates.automatic_downloads",
                    isOn: Binding(
                        get: { updater.automaticallyDownloadsUpdates },
                        set: { updater.setAutomaticDownloads($0) }
                    )
                )
            }

            MacSettingsDivider()

            cliStatusRow
        }
        .animation(.easeInOut(duration: 0.16), value: updater.automaticallyChecksForUpdates)
        .onAppear { updater.ensureStarted() }
        .task { await cliSync.refreshStatusIfIdle() }
    }

    @ViewBuilder
    private var cliStatusRow: some View {
        MacSettingsRow {
            MacSettingsRowLabel(title: "mac.updates.cli_status")
        } trailing: {
            HStack(spacing: 7 * interfaceScale) {
                switch cliSync.status {
                case .idle, .checking:
                    ProgressView().controlSize(.small)
                    Text("mac.updates.cli_checking")
                        .interfaceFont(.caption)
                        .foregroundStyle(Palette.inkSecondary)
                case .synced(let version):
                    Circle()
                        .fill(Palette.accent)
                        .frame(width: 6 * interfaceScale, height: 6 * interfaceScale)
                    Text("mac.updates.cli_synced \(version)")
                        .interfaceFont(.caption.monospacedDigit())
                        .foregroundStyle(Palette.inkSecondary)
                case .ahead(let cliVersion):
                    Circle()
                        .fill(Palette.accent)
                        .frame(width: 6 * interfaceScale, height: 6 * interfaceScale)
                    Text("mac.updates.cli_ahead \(cliVersion)")
                        .interfaceFont(.caption.monospacedDigit())
                        .foregroundStyle(Palette.inkSecondary)
                case .devInstall(let version):
                    Image(systemName: "hammer.fill")
                        .interfaceFont(.caption2)
                        .foregroundStyle(Palette.inkTertiary)
                    Text("mac.updates.cli_dev \(version)")
                        .interfaceFont(.caption.monospacedDigit())
                        .foregroundStyle(Palette.inkSecondary)
                case .installing(let version):
                    ProgressView().controlSize(.small)
                    Text("mac.updates.cli_installing \(version)")
                        .interfaceFont(.caption.monospacedDigit())
                        .foregroundStyle(Palette.inkSecondary)
                case .upgradeAvailable:
                    Text("mac.updates.cli_needs_sync")
                        .interfaceFont(.caption)
                        .foregroundStyle(Palette.inkSecondary)
                    Button("action.retry") { cliSync.syncNow() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                case .upgrading(_, let target):
                    ProgressView().controlSize(.small)
                    Text("mac.updates.cli_upgrading \(target)")
                        .interfaceFont(.caption.monospacedDigit())
                        .foregroundStyle(Palette.inkSecondary)
                case .needsHomebrew:
                    Link("mac.pairing.get_homebrew", destination: MacLocalHostSetup.homebrewURL)
                        .interfaceFont(.caption.weight(.medium))
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .interfaceFont(.caption)
                        .foregroundStyle(.orange)
                    Text("mac.updates.cli_needs_sync")
                        .interfaceFont(.caption)
                        .foregroundStyle(Palette.inkSecondary)
                    Button("action.retry") { cliSync.syncNow() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .lineLimit(1)
        }
    }
}
#endif
