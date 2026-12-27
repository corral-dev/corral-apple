import AppKit
import SwiftUI

/// Calm, task-oriented recovery workspace shown in the main detail area when
/// the selected machine has an unresolved connection fault and no open panes.
struct MacConnectionRecoveryView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState
    @Environment(AppModel.self) private var appModel
    @Environment(MacCommandCenter.self) private var commands

    let host: HostInfo
    let issueKind: ConnectionIssueKind
    let detailMessage: String
    let isLocalHost: Bool
    let onRetry: () async -> Void
    let onPairMachine: () -> Void

    @State private var isPerformingPrimary = false
    @State private var actionFeedbackError: String?
    @State private var showDetailsSheet = false
    @State private var localGatewayHealthy = false

    private var effectiveIssueKind: ConnectionIssueKind {
        if isLocalHost, issueKind == .localServiceStopped, localGatewayHealthy {
            return .pairingRequired
        }
        return issueKind
    }

    private var prominentForeground: Color {
        activeState == .inactive ? .primary : Palette.onAccent
    }

    var body: some View {
        VStack(spacing: 0) {
            statusTile
                .padding(.bottom, Space.md * interfaceScale)

            VStack(spacing: Space.xs * interfaceScale) {
                Text(headlineText)
                    .interfaceFont(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.inkHeading)
                    .multilineTextAlignment(.center)

                Text(descriptionKey)
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2 * interfaceScale)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 340 * interfaceScale)
            }
            .padding(.bottom, Space.xl * interfaceScale)

            Button(action: triggerPrimaryAction) {
                HStack(spacing: 6 * interfaceScale) {
                    if isPerformingPrimary {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        primaryActionIconView
                            .interfaceFont(.system(size: 12, weight: .semibold))
                    }
                    Text(primaryActionTitle)
                        .interfaceFont(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, Space.sm * interfaceScale)
                .padding(.vertical, 2 * interfaceScale)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accent)
            .foregroundStyle(prominentForeground)
            .controlSize(.large)
            .disabled(isPerformingPrimary)

            if let actionFeedbackError, !actionFeedbackError.isEmpty {
                Text(verbatim: actionFeedbackError)
                    .interfaceFont(.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: 340 * interfaceScale)
                    .padding(.top, Space.sm * interfaceScale)
            }

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                .frame(width: 248 * interfaceScale, height: 1)
                .padding(.vertical, Space.xl * interfaceScale)

            VStack(spacing: 2 * interfaceScale) {
                if showsSecondaryRetryRow {
                    MacRecoverySecondaryRow(
                        icon: "arrow.clockwise",
                        title: "action.retry",
                        isDisabled: isPerformingPrimary
                    ) {
                        triggerRetryOnly()
                    }
                }
                MacRecoverySecondaryRow(
                    icon: "laptopcomputer.and.iphone",
                    title: "mac.pair_machine",
                    action: onPairMachine
                )
                MacRecoverySecondaryRow(
                    icon: "info.circle",
                    title: "connection.recovery.details_button"
                ) {
                    showDetailsSheet = true
                }
            }
            .frame(width: 248 * interfaceScale)
        }
        .padding(Space.xxl * interfaceScale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(host.hostID):\(issueKind.rawValue)") {
            guard isLocalHost, issueKind == .localServiceStopped else {
                localGatewayHealthy = false
                return
            }
            localGatewayHealthy = await MacLocalHostRecovery.shared.isLocalGatewayHealthy(for: host)
        }
        .sheet(isPresented: $showDetailsSheet) {
            MacConnectionDetailsSheet(
                host: host,
                issueKind: effectiveIssueKind,
                detailMessage: actionFeedbackError ?? detailMessage,
                isLocalHost: isLocalHost,
                onOpenMachineSettings: {
                    showDetailsSheet = false
                    commands.openSettings(pane: .machines)
                },
                onOpenPairing: {
                    showDetailsSheet = false
                    onPairMachine()
                }
            )
            .modifier(MacZoomContent())
            .interfaceFrame(width: 460)
        }
    }

    private var statusTile: some View {
        let shape = RoundedRectangle(cornerRadius: 14 * interfaceScale, style: .continuous)
        return shape
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045))
            .frame(width: 52 * interfaceScale, height: 52 * interfaceScale)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.5)
            }
            .overlay {
                statusIconView
                    .interfaceFont(.system(size: 21, weight: .medium))
                    .foregroundStyle(Palette.inkPrimary)
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var statusIconView: some View {
        switch effectiveIssueKind {
        case .keychainBlocked: Image(systemName: "key.horizontal")
        case .pairingRequired: Image(systemName: "link.badge.plus")
        case .localServiceStopped: Image(systemName: "bolt.horizontal.circle")
        case .hostUnreachable: Image(systemName: "wifi.exclamationmark")
        }
    }

    private var headlineText: String {
        switch effectiveIssueKind {
        case .keychainBlocked:
            String(localized: "connection.recovery.keychain.title")
        case .pairingRequired:
            String(format: String(localized: "connection.recovery.pairing.title"), host.displayName)
        case .localServiceStopped:
            String(localized: "connection.recovery.local_service.title")
        case .hostUnreachable:
            String(format: String(localized: "connection.recovery.unreachable.title"), host.displayName)
        }
    }

    private var descriptionKey: LocalizedStringKey {
        switch effectiveIssueKind {
        case .keychainBlocked:
            isLocalHost ? "connection.recovery.keychain.local_desc" : "connection.recovery.keychain.remote_desc"
        case .pairingRequired:
            isLocalHost ? "connection.recovery.pairing.local_desc" : "connection.recovery.pairing.remote_desc"
        case .localServiceStopped:
            "connection.recovery.local_service.desc"
        case .hostUnreachable:
            "connection.recovery.unreachable.desc"
        }
    }

    private var primaryActionTitle: LocalizedStringKey {
        switch effectiveIssueKind {
        case .keychainBlocked:
            isLocalHost ? "connection.recovery.action.repair_local" : "connection.recovery.action.try_again"
        case .pairingRequired:
            isLocalHost ? "connection.recovery.action.reconnect_local" : "connection.recovery.action.pair_again"
        case .localServiceStopped:
            "connection.recovery.action.start_service"
        case .hostUnreachable:
            "connection.recovery.action.try_again"
        }
    }

    @ViewBuilder
    private var primaryActionIconView: some View {
        switch effectiveIssueKind {
        case .keychainBlocked:
            Image(systemName: isLocalHost ? "wrench.and.screwdriver" : "arrow.clockwise")
        case .pairingRequired:
            Image(systemName: isLocalHost ? "arrow.triangle.2.circlepath" : "link.badge.plus")
        case .localServiceStopped:
            Image(systemName: "play.fill")
        case .hostUnreachable:
            Image(systemName: "arrow.clockwise")
        }
    }

    private var showsSecondaryRetryRow: Bool {
        isLocalHost && (effectiveIssueKind == .keychainBlocked || effectiveIssueKind == .localServiceStopped)
    }

    private func triggerRetryOnly() {
        guard !isPerformingPrimary else { return }
        isPerformingPrimary = true
        actionFeedbackError = nil
        Task {
            defer { isPerformingPrimary = false }
            await onRetry()
        }
    }

    private func triggerPrimaryAction() {
        guard !isPerformingPrimary else { return }
        if effectiveIssueKind == .pairingRequired && !isLocalHost {
            onPairMachine()
            return
        }
        isPerformingPrimary = true
        actionFeedbackError = nil
        Task {
            defer { isPerformingPrimary = false }
            do {
                switch effectiveIssueKind {
                case .keychainBlocked where isLocalHost, .pairingRequired where isLocalHost:
                    try await MacLocalHostRecovery.shared.repairLocalConnection(host: host, appModel: appModel)
                    await onRetry()
                case .localServiceStopped where isLocalHost:
                    if await MacHostCommand.locateCorral() == nil {
                        onPairMachine()
                        return
                    }
                    try await MacLocalHostRecovery.shared.startLocalServiceAndReconnect(
                        host: host,
                        appModel: appModel
                    )
                    await onRetry()
                default:
                    await onRetry()
                }
            } catch {
                actionFeedbackError = ConnectionFailureMessage.text(for: error)
            }
        }
    }
}

/// Calm initial connection progress placeholder shown while the first
/// handshake is in flight and no cached session panes are open yet.
struct MacConnectingWorkspaceView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    let hostName: String

    var body: some View {
        VStack(spacing: Space.md * interfaceScale) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 56 * interfaceScale, height: 56 * interfaceScale)
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14),
                        radius: 12 * interfaceScale,
                        y: 4 * interfaceScale
                    )
                    .accessibilityHidden(true)
            }
            HStack(spacing: Space.sm * interfaceScale) {
                ProgressView()
                    .controlSize(.small)
                Text(String(format: String(localized: "connection.recovery.connecting_host"), hostName))
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
        .padding(Space.xxl * interfaceScale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MacRecoverySecondaryRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    let icon: String
    let title: LocalizedStringKey
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.sm * interfaceScale) {
                Image(systemName: icon)
                    .interfaceFont(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovering ? Palette.inkPrimary : Palette.inkSecondary)
                    .frame(width: 16 * interfaceScale)
                Text(title)
                    .interfaceFont(.system(size: 13))
                    .foregroundStyle(isHovering ? Palette.inkHeading : Palette.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: Space.sm * interfaceScale)
                Image(systemName: "chevron.right")
                    .interfaceFont(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary)
            }
            .padding(.horizontal, Space.sm * interfaceScale)
            .padding(.vertical, 7 * interfaceScale)
            .background(
                Color.primary.opacity(isHovering ? (colorScheme == .dark ? 0.06 : 0.045) : 0),
                in: RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

private struct MacConnectionDetailsSheet: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let host: HostInfo
    let issueKind: ConnectionIssueKind
    let detailMessage: String
    let isLocalHost: Bool
    let onOpenMachineSettings: () -> Void
    let onOpenPairing: () -> Void

    @State private var copiedError = false
    @State private var copiedCommand = false

    private var helperCommand: String {
        issueKind == .pairingRequired ? "corral remote pair" : "corral remote status"
    }

    private var routeSummary: String {
        let hasRelay = !(host.relayURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isLocalHost {
            return String(localized: "connection.details.route.this_mac")
        }
        return hasRelay
            ? String(localized: "connection.details.route.lan_and_relay")
            : String(localized: "connection.details.route.lan_only")
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 20 * interfaceScale, style: .continuous)
        let wellShape = ConcentricRectangle(
            corners: .concentric(minimum: .fixed(Radius.sm * interfaceScale)),
            isUniform: true
        )

        VStack(alignment: .leading, spacing: Space.lg * interfaceScale) {
            HStack(spacing: Space.sm * interfaceScale) {
                Text("connection.details.title")
                    .interfaceFont(.title3.weight(.semibold))
                Spacer(minLength: Space.sm * interfaceScale)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .interfaceFont(.title3)
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                .keyboardShortcut(.cancelAction)
                .help(Text("action.close"))
                .accessibilityLabel(Text("action.close"))
            }

            VStack(alignment: .leading, spacing: Space.md * interfaceScale) {
                HStack {
                    Text("connection.details.machine")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: host.displayName)
                        .fontWeight(.medium)
                }
                .interfaceFont(.callout)

                HStack {
                    Text("connection.details.route")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: routeSummary)
                        .foregroundStyle(.secondary)
                }
                .interfaceFont(.callout)

                Divider()

                VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                    HStack {
                        Text("connection.details.diagnostic")
                            .interfaceFont(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(detailMessage, forType: .string)
                            copiedError = true
                        } label: {
                            Label(
                                copiedError ? "action.copied" : "action.copy",
                                systemImage: copiedError ? "checkmark" : "doc.on.doc"
                            )
                            .interfaceFont(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                    }

                    Text(verbatim: detailMessage)
                        .interfaceFont(.callout.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .interfacePadding(Space.sm)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04),
                            in: wellShape
                        )
                        .overlay(
                            wellShape.stroke(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.08), lineWidth: 0.5)
                        )
                }

                if !isLocalHost || issueKind == .pairingRequired {
                    VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                        Text("connection.details.host_check")
                            .interfaceFont(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        HStack(spacing: Space.sm * interfaceScale) {
                            Text(verbatim: helperCommand)
                                .interfaceFont(.callout.monospaced())
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(helperCommand, forType: .string)
                                copiedCommand = true
                            } label: {
                                Image(systemName: copiedCommand ? "checkmark" : "doc.on.doc")
                                    .interfaceFont(.callout.weight(.medium))
                                    .foregroundStyle(copiedCommand ? Palette.accent : .secondary)
                            }
                            .buttonStyle(.plain)
                            .help(Text(copiedCommand ? "action.copied" : "action.copy"))
                        }
                        .interfacePadding(.horizontal, Space.md)
                        .interfacePadding(.vertical, Space.sm)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04),
                            in: wellShape
                        )
                        .overlay(
                            wellShape.stroke(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.08), lineWidth: 0.5)
                        )
                    }
                }
            }
            .interfacePadding(Space.md)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: cardShape
            )
            .overlay(
                cardShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.5)
            )
            .containerShape(cardShape)

            HStack(spacing: Space.sm * interfaceScale) {
                Button("mac.machine_settings", action: onOpenMachineSettings)
                    .buttonStyle(.bordered)
                Button("connection.recovery.action.pair_again", action: onOpenPairing)
                    .buttonStyle(.bordered)
                Spacer()
                Button("action.close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.accent)
            }
        }
        .interfacePadding(Space.xl)
        .fixedSize(horizontal: false, vertical: true)
    }
}
