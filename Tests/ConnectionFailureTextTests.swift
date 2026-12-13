import Foundation
import XCTest
@testable import Corral

final class ConnectionFailureTextTests: XCTestCase {
    func testKeychainFailuresGetRecoveryCopy() {
        XCTAssertEqual(ConnectionFailureText.copy(for: HostKeychainError.invalidKeyLength), .keychainUnavailable)
        XCTAssertEqual(ConnectionFailureText.copy(for: HostKeychainError.keychainReadFailed(-25293)), .keychainUnavailable)
        XCTAssertEqual(ConnectionFailureText.copy(for: HostKeychainError.keychainWriteFailed(-34018)), .keychainUnavailable)
    }

    func testOrdinaryErrorsKeepTheirOwnText() {
        struct PlainError: Error {}
        XCTAssertNil(ConnectionFailureText.copy(for: PlainError()))
    }

    func testPairingRejectionDetection() {
        XCTAssertTrue(ConnectionFailureText.isPairingRejected(RemoteClient.ConnectionError.pairingRequired))
        XCTAssertTrue(ConnectionFailureText.isPairingRejected(RemoteCallError(code: "unauthorized", message: "not paired", hint: "")))
        XCTAssertTrue(ConnectionFailureText.isPairingRejected(RemoteClient.ConnectionError.handshakeFailed("v3 后量子握手确认失败")))
        XCTAssertFalse(ConnectionFailureText.isPairingRejected(RemoteClient.ConnectionError.timeout))
    }

    func testConnectionIssueClassificationCoversAllScenarios() {
        XCTAssertEqual(
            ConnectionFailureText.classify(
                errorMessage: "Keychain access failed. Reopen Corral.",
                isLocalHost: true
            ),
            .keychainBlocked
        )
        XCTAssertEqual(
            ConnectionFailureText.classify(
                errorMessage: "钥匙串访问失败，请重新打开 Corral。",
                isLocalHost: false
            ),
            .keychainBlocked
        )
        XCTAssertEqual(
            ConnectionFailureText.classify(
                errorMessage: "Pairing is no longer valid. Pair with this computer again.",
                isLocalHost: false
            ),
            .pairingRequired
        )
        XCTAssertEqual(
            ConnectionFailureText.classify(
                errorMessage: "配对已失效，请重新与这台电脑配对。",
                isLocalHost: true
            ),
            .pairingRequired
        )
        XCTAssertEqual(
            ConnectionFailureText.classify(
                errorMessage: "The computer didn't respond in time",
                isLocalHost: true
            ),
            .localServiceStopped
        )
        XCTAssertEqual(
            ConnectionFailureText.classify(
                errorMessage: "The computer didn't respond in time",
                isLocalHost: false
            ),
            .hostUnreachable
        )
    }
}
