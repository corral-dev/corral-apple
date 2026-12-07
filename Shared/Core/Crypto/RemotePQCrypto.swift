import CryptoKit
import Foundation

/// Post-quantum application-layer E2EE protocol (`corral/remote/v3`) matching Rust `corral_remote::pq_crypto`.
///
/// Combines:
/// - **X-Wing** (`CryptoKit.XWingMLKEM768X25519`, `draft-connolly-cfrg-xwing-kem`):
///   1216-byte public key (`ML-KEM-768 || X25519`), 1120-byte ciphertext, 32-byte shared secret.
/// - **ML-DSA-65** (`CryptoKit.MLDSA65`, FIPS 204):
///   1952-byte public key, 3309-byte signature for mutual host/device identity authentication.
/// - **HKDF-SHA256 + ChaCha20-Poly1305** (`RemoteHKDF` + `SecureChannel`) for bidirectional framing.

nonisolated enum RemotePQCryptoError: Error, Sendable, Equatable {
    case invalidKeyLength(String)
    case invalidCiphertextLength
    case invalidNonceLength
    case invalidSignatureLength
    case invalidSignature(String)
    case kemFailed(String)
    case signingFailed(String)
}

nonisolated enum RemotePQCryptoConstants {
    static let xwingPublicKeyLength = 1216
    static let xwingCiphertextLength = 1120
    static let xwingSharedSecretLength = 32

    static let mldsa65SeedLength = 32
    static let mldsa65PublicKeyLength = 1952
    static let mldsa65SignatureLength = 3309

    static let nonceLength = 32

    static let infoV3D2H = Data("corral/remote/v3 d2h".utf8)
    static let infoV3H2D = Data("corral/remote/v3 h2d".utf8)
    static let infoV3HostAuth = Data("corral/remote/v3 host-auth".utf8)
    static let infoV3DevAuth = Data("corral/remote/v3 dev-auth".utf8)

    static let v3HelloTag: UInt8 = 0x03
    static let v3DeviceInitLength = 1 + 32 + 32
    static let v3HostHelloLength = 1 + xwingPublicKeyLength + mldsa65SignatureLength
    static let v3DeviceFinishLength = 1 + mldsa65PublicKeyLength + xwingCiphertextLength + mldsa65SignatureLength
    static let v3HostAckLength = 1
}

@available(iOS 26.0, macOS 26.0, *)
nonisolated struct RemoteMLDSA65Identity: @unchecked Sendable {
    private let privateKey: MLDSA65.PrivateKey

    init() throws {
        do {
            self.privateKey = try MLDSA65.PrivateKey()
        } catch {
            throw RemotePQCryptoError.signingFailed("Failed to generate ML-DSA-65 identity: \(error)")
        }
    }

    init(seedRepresentation: Data, publicKey: MLDSA65.PublicKey? = nil) throws {
        guard seedRepresentation.count == RemotePQCryptoConstants.mldsa65SeedLength else {
            throw RemotePQCryptoError.invalidKeyLength("ML-DSA-65 seed must be 32 bytes")
        }
        do {
            self.privateKey = try MLDSA65.PrivateKey(seedRepresentation: seedRepresentation, publicKey: publicKey)
        } catch {
            throw RemotePQCryptoError.signingFailed("Failed to load ML-DSA-65 seed: \(error)")
        }
    }

    var seedRepresentation: Data {
        privateKey.seedRepresentation
    }

    var publicKeyBytes: Data {
        privateKey.publicKey.rawRepresentation
    }

    func sign(_ message: Data) throws -> Data {
        do {
            return try privateKey.signature(for: message)
        } catch {
            throw RemotePQCryptoError.signingFailed("ML-DSA-65 signing failed: \(error)")
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
nonisolated struct RemotePQDeviceResponse: @unchecked Sendable {
    let xwingCiphertext: Data
    let deviceSignature: Data
    let channel: SecureChannel
}

@available(iOS 26.0, macOS 26.0, *)
nonisolated struct RemotePQHostHello: Sendable, Equatable {
    let hostXWingPublicKey: Data
    let hostSignature: Data
}

@available(iOS 26.0, macOS 26.0, *)
nonisolated final class RemotePQHostHandshake: @unchecked Sendable {
    private let xwingPrivateKey: XWingMLKEM768X25519.PrivateKey
    let hostXWingPublicKey: Data
    let deviceNonce: Data

    private init(
        xwingPrivateKey: XWingMLKEM768X25519.PrivateKey,
        deviceNonce: Data
    ) {
        self.xwingPrivateKey = xwingPrivateKey
        self.hostXWingPublicKey = xwingPrivateKey.publicKey.rawRepresentation
        self.deviceNonce = deviceNonce
    }

    static func initiate(
        hostIdentity: RemoteMLDSA65Identity,
        deviceNonce: Data
    ) throws -> (handshake: RemotePQHostHandshake, hello: RemotePQHostHello) {
        guard deviceNonce.count == RemotePQCryptoConstants.nonceLength else {
            throw RemotePQCryptoError.invalidNonceLength
        }
        let xwingKey: XWingMLKEM768X25519.PrivateKey
        do {
            xwingKey = try XWingMLKEM768X25519.PrivateKey.generate()
        } catch {
            throw RemotePQCryptoError.kemFailed("X-Wing keygen failed: \(error)")
        }
        let handshake = RemotePQHostHandshake(xwingPrivateKey: xwingKey, deviceNonce: deviceNonce)
        let transcript = RemotePQCrypto.hostAuthTranscript(
            hostXWingPublicKey: handshake.hostXWingPublicKey,
            deviceNonce: deviceNonce
        )
        let signature = try hostIdentity.sign(transcript)
        return (
            handshake,
            RemotePQHostHello(hostXWingPublicKey: handshake.hostXWingPublicKey, hostSignature: signature)
        )
    }

    func finalize(
        deviceMLDSA65PublicKey: Data,
        xwingCiphertext: Data,
        deviceSignature: Data
    ) throws -> SecureChannel {
        guard xwingCiphertext.count == RemotePQCryptoConstants.xwingCiphertextLength else {
            throw RemotePQCryptoError.invalidCiphertextLength
        }
        let transcript = RemotePQCrypto.deviceAuthTranscript(
            hostXWingPublicKey: hostXWingPublicKey,
            xwingCiphertext: xwingCiphertext,
            deviceNonce: deviceNonce
        )
        try RemotePQCrypto.verifyMLDSA65(
            publicKeyBytes: deviceMLDSA65PublicKey,
            message: transcript,
            signature: deviceSignature,
            label: "device"
        )

        let sharedSecretKey: SymmetricKey
        do {
            sharedSecretKey = try xwingPrivateKey.decapsulate(xwingCiphertext)
        } catch {
            throw RemotePQCryptoError.kemFailed("X-Wing decapsulation failed: \(error)")
        }
        let sharedSecret = sharedSecretKey.withUnsafeBytes { Data($0) }
        let (d2h, h2d) = RemotePQCrypto.deriveV3ChannelKeys(
            sharedSecret: sharedSecret,
            hostXWingPublicKey: hostXWingPublicKey,
            xwingCiphertext: xwingCiphertext,
            deviceNonce: deviceNonce
        )
        let peerDigest = RemotePQCrypto.peerIDDigest(mldsa65PublicKey: deviceMLDSA65PublicKey)
        // Host transmits on h2d and receives on d2h.
        return SecureChannel(sendKey: h2d, recvKey: d2h, peerStaticPublic: peerDigest)
    }
}

@available(iOS 26.0, macOS 26.0, *)
nonisolated enum RemotePQCrypto {
    static func hostAuthTranscript(hostXWingPublicKey: Data, deviceNonce: Data) -> Data {
        var data = Data()
        data.reserveCapacity(
            RemotePQCryptoConstants.infoV3HostAuth.count
                + hostXWingPublicKey.count
                + deviceNonce.count
        )
        data.append(RemotePQCryptoConstants.infoV3HostAuth)
        data.append(hostXWingPublicKey)
        data.append(deviceNonce)
        return data
    }

    static func deviceAuthTranscript(
        hostXWingPublicKey: Data,
        xwingCiphertext: Data,
        deviceNonce: Data
    ) -> Data {
        var data = Data()
        data.reserveCapacity(
            RemotePQCryptoConstants.infoV3DevAuth.count
                + hostXWingPublicKey.count
                + xwingCiphertext.count
                + deviceNonce.count
        )
        data.append(RemotePQCryptoConstants.infoV3DevAuth)
        data.append(hostXWingPublicKey)
        data.append(xwingCiphertext)
        data.append(deviceNonce)
        return data
    }

    static func peerIDDigest(mldsa65PublicKey: Data) -> Data {
        Data(SHA256.hash(data: mldsa65PublicKey))
    }

    static func deriveV3ChannelKeys(
        sharedSecret: Data,
        hostXWingPublicKey: Data,
        xwingCiphertext: Data,
        deviceNonce: Data
    ) -> (d2h: Data, h2d: Data) {
        var saltInput = Data()
        saltInput.reserveCapacity(hostXWingPublicKey.count + xwingCiphertext.count + deviceNonce.count)
        saltInput.append(hostXWingPublicKey)
        saltInput.append(xwingCiphertext)
        saltInput.append(deviceNonce)
        let salt = Data(SHA256.hash(data: saltInput))

        let d2h = RemoteHKDF.derive(
            ikm: sharedSecret,
            salt: salt,
            info: RemotePQCryptoConstants.infoV3D2H
        )
        let h2d = RemoteHKDF.derive(
            ikm: sharedSecret,
            salt: salt,
            info: RemotePQCryptoConstants.infoV3H2D
        )
        return (d2h, h2d)
    }

    static func verifyMLDSA65(
        publicKeyBytes: Data,
        message: Data,
        signature: Data,
        label: String = "peer"
    ) throws {
        guard publicKeyBytes.count == RemotePQCryptoConstants.mldsa65PublicKeyLength else {
            throw RemotePQCryptoError.invalidKeyLength("\(label) ML-DSA-65 public key must be 1952 bytes")
        }
        guard signature.count == RemotePQCryptoConstants.mldsa65SignatureLength else {
            throw RemotePQCryptoError.invalidSignatureLength
        }
        let publicKey: MLDSA65.PublicKey
        do {
            publicKey = try MLDSA65.PublicKey(rawRepresentation: publicKeyBytes)
        } catch {
            throw RemotePQCryptoError.invalidKeyLength("Invalid \(label) ML-DSA-65 public key: \(error)")
        }
        guard publicKey.isValidSignature(signature, for: message) else {
            throw RemotePQCryptoError.invalidSignature("\(label) ML-DSA-65 signature verification failed")
        }
    }

    static func deviceRespond(
        deviceIdentity: RemoteMLDSA65Identity,
        hostMLDSA65PublicKey: Data,
        hostXWingPublicKey: Data,
        hostSignature: Data,
        deviceNonce: Data
    ) throws -> RemotePQDeviceResponse {
        guard deviceNonce.count == RemotePQCryptoConstants.nonceLength else {
            throw RemotePQCryptoError.invalidNonceLength
        }
        guard hostXWingPublicKey.count == RemotePQCryptoConstants.xwingPublicKeyLength else {
            throw RemotePQCryptoError.invalidKeyLength("Host X-Wing public key must be 1216 bytes")
        }

        let hostTranscript = hostAuthTranscript(
            hostXWingPublicKey: hostXWingPublicKey,
            deviceNonce: deviceNonce
        )
        try verifyMLDSA65(
            publicKeyBytes: hostMLDSA65PublicKey,
            message: hostTranscript,
            signature: hostSignature,
            label: "host"
        )

        let encapsulation: KEM.EncapsulationResult
        do {
            let xwingPublic = try XWingMLKEM768X25519.PublicKey(rawRepresentation: hostXWingPublicKey)
            encapsulation = try xwingPublic.encapsulate()
        } catch {
            throw RemotePQCryptoError.kemFailed("X-Wing encapsulation failed: \(error)")
        }

        let ciphertext = encapsulation.encapsulated
        let sharedSecret = encapsulation.sharedSecret.withUnsafeBytes { Data($0) }

        let devTranscript = deviceAuthTranscript(
            hostXWingPublicKey: hostXWingPublicKey,
            xwingCiphertext: ciphertext,
            deviceNonce: deviceNonce
        )
        let deviceSignature = try deviceIdentity.sign(devTranscript)

        let (d2h, h2d) = deriveV3ChannelKeys(
            sharedSecret: sharedSecret,
            hostXWingPublicKey: hostXWingPublicKey,
            xwingCiphertext: ciphertext,
            deviceNonce: deviceNonce
        )
        let peerDigest = peerIDDigest(mldsa65PublicKey: hostMLDSA65PublicKey)
        // Device transmits on d2h and receives on h2d.
        let channel = SecureChannel(sendKey: d2h, recvKey: h2d, peerStaticPublic: peerDigest)
        return RemotePQDeviceResponse(
            xwingCiphertext: ciphertext,
            deviceSignature: deviceSignature,
            channel: channel
        )
    }

    static func generateNonce() -> Data {
        var bytes = Data(count: RemotePQCryptoConstants.nonceLength)
        _ = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, RemotePQCryptoConstants.nonceLength, $0.baseAddress!) }
        return bytes
    }

    static func encodeV3DeviceInit(deviceStaticID: Data, deviceNonce: Data) throws -> Data {
        guard deviceStaticID.count == 32 else {
            throw RemotePQCryptoError.invalidKeyLength("Device static routing key must be 32 bytes")
        }
        guard deviceNonce.count == RemotePQCryptoConstants.nonceLength else {
            throw RemotePQCryptoError.invalidNonceLength
        }
        var out = Data(capacity: RemotePQCryptoConstants.v3DeviceInitLength)
        out.append(RemotePQCryptoConstants.v3HelloTag)
        out.append(deviceStaticID)
        out.append(deviceNonce)
        return out
    }

    static func decodeV3HostHello(_ payload: Data) throws -> RemotePQHostHello {
        guard payload.count == RemotePQCryptoConstants.v3HostHelloLength,
              payload.first == RemotePQCryptoConstants.v3HelloTag
        else {
            throw RemotePQCryptoError.invalidKeyLength("Invalid v3 host hello payload length")
        }
        let pkStart = payload.index(after: payload.startIndex)
        let pkEnd = payload.index(pkStart, offsetBy: RemotePQCryptoConstants.xwingPublicKeyLength)
        return RemotePQHostHello(
            hostXWingPublicKey: Data(payload[pkStart ..< pkEnd]),
            hostSignature: Data(payload[pkEnd...])
        )
    }

    static func encodeV3DeviceFinish(
        deviceMLDSA65PublicKey: Data,
        xwingCiphertext: Data,
        deviceSignature: Data
    ) throws -> Data {
        guard deviceMLDSA65PublicKey.count == RemotePQCryptoConstants.mldsa65PublicKeyLength else {
            throw RemotePQCryptoError.invalidKeyLength("Device ML-DSA-65 public key must be 1952 bytes")
        }
        guard xwingCiphertext.count == RemotePQCryptoConstants.xwingCiphertextLength else {
            throw RemotePQCryptoError.invalidCiphertextLength
        }
        guard deviceSignature.count == RemotePQCryptoConstants.mldsa65SignatureLength else {
            throw RemotePQCryptoError.invalidSignatureLength
        }
        var out = Data(capacity: RemotePQCryptoConstants.v3DeviceFinishLength)
        out.append(RemotePQCryptoConstants.v3HelloTag)
        out.append(deviceMLDSA65PublicKey)
        out.append(xwingCiphertext)
        out.append(deviceSignature)
        return out
    }

    static func isV3HostAck(_ payload: Data) -> Bool {
        payload.count == RemotePQCryptoConstants.v3HostAckLength
            && payload.first == RemotePQCryptoConstants.v3HelloTag
    }
}
