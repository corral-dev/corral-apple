import SwiftUI

extension NotificationSound {
    var title: LocalizedStringKey {
        switch self {
        case .rhodesBloom: "settings.notifications.sound.rhodes_bloom"
        case .kotoDew: "settings.notifications.sound.koto_dew"
        case .kalimbaSpark: "settings.notifications.sound.kalimba_spark"
        case .synthwavePulse: "settings.notifications.sound.synthwave_pulse"
        case .bossaPluck: "settings.notifications.sound.bossa_pluck"
        case .glassCelesta: "settings.notifications.sound.glass_celesta"
        case .chiptuneSpark: "settings.notifications.sound.chiptune_spark"
        case .handpanZen: "settings.notifications.sound.handpan_zen"
        case .pizzicatoHop: "settings.notifications.sound.pizzicato_hop"
        case .futureBell: "settings.notifications.sound.future_bell"
        }
    }

    var iconView: Image {
        switch self {
        case .rhodesBloom: Image(systemName: "pianokeys")
        case .kotoDew: Image(systemName: "leaf")
        case .kalimbaSpark: Image(systemName: "sparkles")
        case .synthwavePulse: Image(systemName: "waveform.path.ecg")
        case .bossaPluck: Image(systemName: "guitars")
        case .glassCelesta: Image(systemName: "sparkle")
        case .chiptuneSpark: Image(systemName: "gamecontroller")
        case .handpanZen: Image(systemName: "circle.circle")
        case .pizzicatoHop: Image(systemName: "music.note")
        case .futureBell: Image(systemName: "tuningfork")
        }
    }

    static func playPreview(_ sound: NotificationSound = NotificationSound.selected) {
        NotificationSoundPreview.play(sound)
    }
}

/// Tactile notification sound selector:
/// - macOS: 2-column chime tile grid with instant tap-to-audition & acoustic highlight.
/// - iOS: native checkmark list rows inside `Form`.
struct NotificationSoundPicker: View {
    @State private var sound = NotificationSound.selected
    #if os(macOS)
    @State private var playingSound: NotificationSound?
    @State private var hoveredSound: NotificationSound?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.interfaceScale) private var interfaceScale
    #endif

    var body: some View {
        #if os(macOS)
        let columns = [
            GridItem(.flexible(), spacing: 7 * interfaceScale),
            GridItem(.flexible(), spacing: 7 * interfaceScale),
        ]

        LazyVGrid(columns: columns, alignment: .leading, spacing: 7 * interfaceScale) {
            ForEach(NotificationSound.allCases) { option in
                macChimeTile(option)
            }
        }
        .padding(10 * interfaceScale)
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
                        .foregroundStyle(sound == option ? Palette.accent : Palette.inkSecondary)
                        .frame(width: 20, alignment: .center)

                    Text(option.title)
                        .foregroundStyle(Palette.inkPrimary)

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

    #if os(macOS)
    private func macChimeTile(_ option: NotificationSound) -> some View {
        let isSelected = sound == option
        let isPlaying = playingSound == option
        let isHovered = hoveredSound == option
        let shape = RoundedRectangle(cornerRadius: 8.5 * interfaceScale, style: .continuous)

        let tileFill: Color = if isSelected {
            Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.095)
        } else if isHovered {
            MacSettingsSurface.subtleWellHover(for: colorScheme)
        } else {
            MacSettingsSurface.subtleWell(for: colorScheme)
        }

        let tileBorder: Color = if isSelected {
            Palette.accent.opacity(colorScheme == .dark ? 0.50 : 0.40)
        } else if isHovered {
            MacSettingsSurface.subtleHairline(for: colorScheme)
        } else {
            Color.clear
        }

        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                sound = option
            }
            NotificationSound.select(option)
            triggerPreview(option)
        } label: {
            HStack(spacing: 9 * interfaceScale) {
                option.iconView
                    .interfaceFont(.caption.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.inkSecondary)
                    .frame(width: 16 * interfaceScale, alignment: .center)
                    .accessibilityHidden(true)

                Text(option.title)
                    .interfaceFont(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Palette.inkHeading : Palette.inkPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isPlaying {
                    Image(systemName: "speaker.wave.2.fill")
                        .interfaceFont(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.accent)
                        .transition(.scale.combined(with: .opacity))
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .interfaceFont(.caption2.weight(.bold))
                        .foregroundStyle(Palette.accent)
                } else if isHovered {
                    Image(systemName: "play.fill")
                        .interfaceFont(.caption2)
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            .padding(.horizontal, 11 * interfaceScale)
            .padding(.vertical, 6.5 * interfaceScale)
            .frame(maxWidth: .infinity, minHeight: 33 * interfaceScale, alignment: .leading)
            .background(shape.fill(tileFill))
            .overlay(shape.strokeBorder(tileBorder, lineWidth: isSelected ? 1 : 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                hoveredSound = hovering ? option : (hoveredSound == option ? nil : hoveredSound)
            }
        }
        .accessibilityLabel(Text(option.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func triggerPreview(_ target: NotificationSound) {
        NotificationSoundPreview.play(target)
        withAnimation(.easeOut(duration: 0.12)) {
            playingSound = target
        }
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            if playingSound == target {
                withAnimation(.easeOut(duration: 0.18)) {
                    playingSound = nil
                }
            }
        }
    }
    #endif
}
