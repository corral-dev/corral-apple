import Darwin
import Foundation
import os
import Security

nonisolated enum HostKeychainError: Error, Sendable {
    case invalidKeyLength
    case keychainReadFailed(OSStatus)
    case keychainWriteFailed(OSStatus)
    case missingAccessGroup
}

/// Keychain 共享读写：设备私钥与开发机公钥，供主 App 与通知服务扩展共用。
///
/// access group 来自主 target Info.plist 的 `CorralKeychainAccessGroup`
///（Xcode 以 `$(AppIdentifierPrefix)$(CORRAL_KEYCHAIN_GROUP)` 展开，与各
/// target entitlements 里的 keychain-access-groups 保持一致）。Swift 里不
/// 写死任何团队前缀，也不写 `$(...)` 字面量：取不到、为空或未展开时直接
/// 抛 `missingAccessGroup`，绝不回退到无 group 的默认钥匙串分区。
nonisolated enum HostKeychain {
    /// Build-expanded keychain access group shared with the notification extension.
    /// Missing, empty or unresolved values fail closed: callers never read from
    /// or write to the default keychain group.
    static var accessGroup: String {
        get throws {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "CorralKeychainAccessGroup") as? String,
                  !group.isEmpty,
                  !group.contains("$") else {
                throw HostKeychainError.missingAccessGroup
            }
            return group
        }
    }
    static let deviceService = "sh.corral.device.identity"
    static let deviceAccount = "x25519"
    static let deviceMLDSA65Account = "mldsa65"
    static let hostService = "sh.corral.host.public"
    static let notificationSoundService = "sh.corral.notification.sound"
    static let notificationSoundAccount = "preset"

    /// Process-local cache for the immutable device X25519 private key so repeated
    /// or post-preload reads never block MainActor on securityd IPC.
    private static let cachedDeviceKey = OSAllocatedUnfairLock<Data?>(initialState: nil)
    private static let cachedDeviceMLDSA65Seed = OSAllocatedUnfairLock<Data?>(initialState: nil)

    static func preloadDevicePrivateKey() {
        if cachedDeviceKey.withLock({ $0 != nil }) { return }
        if let key = try? readDevicePrivateKey() {
            cachedDeviceKey.withLock { $0 = key }
        }
    }

    static func readDevicePrivateKey() throws -> Data? {
        if let cached = cachedDeviceKey.withLock({ $0 }) {
            return cached
        }
        let data = try readGeneric(service: deviceService, account: deviceAccount)
        guard data == nil || data?.count == 32 else {
            throw HostKeychainError.invalidKeyLength
        }
        if let data {
            cachedDeviceKey.withLock { $0 = data }
        }
        return data
    }

    static func saveDevicePrivateKey(_ key: Data) throws {
        guard key.count == 32 else { throw HostKeychainError.invalidKeyLength }
        try saveGeneric(service: deviceService, account: deviceAccount, data: key)
        cachedDeviceKey.withLock { $0 = key }
    }

    static func readDeviceMLDSA65Seed() throws -> Data? {
        if let cached = cachedDeviceMLDSA65Seed.withLock({ $0 }) {
            return cached
        }
        let data = try readGeneric(service: deviceService, account: deviceMLDSA65Account)
        guard data == nil || data?.count == 32 else {
            throw HostKeychainError.invalidKeyLength
        }
        if let data {
            cachedDeviceMLDSA65Seed.withLock { $0 = data }
        }
        return data
    }

    static func saveDeviceMLDSA65Seed(_ seed: Data) throws {
        guard seed.count == 32 else { throw HostKeychainError.invalidKeyLength }
        try saveGeneric(service: deviceService, account: deviceMLDSA65Account, data: seed)
        cachedDeviceMLDSA65Seed.withLock { $0 = seed }
    }

    static func saveHostPublicKey(hostID: String, publicKey: Data) throws {
        guard publicKey.count == 32 else { throw HostKeychainError.invalidKeyLength }
        try saveGeneric(service: hostService, account: hostID, data: publicKey)
    }

    static func readHostPublicKey(hostID: String) throws -> Data? {
        try readGeneric(service: hostService, account: hostID)
    }

    /// Device-local preference, not a secret: Keychain is the only store the
    /// notification extension shares with the app (no App Group).
    static func readNotificationSound() -> String? {
        (try? readGeneric(service: notificationSoundService, account: notificationSoundAccount))
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    static func saveNotificationSound(_ value: String) throws {
        try saveGeneric(service: notificationSoundService, account: notificationSoundAccount, data: Data(value.utf8))
    }

    static func removeHostPublicKey(hostID: String) {
        #if os(macOS)
        if !_MacDualTrackSecretStore.supportsDataProtectionKeychain {
            _MacDualTrackSecretStore.delete(service: hostService, account: hostID)
            return
        }
        #endif
        guard let query = try? scoped([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: hostService,
            kSecAttrAccount as String: hostID,
        ]) else {
            // Fail closed without throwing: never delete from the default
            // group when the shared group is unconfigured. Loud in Debug.
            assertionFailure("CorralKeychainAccessGroup missing or unresolved")
            return
        }
        SecItemDelete(query as CFDictionary)
    }

    private static func readGeneric(service: String, account: String) throws -> Data? {
        #if os(macOS)
        if !_MacDualTrackSecretStore.supportsDataProtectionKeychain {
            return _MacDualTrackSecretStore.readData(service: service, account: account)
        }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(try scoped(query) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw HostKeychainError.keychainReadFailed(status)
        }
        return data
    }

    private static func saveGeneric(service: String, account: String, data: Data) throws {
        #if os(macOS)
        if !_MacDualTrackSecretStore.supportsDataProtectionKeychain {
            try _MacDualTrackSecretStore.writeData(data, service: service, account: account)
            return
        }
        #endif
        let query = try scoped([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ])
        let attributes = writeAttributes(data)
        var status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw HostKeychainError.keychainWriteFailed(status)
        }
    }

    /// iOS shares items with the notification extension through the team access
    /// group. Data Protection Keychain is used when the binary carries
    /// `keychain-access-groups` or `com.apple.application-identifier`; unsigned
    /// or direct-download macOS builds fall back to an owner-only file store.
    private static func scoped(_ query: [String: Any]) throws -> [String: Any] {
        var query = query
        query[kSecUseDataProtectionKeychain as String] = true
        #if os(iOS)
        query[kSecAttrAccessGroup as String] = try accessGroup
        #endif
        return query
    }

    private static func writeAttributes(_ data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
    }
}

#if os(macOS)
private nonisolated enum _MacDualTrackSecretStore {
    private static let lock = NSLock()
    /// Mac client secrets live under `~/.config/corral-mac/` (owner-only `0o700`),
    /// separate from CLI-owned `~/.config/corral/`.
    private static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("corral-mac", isDirectory: true)
            .appendingPathComponent("host-keychain.json", isDirectory: false)
    }

    /// Legacy fallback path for seamless one-time migration from earlier builds.
    private static var legacyFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("corral", isDirectory: true)
            .appendingPathComponent("host-keychain.json", isDirectory: false)
    }

    static let supportsDataProtectionKeychain: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else {
            return false
        }
        let hasGroups = (entitlements["keychain-access-groups"] as? [String])?.isEmpty == false
        let hasAppID = (entitlements["com.apple.application-identifier"] as? String)?.isEmpty == false
        return hasGroups || hasAppID
    }()

    private static func key(_ service: String, _ account: String) -> String {
        "\(service)::__::\(account)"
    }

    private static func loadDictLocked() -> [String: String] {
        if let data = try? Data(contentsOf: fileURL),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            return dict
        }
        if let data = try? Data(contentsOf: legacyFileURL),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            try? saveDictLocked(dict)
            return dict
        }
        return [:]
    }

    private static func saveDictLocked(_ dict: [String: String]) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(dict)
        let tmpURL = dir.appendingPathComponent(".host-keychain.\(UUID().uuidString).tmp", isDirectory: false)
        let fd = Darwin.open(tmpURL.path, O_CREAT | O_WRONLY | O_TRUNC | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        do {
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < rawBuf.count {
                    let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    written += n
                }
            }
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
        } catch {
            _ = Darwin.close(fd)
            _ = Darwin.unlink(tmpURL.path)
            throw error
        }
        if Darwin.rename(tmpURL.path, fileURL.path) != 0 {
            let err = errno
            _ = Darwin.unlink(tmpURL.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
    }

    static func readData(service: String, account: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let b64 = loadDictLocked()[key(service, account)] else { return nil }
        return Data(base64Encoded: b64)
    }

    static func writeData(_ data: Data, service: String, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        var dict = loadDictLocked()
        dict[key(service, account)] = data.base64EncodedString()
        try saveDictLocked(dict)
    }

    static func delete(service: String, account: String) {
        lock.lock(); defer { lock.unlock() }
        var dict = loadDictLocked()
        guard dict.removeValue(forKey: key(service, account)) != nil else { return }
        try? saveDictLocked(dict)
    }
}
#endif
