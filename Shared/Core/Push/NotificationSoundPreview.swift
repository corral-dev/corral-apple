import AVFoundation
import Foundation

/// Plays bundled notification chimes via a retained `AVAudioPlayer` on a serial
/// queue so previews remain audible on macOS even when System Settings disables
/// "Play user interface sound effects" (`com.apple.sound.uiaudio.enabled = 0`,
/// which silently drops `AudioServicesPlaySystemSound`), while avoiding overlap
/// on rapid clicks.
nonisolated enum NotificationSoundPreview {
    private static let queue = DispatchQueue(label: "com.caozc.corral.sound-preview", qos: .userInitiated)
    private nonisolated(unsafe) static var activePlayer: AVAudioPlayer?

    static func soundURL(
        for sound: NotificationSound,
        bundle: Bundle = .main,
        fallbackDirectory: URL? = nil
    ) -> URL? {
        let fileName = sound.fileName
        if let bundled = bundle.url(forResource: fileName, withExtension: nil) {
            return bundled
        }
        if let fallbackDirectory {
            let candidate = fallbackDirectory.appendingPathComponent(fileName, isDirectory: false)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        #if os(macOS)
        if let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            let installed = library
                .appendingPathComponent("Sounds", isDirectory: true)
                .appendingPathComponent(fileName, isDirectory: false)
            if FileManager.default.fileExists(atPath: installed.path) {
                return installed
            }
        }
        #endif
        return nil
    }

    static func makePreparedPlayer(
        for sound: NotificationSound,
        bundle: Bundle = .main,
        fallbackDirectory: URL? = nil
    ) -> AVAudioPlayer? {
        guard let url = soundURL(for: sound, bundle: bundle, fallbackDirectory: fallbackDirectory),
              let player = try? AVAudioPlayer(contentsOf: url) else {
            return nil
        }
        player.volume = 1.0
        guard player.prepareToPlay() else { return nil }
        return player
    }

    static func play(_ sound: NotificationSound) {
        queue.async {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
            #endif
            activePlayer?.stop()
            activePlayer = nil
            guard let player = makePreparedPlayer(for: sound) else { return }
            activePlayer = player
            _ = player.play()
        }
    }
}
