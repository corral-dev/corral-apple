import Foundation

/// Shared chat-timeline presentation preferences persisted across sessions.
nonisolated enum ChatDisplayPreferences {
    static let showAgentActivityKey = "chat.showAgentActivity"
    static let showAgentActivityDefault = true

    static func loadShowAgentActivity(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: showAgentActivityKey) != nil else {
            return showAgentActivityDefault
        }
        return defaults.bool(forKey: showAgentActivityKey)
    }

    static func saveShowAgentActivity(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: showAgentActivityKey)
    }
}
