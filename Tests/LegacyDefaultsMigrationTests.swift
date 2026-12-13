import Foundation
import Testing
@testable import Corral

@Suite("LegacyDefaultsMigration")
@MainActor
struct LegacyDefaultsMigrationTests {
    @Test("Copies Corral and Sessions keys once while skipping system keys and existing overrides")
    func migratesOnceAndPreservesExistingValues() {
        let suiteName = "com.caozc.corral.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("large", forKey: "corral.sessionTextSize")

        let legacy: [String: Any] = [
            "corral.voice.plugin.isEnabled": true,
            "corral.sessionTextSize": "medium",
            "corral.notificationSound": "electronic-chime",
            "sessions.smartlist.enabled": true,
            "NSWindow Frame main": "0 0 100 100",
            "SUHasLaunchedBefore": true,
        ]

        let copied = LegacyDefaultsMigration.migrate(from: legacy, into: defaults)
        #expect(copied == 3)
        #expect(defaults.bool(forKey: "corral.voice.plugin.isEnabled") == true)
        #expect(defaults.string(forKey: "corral.sessionTextSize") == "large")
        #expect(defaults.string(forKey: "corral.notificationSound") == "electronic-chime")
        #expect(defaults.bool(forKey: "sessions.smartlist.enabled") == true)
        #expect(defaults.object(forKey: "NSWindow Frame main") == nil)
        #expect(defaults.object(forKey: "SUHasLaunchedBefore") == nil)
        #expect(defaults.bool(forKey: LegacyDefaultsMigration.sentinelKey) == true)

        // Second run is a no-op even if new keys appear in legacy.
        let secondCopied = LegacyDefaultsMigration.migrate(
            from: ["corral.preferDirect": true],
            into: defaults
        )
        #expect(secondCopied == 0)
        #expect(defaults.object(forKey: "corral.preferDirect") == nil)
    }
}
