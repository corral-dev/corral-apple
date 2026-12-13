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

    var body: some View {
        Section {
            Toggle("mac.updates.automatic_checks", isOn: Binding(
                get: { updater.automaticallyChecksForUpdates },
                set: { updater.setAutomaticChecks($0) }
            ))
            Toggle("mac.updates.automatic_downloads", isOn: Binding(
                get: { updater.automaticallyDownloadsUpdates },
                set: { updater.setAutomaticDownloads($0) }
            ))
            .disabled(!updater.automaticallyChecksForUpdates || !updater.allowsAutomaticUpdates)
            cliStatusRow
        } header: {
            Text("mac.updates.title")
                .font(.footnote.weight(.medium))
                .textCase(nil)
        }
        .onAppear { updater.ensureStarted() }
        .task { await cliSync.refreshStatusIfIdle() }
    }

    @ViewBuilder
    private var cliStatusRow: some View {
        LabeledContent("mac.updates.cli_status") {
            HStack(spacing: 8) {
                switch cliSync.status {
                case .idle, .checking:
                    ProgressView().controlSize(.small)
                    Text("mac.updates.cli_checking")
                        .foregroundStyle(.secondary)
                case .synced(let version):
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Palette.accent)
                    Text("mac.updates.cli_synced \(version)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                case .ahead(let cliVersion):
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Palette.accent)
                    Text("mac.updates.cli_ahead \(cliVersion)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                case .devInstall(let version):
                    Image(systemName: "hammer.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("mac.updates.cli_dev \(version)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                case .installing(let version):
                    ProgressView().controlSize(.small)
                    Text("mac.updates.cli_installing \(version)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                case .upgradeAvailable:
                    Text("mac.updates.cli_needs_sync")
                        .foregroundStyle(.secondary)
                    Button("action.retry") { cliSync.syncNow() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                case .upgrading(_, let target):
                    ProgressView().controlSize(.small)
                    Text("mac.updates.cli_upgrading \(target)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                case .needsHomebrew:
                    Link("mac.pairing.get_homebrew", destination: MacLocalHostSetup.homebrewURL)
                        .font(.subheadline)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("mac.updates.cli_needs_sync")
                        .foregroundStyle(.secondary)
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
