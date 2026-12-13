#if os(macOS)
import AppKit
import UniformTypeIdentifiers

/// Shared macOS image actions (copy, save, open in
/// default app, reveal in Finder, copy path, and native `NSMenu` construction).
@MainActor
enum MacChatImageActions {
    private final class MenuActionTarget: NSObject {
        private let action: @MainActor () -> Void

        init(_ action: @escaping @MainActor () -> Void) {
            self.action = action
        }

        @objc func invoke(_ sender: Any?) {
            action()
        }
    }

    static func localFileURL(for ref: String?) -> URL? {
        guard let raw = ref?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let path: String
        if let url = URL(string: raw), url.isFileURL {
            path = url.path
        } else if raw.contains("://") {
            return nil
        } else if raw.hasPrefix("~") {
            path = (raw as NSString).expandingTildeInPath
        } else if raw.hasPrefix("/") {
            path = raw
        } else {
            return nil
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copyImage(
        image: NSImage?,
        rawData: Data? = nil,
        loadFileURL: (@MainActor () async -> URL?)? = nil
    ) {
        Task { @MainActor in
            if let fileURL = await loadFileURL?(),
               let data = try? Data(contentsOf: fileURL),
               let fullImage = NSImage(data: data) {
                writeToPasteboard(image: fullImage, data: data)
                return
            }
            if let rawData, let decoded = image ?? NSImage(data: rawData) {
                writeToPasteboard(image: decoded, data: rawData)
                return
            }
            if let image {
                writeToPasteboard(image: image, data: nil)
            }
        }
    }

    static func saveImage(
        suggestedName: String,
        image: NSImage?,
        rawData: Data? = nil,
        loadFileURL: (@MainActor () async -> URL?)? = nil
    ) {
        Task { @MainActor in
            let resolvedData: Data?
            if let fileURL = await loadFileURL?(), let fileData = try? Data(contentsOf: fileURL) {
                resolvedData = fileData
            } else if let rawData {
                resolvedData = rawData
            } else if let image {
                resolvedData = pngData(from: image)
            } else {
                resolvedData = nil
            }
            guard let data = resolvedData else { return }

            let ext = fileExtension(of: data)
            let base = ((suggestedName as NSString).lastPathComponent as NSString).deletingPathExtension
            let cleanBase = base.isEmpty ? "image" : base.replacingOccurrences(of: "/", with: "_")

            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = "\(cleanBase).\(ext)"
            if let contentType = UTType(filenameExtension: ext) {
                panel.allowedContentTypes = [contentType, .png, .jpeg]
            } else {
                panel.allowedContentTypes = [.png, .jpeg]
            }
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    static func openWithDefaultApp(
        suggestedName: String,
        image: NSImage?,
        rawData: Data? = nil,
        loadFileURL: (@MainActor () async -> URL?)? = nil
    ) {
        Task { @MainActor in
            if let fileURL = await loadFileURL?() {
                NSWorkspace.shared.open(fileURL)
                return
            }
            if let tempURL = temporaryFileURL(suggestedName: suggestedName, image: image, rawData: rawData) {
                NSWorkspace.shared.open(tempURL)
            }
        }
    }

    static func makeContextMenu(
        title: String,
        ref: String?,
        image: NSImage?,
        rawData: Data? = nil,
        onPreview: (@MainActor () -> Void)?,
        loadFileURL: (@MainActor () async -> URL?)? = nil
    ) -> NSMenu {
        let menu = NSMenu()

        if let onPreview {
            menu.addItem(makeItem(
                title: String(localized: "chat.image.menu.preview"),
                systemImage: "eye",
                action: onPreview
            ))
        }

        menu.addItem(makeItem(
            title: String(localized: "chat.image.menu.copy_image"),
            systemImage: "doc.on.doc"
        ) {
            copyImage(image: image, rawData: rawData, loadFileURL: loadFileURL)
        })

        menu.addItem(makeItem(
            title: String(localized: "chat.image.menu.save_as"),
            systemImage: "square.and.arrow.down"
        ) {
            saveImage(suggestedName: title, image: image, rawData: rawData, loadFileURL: loadFileURL)
        })

        menu.addItem(makeItem(
            title: String(localized: "chat.image.menu.open_default"),
            systemImage: "arrow.up.forward.app"
        ) {
            openWithDefaultApp(suggestedName: title, image: image, rawData: rawData, loadFileURL: loadFileURL)
        })

        let localURL = localFileURL(for: ref)
        let trimmedRef = ref?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if localURL != nil || !trimmedRef.isEmpty {
            menu.addItem(.separator())
        }

        if let localURL {
            menu.addItem(makeItem(
                title: String(localized: "chat.image.menu.reveal_in_finder"),
                systemImage: "folder"
            ) {
                revealInFinder(localURL)
            })
        }

        if !trimmedRef.isEmpty {
            menu.addItem(makeItem(
                title: String(localized: "chat.image.menu.copy_path"),
                systemImage: "link"
            ) {
                PlatformPasteboard.copy(trimmedRef)
            })
        }

        return menu
    }

    private static func makeItem(
        title: String,
        systemImage: String,
        action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let target = MenuActionTarget(action)
        let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.invoke(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        if let symbol = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil) {
            symbol.isTemplate = true
            item.image = symbol
        }
        return item
    }

    private static func writeToPasteboard(image: NSImage, data: Data?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        if let data, data.starts(with: [0x47, 0x49, 0x46]) {
            pasteboard.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
        }
        if let png = data.flatMap({ $0.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? $0 : nil }) ?? pngData(from: image) {
            pasteboard.setData(png, forType: .png)
        }
    }

    private static func fileExtension(of data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if data.count >= 12,
           data[0] == 0x52, data[1] == 0x49, data[2] == 0x46, data[3] == 0x46,
           data[8] == 0x57, data[9] == 0x45, data[10] == 0x42, data[11] == 0x50 {
            return "webp"
        }
        return "jpg"
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }

    private static func temporaryFileURL(suggestedName: String, image: NSImage?, rawData: Data?) -> URL? {
        let resolvedData: Data?
        if let rawData {
            resolvedData = rawData
        } else if let image {
            resolvedData = pngData(from: image)
        } else {
            resolvedData = nil
        }
        guard let data = resolvedData else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-quicklook", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = ((suggestedName as NSString).lastPathComponent as NSString).deletingPathExtension
        let cleanBase = base.isEmpty ? "image" : base.replacingOccurrences(of: "/", with: "_")
        let url = folder
            .appendingPathComponent("\(cleanBase)-\(UUID().uuidString.prefix(8))")
            .appendingPathExtension(fileExtension(of: data))
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
#endif
