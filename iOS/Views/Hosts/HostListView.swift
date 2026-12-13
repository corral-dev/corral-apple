#if os(iOS)
import SwiftUI
import UIKit

/// Empty-state machine pairing screen.
/// Prioritizes live LAN discovery (`Nearby Macs`) with native inset-grouped styling,
/// and surfaces CLI / manual setup only when no nearby machine is found.
struct HostListView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPairing = false
    @State private var showAccount = false
    @State private var showPaywall = false
    @State private var copiedPairCommand = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var hapticScope = HapticScope()
    @State private var discovery = NearbyHostDiscovery()
    @State private var selectedNearbyHost: NearbyHostDiscovery.DiscoveredEndpoint?

    private static let pairCommand = "corral remote pair"

    var body: some View {
        List {
            nearbySection
            manualPairSection
            if discovery.hosts.isEmpty {
                cliSetupSection
            }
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
            discovery.stop()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                discovery.refreshIfNeededForForeground()
            }
        }
    }

    // MARK: - Sections

    private var nearbySection: some View {
        Section {
            if discovery.isLocalNetworkDenied {
                HStack(spacing: Space.md) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(Palette.attentionWaiting)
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
                            Image(systemName: "desktopcomputer")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Palette.accent)
                                .frame(width: 28, height: 28)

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
                if discovery.isScanning && !discovery.hosts.isEmpty {
                    ProgressView()
                        .controlSize(.mini)
                }
                Spacer()
                Button {
                    Task { await discovery.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.inkTertiary)
                }
                .buttonStyle(.plain)
                .disabled(discovery.isScanning)
            }
        }
    }

    private var manualPairSection: some View {
        Section {
            Button {
                showPairing = true
            } label: {
                HStack(spacing: Space.md) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Palette.accent)
                        .frame(width: 28, height: 28)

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
                    Image(systemName: "terminal")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: 28, height: 28)

                    Text(verbatim: Self.pairCommand)
                        .font(.callout.monospaced())
                        .foregroundStyle(Palette.inkPrimary)
                        .lineLimit(1)

                    Spacer(minLength: Space.xs)

                    Text(copiedPairCommand ? "action.copied" : "action.copy")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(copiedPairCommand ? Palette.accent : Palette.inkSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hosts.copy_pair_command")
            .listRowBackground(Palette.elevatedCanvas)

            Link(destination: CorralLinks.installGuide) {
                HStack(spacing: Space.md) {
                    Image(systemName: "arrow.down.circle")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: 28, height: 28)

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
