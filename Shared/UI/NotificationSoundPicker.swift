import AudioToolbox
import SwiftUI

extension NotificationSound {
    var title: LocalizedStringKey {
        switch self {
        case .woodenDuet: "settings.notifications.sound.wooden_duet"
        case .waterDrop: "settings.notifications.sound.water_drop"
        case .electronicChime: "settings.notifications.sound.electronic_chime"
        }
    }
}

/// Native picker for the notification sound; every choice, including the
/// current one, plays a preview the way a real notification would sound.
struct NotificationSoundPicker: View {
    @State private var sound = NotificationSound.selected

    var body: some View {
        Picker("settings.notifications.sound", selection: Binding(
            get: { sound },
            set: { value in
                sound = value
                NotificationSound.select(value)
                NotificationSoundPreview.play(value)
            }
        )) {
            ForEach(NotificationSound.allCases) { sound in
                Text(sound.title).tag(sound)
            }
        }
    }
}

/// System sounds follow the ringer/silent switch and alert volume, matching
/// how the notification itself will sound. Sound registration (`AudioServicesCreateSystemSoundID`)
/// performs synchronous CoreAudio IPC and audio decoding, so it runs on a serial
/// background queue to never stall the main thread.
private nonisolated enum NotificationSoundPreview {
    private static let queue = DispatchQueue(label: "com.x0c.corral.sound-preview", qos: .userInitiated)
    private nonisolated(unsafe) static var ids: [NotificationSound: SystemSoundID] = [:]

    static func play(_ sound: NotificationSound) {
        let fileName = sound.fileName
        queue.async {
            if let id = ids[sound] {
                AudioServicesPlaySystemSound(id)
                return
            }
            guard let url = Bundle.main.url(forResource: fileName, withExtension: nil) else { return }
            var id: SystemSoundID = 0
            guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else { return }
            ids[sound] = id
            AudioServicesPlaySystemSound(id)
        }
    }
}
