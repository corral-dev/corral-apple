import Foundation
import Observation

/// One local display preference, shared across Mac scenes, never sent to a host.
@MainActor
@Observable
final class MacInterfaceZoom {
    static let minimum = 80
    static let maximum = 150
    static let step = 10
    private(set) var percentage: Int
    private(set) var persistenceFailed = false
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "com.caozc.corral.interface-zoom", qos: .utility)

    var scale: CGFloat { CGFloat(percentage) / 100 }
    var canIncrease: Bool { percentage < Self.maximum }
    var canDecrease: Bool { percentage > Self.minimum }

    init(fileURL: URL = AppStorageLocation.appDirectory.appendingPathComponent("interface-zoom.json")) {
        self.fileURL = fileURL
        let stored = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Int.self, from: $0) }
        percentage = Self.normalized(stored ?? 100)
    }

    func increase() { setPercentage(percentage + Self.step) }
    func decrease() { setPercentage(percentage - Self.step) }
    func reset() { setPercentage(100) }

    func setPercentage(_ value: Int) {
        let next = Self.normalized(value)
        guard next != percentage || persistenceFailed else { return }
        let focus = MacZoomFocusSnapshot.capture()
        percentage = next
        if persistenceFailed { persistenceFailed = false }
        focus?.restoreAfterLayout()
        let url = fileURL
        ioQueue.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: url, options: .atomic)
            } catch {
                Task { @MainActor [weak self] in
                    self?.persistenceFailed = true
                }
            }
        }
    }

    private static func normalized(_ value: Int) -> Int {
        let bounded = min(max(value, minimum), maximum)
        return Int((Double(bounded) / Double(step)).rounded()) * step
    }
}
