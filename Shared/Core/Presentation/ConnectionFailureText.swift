import Foundation

/// Structured classification of unresolved connection faults for recovery UI.
nonisolated enum ConnectionIssueKind: String, Sendable, Equatable {
    case keychainBlocked
    case pairingRequired
    case localServiceStopped
    case hostUnreachable
}

/// Which failures must be replaced by their own recovery copy, and how connection
/// faults map to actionable recovery guidance across macOS and iOS.
///
/// `Security` failures bridge to `NSError` descriptions such as
/// "The operation couldn't be completed. (Corral.HostKeychainError error 1.)";
/// the numeric `OSStatus` is useful in logs but not to a user.
nonisolated enum ConnectionFailureText {
    enum Copy: Sendable, Equatable {
        case keychainUnavailable
    }

    /// `nil` means the error's own description is already user-facing.
    static func copy(for error: Error) -> Copy? {
        error is HostKeychainError ? .keychainUnavailable : nil
    }

    /// True when the host rejected the client's device identity because pairing
    /// was revoked, reset, or superseded by a fresh device keypair.
    static func isPairingRejected(_ error: any Error) -> Bool {
        if let connError = error as? RemoteClient.ConnectionError {
            switch connError {
            case .pairingRequired, .handshakeRejectedByPeer:
                return true
            case let .handshakeFailed(message):
                return message.contains("后量子握手确认失败")
            default:
                return false
            }
        }
        if let callError = error as? RemoteCallError {
            return callError.code == "unauthorized"
        }
        return false
    }

    /// Classifies an unresolved connection error string into one of four
    /// user-actionable recovery scenarios.
    static func classify(
        errorMessage: String?,
        isLocalHost: Bool,
        keychainFailedCopy: String = "Keychain access failed. Reopen Corral.",
        pairingRequiredCopy: String = "Pairing is no longer valid. Pair with this computer again."
    ) -> ConnectionIssueKind {
        let trimmed = (errorMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if trimmed == keychainFailedCopy
                || trimmed.localizedCaseInsensitiveContains("keychain")
                || trimmed.contains("钥匙串")
                || trimmed.contains("キーチェーン") {
                return .keychainBlocked
            }
            if trimmed == pairingRequiredCopy
                || trimmed.localizedCaseInsensitiveContains("pairing is no longer valid")
                || trimmed.localizedCaseInsensitiveContains("pair with this computer again")
                || trimmed.contains("配对已失效")
                || trimmed.contains("重新与这台电脑配对")
                || trimmed.contains("ペアリングが無効") {
                return .pairingRequired
            }
        }
        return isLocalHost ? .localServiceStopped : .hostUnreachable
    }
}
