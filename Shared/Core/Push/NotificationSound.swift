import Foundation

/// Corral's own notification sound presets; notifications never use the system default.
///
/// iOS keeps the choice in the shared Keychain group because the notification
/// service extension cannot read the app's defaults; the Mac has no extension.
nonisolated enum NotificationSound: String, CaseIterable, Identifiable, Sendable {
    case rhodesBloom = "rhodes-bloom"
    case kotoDew = "koto-dew"
    case kalimbaSpark = "kalimba-spark"
    case synthwavePulse = "synthwave-pulse"
    case bossaPluck = "bossa-pluck"
    case glassCelesta = "glass-celesta"
    case chiptuneSpark = "chiptune-spark"
    case handpanZen = "handpan-zen"
    case pizzicatoHop = "pizzicato-hop"
    case futureBell = "future-bell"

    static let `default` = NotificationSound.glassCelesta
    static let storageKey = "corral.notificationSound"

    var id: String { rawValue }

    /// Bundled CAF converted from the approved MP3 master by `scripts/notification-sounds/generate.py`.
    var fileName: String { "corral-\(rawValue).caf" }

    static func resolve(stored: String?) -> NotificationSound {
        // Any retired preset (electronic-chime, wooden-duet, water-drop, chime,
        // marimba, tap) or unknown value resolves cleanly to `.default`, including
        // when the iOS notification extension reads Keychain while locked.
        stored.flatMap(NotificationSound.init(rawValue:)) ?? .default
    }

    static var selected: NotificationSound {
        #if os(iOS)
        resolve(stored: HostKeychain.readNotificationSound())
        #else
        resolve(stored: UserDefaults.standard.string(forKey: storageKey))
        #endif
    }

    static func select(_ sound: NotificationSound) {
        #if os(iOS)
        try? HostKeychain.saveNotificationSound(sound.rawValue)
        #else
        UserDefaults.standard.set(sound.rawValue, forKey: storageKey)
        #endif
    }
}
