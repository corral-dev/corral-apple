import Foundation

/// One-time migration of Corral-owned `UserDefaults` preferences when upgrading
/// from the legacy `com.x0c.corral` bundle identifier to `com.caozc.corral`.
enum LegacyDefaultsMigration {
    static let legacySuiteName = "com.x0c.corral"
    static let sentinelKey = "corral.legacyDefaultsMigrated.com.x0c.corral"

    /// Copies `corral.*` and `sessions.*` keys from the legacy `com.x0c.corral`
    /// persistent domain into `defaults` once, preserving any key already present
    /// in `defaults`.
    @discardableResult
    static func migrateIfNeeded(
        defaults: UserDefaults = .standard,
        legacySuiteName: String = Self.legacySuiteName
    ) -> Int {
        guard !defaults.bool(forKey: sentinelKey) else { return 0 }
        let legacyDomain = defaults.persistentDomain(forName: legacySuiteName)
            ?? UserDefaults(suiteName: legacySuiteName)?.persistentDomain(forName: legacySuiteName)
            ?? [:]
        return migrate(from: legacyDomain, into: defaults)
    }

    @discardableResult
    static func migrate(
        from legacyDomain: [String: Any],
        into defaults: UserDefaults
    ) -> Int {
        guard !defaults.bool(forKey: sentinelKey) else { return 0 }
        var copied = 0
        for (key, value) in legacyDomain where isAppPreferenceKey(key) {
            guard defaults.object(forKey: key) == nil else { continue }
            defaults.set(value, forKey: key)
            copied += 1
        }
        defaults.set(true, forKey: sentinelKey)
        return copied
    }

    static func isAppPreferenceKey(_ key: String) -> Bool {
        key.hasPrefix("corral.") || key.hasPrefix("sessions.")
    }
}
