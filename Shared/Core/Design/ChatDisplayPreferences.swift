import Foundation

/// Shared chat-timeline presentation preferences persisted across sessions.
nonisolated enum ChatDisplayPreferences {
    static let showAgentActivityKey = "chat.showAgentActivity"
    static let showAgentActivityDefault = true
    static let autoCollapseCompletedTurnsKey = "chat.autoCollapseCompletedTurns"
    static let autoCollapseCompletedTurnsDefault = true

    static func loadShowAgentActivity(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: showAgentActivityKey) != nil else {
            return showAgentActivityDefault
        }
        return defaults.bool(forKey: showAgentActivityKey)
    }

    static func saveShowAgentActivity(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: showAgentActivityKey)
    }

    static func loadAutoCollapseCompletedTurns(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: autoCollapseCompletedTurnsKey) != nil else {
            return autoCollapseCompletedTurnsDefault
        }
        return defaults.bool(forKey: autoCollapseCompletedTurnsKey)
    }

    static func saveAutoCollapseCompletedTurns(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: autoCollapseCompletedTurnsKey)
    }
}
