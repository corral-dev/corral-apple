import SwiftUI

/// Session-list connection status: one caption line in the first group header
/// or compact machine switcher footer (status dot + concise status text).
struct ConnectionBanner: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let state: AppModel.ConnectionState
    var transport: ConnectionTransport?
    var compact: Bool = false
    var isLocalHost: Bool = false

    var body: some View {
        HStack(spacing: (compact ? 5 : Space.sm) * interfaceScale) {
            Circle()
                .fill(dotColor)
                .interfaceFrame(width: TouchTarget.attentionDot, height: TouchTarget.attentionDot)
                .accessibilityHidden(true)

            statusText
                .interfaceFont(Typography.connection)
                .foregroundStyle(Color.secondary)
                .lineLimit(compact || !dynamicTypeSize.isAccessibilitySize ? 1 : nil)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: !compact)

            if !compact {
                Spacer(minLength: 0)
            }
            if showsProgress {
                ProgressView()
                    .interfaceControlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var statusText: Text {
        if case let .failed(message) = state {
            if compact {
                let kind = ConnectionFailureText.classify(
                    errorMessage: message,
                    isLocalHost: isLocalHost,
                    keychainFailedCopy: String(localized: "connection.keychain_failed"),
                    pairingRequiredCopy: String(localized: "error.pairing_required")
                )
                switch kind {
                case .keychainBlocked:
                    return Text("connection.compact.keychain")
                case .pairingRequired:
                    return Text("connection.compact.pairing")
                case .localServiceStopped:
                    return Text("connection.compact.service_stopped")
                case .hostUnreachable:
                    return Text("connection.failed")
                }
            }
            return Text(message)
        }
        return Text(statusLabel)
    }

    private var showsProgress: Bool {
        switch state {
        case .connecting, .reconnecting: true
        default: false
        }
    }

    private var dotColor: Color {
        switch state {
        case .connected: Palette.attentionWorking
        case .connecting, .reconnecting: Palette.attentionWaiting
        case .failed: Palette.attentionUnread
        case .disconnected: Color.secondary
        }
    }

    private var statusLabel: LocalizedStringKey {
        switch state {
        case .connected:
            switch transport {
            case .local: "connection.connected_local"
            case .p2p: "connection.connected_p2p"
            case .relay: "connection.connected_relay"
            case nil: "connection.connected"
            }
        case .connecting: "connection.connecting"
        case .reconnecting: "connection.reconnecting"
        case .failed: "connection.failed"
        case .disconnected: "connection.disconnected"
        }
    }
}
