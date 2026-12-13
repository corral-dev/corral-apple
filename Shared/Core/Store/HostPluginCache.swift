import Foundation
import os

enum HostPluginCache {
    /// Test-only directory override; production uses `<appDirectory>/host-plugins`.
    nonisolated(unsafe) static var directoryOverride: URL?

    private static let io = DispatchQueue(label: "com.caozc.corral.host-plugins", qos: .utility)
    private static let memoryCache = OSAllocatedUnfairLock<[String: CachedHostPlugins]>(initialState: [:])

    static func load(hostID: String) -> CachedHostPlugins? {
        if directoryOverride == nil, let cached = memoryCache.withLock({ $0[hostID] }) {
            return cached
        }
        guard let url = fileURL(hostID: hostID),
              let data = try? Data(contentsOf: url)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(CachedHostPlugins.self, from: data) else { return nil }
        if directoryOverride == nil {
            memoryCache.withLock { $0[hostID] = decoded }
        }
        return decoded
    }

    static func save(hostID: String, snapshot: HostPluginsSnapshot) {
        guard let url = fileURL(hostID: hostID) else { return }
        let record = CachedHostPlugins(hostID: hostID, snapshot: snapshot, savedAt: .now)
        if directoryOverride != nil {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(record) else { return }
            writeData(data, to: url)
        } else {
            memoryCache.withLock { $0[hostID] = record }
            io.async {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                guard let data = try? encoder.encode(record) else { return }
                writeData(data, to: url)
            }
        }
    }

    static func removeAll(hostID: String) {
        if directoryOverride == nil {
            memoryCache.withLock { _ = $0.removeValue(forKey: hostID) }
        }
        guard let url = fileURL(hostID: hostID) else { return }
        if directoryOverride != nil {
            try? FileManager.default.removeItem(at: url)
        } else {
            io.async {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static func flushPendingWrites() {
        io.sync {}
    }

    static func fileURL(hostID: String) -> URL? {
        let safe = String(hostID.map { character in
            character.isLetter || character.isNumber || character == "-" ? character : "_"
        })
        guard !safe.isEmpty else { return nil }
        let folder = directoryOverride ?? AppStorageLocation.appDirectoryIfAvailable?
            .appendingPathComponent("host-plugins", isDirectory: true)
        return folder?.appendingPathComponent("\(safe).json")
    }

    private nonisolated static func writeData(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
