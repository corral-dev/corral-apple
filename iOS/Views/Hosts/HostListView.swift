#if os(iOS)
import SwiftUI
import UIKit

/// Empty-state machine pairing screen.
/// Prioritizes live LAN discovery (`Nearby Macs`) with native inset-grouped styling,
/// and surfaces CLI / manual setup only when no nearby machine is found.
struct HostListView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPairing = false
    @State private var showAccount = false
    @State private var showPaywall = false
    @State private var copiedPairCommand = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var copiedVersion = false
    @State private var copyVersionResetTask: Task<Void, Never>?
    @State private var hapticScope = HapticScope()
    @State private var discovery = NearbyHostDiscovery()
    @State private var selectedNearbyHost: NearbyHostDiscovery.DiscoveredEndpoint?

    private static let pairCommand = "corral remote pair"

    var body: some View {
        List {
            brandHeaderSection
            nearbySection
            manualPairSection
            if discovery.hosts.isEmpty {
                cliSetupSection
            }
            versionFooterSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Palette.pageCanvas.ignoresSafeArea())
        .refreshable {
            await discovery.refresh()
        }
        .navigationTitle("nav.hosts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if AccountPluginRegistry.shared.isAvailable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAccount = true
                    } label: {
                        Label("settings.account", systemImage: "person.crop.circle")
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("hosts.account_button")
                }
            }
        }
        .hapticScope(hapticScope)
        .sheet(isPresented: $showPairing) {
            PairingScannerView()
        }
        .sheet(item: $selectedNearbyHost) { endpoint in
            NearbyHostPairingSheet(endpoint: endpoint)
        }
        .sheet(isPresented: $showAccount) {
            NavigationStack {
                AccountPluginRegistry.shared.plugin.makeAccountSettingsView()
                    .navigationTitle("settings.account")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            if #available(iOS 26.0, *) {
                                Button(role: .close) { showAccount = false }
                                    .tint(.primary)
                            } else {
                                Button("action.done") { showAccount = false }
                                    .tint(.primary)
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showPaywall) {
            AccountPluginRegistry.shared.plugin.makeUpgradeSheet()
        }
        .onAppear {
            appModel.refreshHosts()
            discovery.start()
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-CorralInspectAccountSheet") && AccountPluginRegistry.shared.isAvailable {
                showAccount = true
            } else if args.contains("-CorralInspectPaywallSheet") && AccountPluginRegistry.shared.isAvailable {
                showPaywall = true
            }
            #endif
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyVersionResetTask?.cancel()
            discovery.stop()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                discovery.refreshIfNeededForForeground()
            }
        }
    }

    // MARK: - Sections

    private var brandHeaderSection: some View {
        Section {
            VStack(spacing: Space.sm) {
                MachineIconTile(size: 52)
                Text(verbatim: "Corral")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Palette.inkHeading)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Space.sm)
            .padding(.bottom, Space.xs)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        }
        .listSectionSpacing(.compact)
    }

    private func rowIconBadge(symbol: String, tint: Color, fill: Color) -> some View {
        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
            .fill(fill)
            .frame(width: 34, height: 34)
            .overlay {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }

    private var nearbySection: some View {
        Section {
            if discovery.isLocalNetworkDenied {
                HStack(spacing: Space.md) {
                    rowIconBadge(
                        symbol: "wifi.exclamationmark",
                        tint: Palette.attentionWaiting,
                        fill: Palette.attentionWaiting.opacity(colorScheme == .dark ? 0.18 : 0.12)
                    )
                    Text("hosts.nearby.permission_denied")
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)
                    Spacer(minLength: Space.xs)
                    Button("action.open_settings") {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    }
                    .font(.subheadline.weight(.semibold))
                    .tint(Palette.accent)
                }
                .listRowBackground(Palette.elevatedCanvas)
            } else if !discovery.hosts.isEmpty {
                ForEach(Array(discovery.hosts.enumerated()), id: \.element.id) { index, endpoint in
                    Button {
                        selectedNearbyHost = endpoint
                    } label: {
                        HStack(spacing: Space.md) {
                            MachineIconTile(size: 34)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: endpoint.hostName)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(Palette.inkHeading)
                                    .lineLimit(1)
                                Text(verbatim: endpoint.preferredAddress)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Palette.inkSecondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: Space.xs)

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Palette.inkTertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hosts.nearby.\(index)")
                    .listRowBackground(Palette.elevatedCanvas)
                }
            } else if discovery.isScanning {
                HStack(spacing: Space.md) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 34, height: 34)
                    Text("hosts.nearby.scanning")
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)
                }
                .listRowBackground(Palette.elevatedCanvas)
            } else {
                Text("hosts.nearby.empty")
                    .font(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
                    .listRowBackground(Palette.elevatedCanvas)
            }
        } header: {
            HStack(spacing: Space.xs) {
                Text("hosts.nearby")
                    .font(.footnote.weight(.medium))
                    .textCase(nil)
                Spacer()
                if discovery.isScanning {
                    if !discovery.hosts.isEmpty {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 32, height: 32)
                    }
                } else {
                    Button {
                        Task { await discovery.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Palette.inkSecondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var manualPairSection: some View {
        Section {
            Button {
                showPairing = true
            } label: {
                HStack(spacing: Space.md) {
                    rowIconBadge(
                        symbol: "qrcode.viewfinder",
                        tint: Palette.accent,
                        fill: Palette.accent.opacity(colorScheme == .dark ? 0.18 : 0.12)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("hosts.pair")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Palette.inkHeading)
                        Text("hosts.welcome.paste_hint")
                            .font(.caption)
                            .foregroundStyle(Palette.inkSecondary)
                    }

                    Spacer(minLength: Space.xs)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.inkTertiary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hosts.scan_to_pair")
            .listRowBackground(Palette.elevatedCanvas)
        }
    }

    private var cliSetupSection: some View {
        Section {
            Button {
                copyPairingCommand()
            } label: {
                HStack(spacing: Space.md) {
                    rowIconBadge(
                        symbol: "terminal",
                        tint: Palette.inkSecondary,
                        fill: Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
                    )

                    Text(verbatim: Self.pairCommand)
                        .font(.callout.monospaced())
                        .foregroundStyle(Palette.inkPrimary)
                        .lineLimit(1)

                    Spacer(minLength: Space.xs)

                    Text(copiedPairCommand ? "action.copied" : "action.copy")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(copiedPairCommand ? Palette.accent : Palette.inkSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hosts.copy_pair_command")
            .listRowBackground(Palette.elevatedCanvas)

            Link(destination: CorralLinks.installGuide) {
                HStack(spacing: Space.md) {
                    rowIconBadge(
                        symbol: "arrow.down.circle",
                        tint: Palette.inkSecondary,
                        fill: Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
                    )

                    Text("pairing.install_guide")
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkPrimary)

                    Spacer(minLength: Space.xs)

                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            .listRowBackground(Palette.elevatedCanvas)
        } header: {
            Text("hosts.manual_setup")
                .font(.footnote.weight(.medium))
                .textCase(nil)
        }
    }

    private static var appVersionDisplay: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    private var versionFooterSection: some View {
        Section {
            Button {
                copyAppVersion()
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: "Corral \(Self.appVersionDisplay)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Palette.inkTertiary)
                    if copiedVersion {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Palette.accent)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hosts.app_version")
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
        }
    }

    private func copyAppVersion() {
        UIPasteboard.general.string = "Corral \(Self.appVersionDisplay)"
        HapticFeedback.shared.emit(.selection, scope: hapticScope)
        copiedVersion = true
        copyVersionResetTask?.cancel()
        copyVersionResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedVersion = false
        }
    }

    private func copyPairingCommand() {
        UIPasteboard.general.string = Self.pairCommand
        HapticFeedback.shared.emit(.selection, scope: hapticScope)
        copiedPairCommand = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            copiedPairCommand = false
        }
    }
}
#endif
