import CryptoKit
import Foundation
@testable import Corral
import XCTest

final class RemotePQCryptoTests: XCTestCase {
    func testXWingAndMLDSA65MutualHandshakeRoundTrip() throws {
        guard #available(iOS 26.0, macOS 26.0, *) else {
            throw XCTSkip("Requires iOS 26 / macOS 26 CryptoKit X-Wing & ML-DSA-65")
        }

        let hostIdentity = try RemoteMLDSA65Identity()
        let deviceIdentity = try RemoteMLDSA65Identity()
        XCTAssertEqual(hostIdentity.publicKeyBytes.count, RemotePQCryptoConstants.mldsa65PublicKeyLength)
        XCTAssertEqual(deviceIdentity.publicKeyBytes.count, RemotePQCryptoConstants.mldsa65PublicKeyLength)

        let deviceNonce = Data((0 ..< 32).map { UInt8($0 &* 7 &+ 3) })
        let (hostHandshake, hello) = try RemotePQHostHandshake.initiate(
            hostIdentity: hostIdentity,
            deviceNonce: deviceNonce
        )
        XCTAssertEqual(hello.hostXWingPublicKey.count, RemotePQCryptoConstants.xwingPublicKeyLength)
        XCTAssertEqual(hello.hostSignature.count, RemotePQCryptoConstants.mldsa65SignatureLength)

        let response = try RemotePQCrypto.deviceRespond(
            deviceIdentity: deviceIdentity,
            hostMLDSA65PublicKey: hostIdentity.publicKeyBytes,
            hostXWingPublicKey: hello.hostXWingPublicKey,
            hostSignature: hello.hostSignature,
            deviceNonce: deviceNonce
        )
        XCTAssertEqual(response.xwingCiphertext.count, RemotePQCryptoConstants.xwingCiphertextLength)
        XCTAssertEqual(response.deviceSignature.count, RemotePQCryptoConstants.mldsa65SignatureLength)

        let hostChannel = try hostHandshake.finalize(
            deviceMLDSA65PublicKey: deviceIdentity.publicKeyBytes,
            xwingCiphertext: response.xwingCiphertext,
            deviceSignature: response.deviceSignature
        )

        let d2hPlain = Data("device-to-host post-quantum payload".utf8)
        let d2hFrame = try response.channel.encrypt(d2hPlain)
        XCTAssertEqual(try hostChannel.decrypt(d2hFrame), d2hPlain)

        let h2dPlain = Data("host-to-device post-quantum reply".utf8)
        let h2dFrame = try hostChannel.encrypt(h2dPlain)
        XCTAssertEqual(try response.channel.decrypt(h2dFrame), h2dPlain)
    }

    func testTamperedSignaturesAndWrongIdentityRejected() throws {
        guard #available(iOS 26.0, macOS 26.0, *) else {
            throw XCTSkip("Requires iOS 26 / macOS 26 CryptoKit X-Wing & ML-DSA-65")
        }

        let hostIdentity = try RemoteMLDSA65Identity()
        let deviceIdentity = try RemoteMLDSA65Identity()
        let wrongIdentity = try RemoteMLDSA65Identity()
        let deviceNonce = Data(repeating: 0x42, count: 32)

        let (hostHandshake, hello) = try RemotePQHostHandshake.initiate(
            hostIdentity: hostIdentity,
            deviceNonce: deviceNonce
        )

        var badHostSig = hello.hostSignature
        badHostSig[0] ^= 0xFF
        XCTAssertThrowsError(
            try RemotePQCrypto.deviceRespond(
                deviceIdentity: deviceIdentity,
                hostMLDSA65PublicKey: hostIdentity.publicKeyBytes,
                hostXWingPublicKey: hello.hostXWingPublicKey,
                hostSignature: badHostSig,
                deviceNonce: deviceNonce
            )
        )

        let response = try RemotePQCrypto.deviceRespond(
            deviceIdentity: deviceIdentity,
            hostMLDSA65PublicKey: hostIdentity.publicKeyBytes,
            hostXWingPublicKey: hello.hostXWingPublicKey,
            hostSignature: hello.hostSignature,
            deviceNonce: deviceNonce
        )

        XCTAssertThrowsError(
            try hostHandshake.finalize(
                deviceMLDSA65PublicKey: wrongIdentity.publicKeyBytes,
                xwingCiphertext: response.xwingCiphertext,
                deviceSignature: response.deviceSignature
            )
        )

        var badCiphertext = response.xwingCiphertext
        badCiphertext[10] ^= 0x01
        XCTAssertThrowsError(
            try hostHandshake.finalize(
                deviceMLDSA65PublicKey: deviceIdentity.publicKeyBytes,
                xwingCiphertext: badCiphertext,
                deviceSignature: response.deviceSignature
            )
        )
    }

    func testMLDSA65SeedReloadMatchesPublicKey() throws {
        guard #available(iOS 26.0, macOS 26.0, *) else {
            throw XCTSkip("Requires iOS 26 / macOS 26 CryptoKit X-Wing & ML-DSA-65")
        }

        let generated = try RemoteMLDSA65Identity()
        let reloaded = try RemoteMLDSA65Identity(seedRepresentation: generated.seedRepresentation)
        XCTAssertEqual(generated.publicKeyBytes, reloaded.publicKeyBytes)

        let msg = Data("corral/remote/v3 seed check".utf8)
        let sig = try reloaded.sign(msg)
        try RemotePQCrypto.verifyMLDSA65(
            publicKeyBytes: generated.publicKeyBytes,
            message: msg,
            signature: sig,
            label: "seed"
        )
    }

    func testV3WireFrameEncodeDecodeAnd4StepRoundTrip() throws {
        guard #available(iOS 26.0, macOS 26.0, *) else {
            throw XCTSkip("Requires iOS 26 / macOS 26 CryptoKit X-Wing & ML-DSA-65")
        }

        let hostIdentity = try RemoteMLDSA65Identity()
        let deviceIdentity = try RemoteMLDSA65Identity()
        let devStaticID = Data(repeating: 0x11, count: 32)
        let nonce = RemotePQCrypto.generateNonce()

        // Msg 1: 65 B
        let initPayload = try RemotePQCrypto.encodeV3DeviceInit(deviceStaticID: devStaticID, deviceNonce: nonce)
        XCTAssertEqual(initPayload.count, RemotePQCryptoConstants.v3DeviceInitLength)
        XCTAssertEqual(initPayload.first, RemotePQCryptoConstants.v3HelloTag)

        // Msg 2: 4526 B
        let (hostHandshake, hello) = try RemotePQHostHandshake.initiate(hostIdentity: hostIdentity, deviceNonce: nonce)
        var hostHelloPayload = Data([RemotePQCryptoConstants.v3HelloTag])
        hostHelloPayload.append(hello.hostXWingPublicKey)
        hostHelloPayload.append(hello.hostSignature)
        XCTAssertEqual(hostHelloPayload.count, RemotePQCryptoConstants.v3HostHelloLength)
        let decodedHello = try RemotePQCrypto.decodeV3HostHello(hostHelloPayload)
        XCTAssertEqual(decodedHello, hello)

        // Msg 3: 6382 B
        let resp = try RemotePQCrypto.deviceRespond(
            deviceIdentity: deviceIdentity,
            hostMLDSA65PublicKey: hostIdentity.publicKeyBytes,
            hostXWingPublicKey: decodedHello.hostXWingPublicKey,
            hostSignature: decodedHello.hostSignature,
            deviceNonce: nonce
        )
        let finishPayload = try RemotePQCrypto.encodeV3DeviceFinish(
            deviceMLDSA65PublicKey: deviceIdentity.publicKeyBytes,
            xwingCiphertext: resp.xwingCiphertext,
            deviceSignature: resp.deviceSignature
        )
        XCTAssertEqual(finishPayload.count, RemotePQCryptoConstants.v3DeviceFinishLength)

        // Msg 4: 1 B ACK
        XCTAssertTrue(RemotePQCrypto.isV3HostAck(Data([RemotePQCryptoConstants.v3HelloTag])))
        XCTAssertFalse(RemotePQCrypto.isV3HostAck(Data([0x02])))

        let hostChannel = try hostHandshake.finalize(
            deviceMLDSA65PublicKey: deviceIdentity.publicKeyBytes,
            xwingCiphertext: resp.xwingCiphertext,
            deviceSignature: resp.deviceSignature
        )
        let frame = try resp.channel.encrypt(Data("v3-wire-ok".utf8))
        XCTAssertEqual(try hostChannel.decrypt(frame), Data("v3-wire-ok".utf8))
    }
}
