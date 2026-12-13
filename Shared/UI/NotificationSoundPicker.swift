import SwiftUI

extension NotificationSound {
    var title: LocalizedStringKey {
        switch self {
        case .woodenDuet: "settings.notifications.sound.wooden_duet"
        case .waterDrop: "settings.notifications.sound.water_drop"
        case .electronicChime: "settings.notifications.sound.electronic_chime"
        }
    }

    var iconView: Image {
        switch self {
        case .woodenDuet: Image(systemName: "music.quarternote.3")
        case .waterDrop: Image(systemName: "drop")
        case .electronicChime: Image(systemName: "bell.and.waves.left.and.right")
        }
    }

    static func playPreview(_ sound: NotificationSound = NotificationSound.selected) {
        NotificationSoundPreview.play(sound)
    }
}

/// Native picker for the notification sound; supports both menu/picker selection
/// and one-click replay of the active chime.
struct NotificationSoundPicker: View {
    @State private var sound = NotificationSound.selected

    var body: some View {
        #if os(macOS)
        HStack(spacing: 8) {
            Picker("settings.notifications.sound", selection: Binding(
                get: { sound },
                set: { value in
                    sound = value
                    NotificationSound.select(value)
                    NotificationSoundPreview.play(value)
                }
            )) {
                ForEach(NotificationSound.allCases) { option in
                    Text(option.title).tag(option)
                }
            }

            Button {
                NotificationSoundPreview.play(sound)
            } label: {
                Label("settings.notifications.sound.preview", systemImage: "speaker.wave.2")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help(Text("settings.notifications.sound.preview"))
        }
        #else
        ForEach(NotificationSound.allCases) { option in
            Button {
                sound = option
                NotificationSound.select(option)
                NotificationSoundPreview.play(option)
            } label: {
                HStack(spacing: 12) {
                    option.iconView
                        .font(.subheadline)
                        .foregroundStyle(sound == option ? Palette.accent : .secondary)
                        .frame(width: 20, alignment: .center)

                    Text(option.title)
                        .foregroundStyle(.primary)

                    Spacer(minLength: 8)

                    if sound == option {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        #endif
    }
}
