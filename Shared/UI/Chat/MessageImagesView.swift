import QuickLook
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension EnvironmentValues {
    /// Per-conversation preview loader; nil outside a host conversation.
    @Entry var chatImageLoader: ChatImageLoader? = nil
}

/// Parsing runs on every bubble render; long transcripts repeat the same text.
enum ChatImageReferenceCache {
    private final class Box {
        let references: [ChatImageReference]
        init(_ references: [ChatImageReference]) { self.references = references }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 512
        cache.totalCostLimit = 1024 * 1024
        return cache
    }()

    /// Drop parsed references under system memory pressure; text re-parses.
    static func purge() {
        cache.removeAllObjects()
    }

    static func references(in text: String) -> [ChatImageReference] {
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit.references }
        let parsed = ChatImageReference.references(in: text)
        cache.setObject(Box(parsed), forKey: key, cost: max(64, text.utf8.count * 2))
        return parsed
    }
}

/// Images a message cites, shown under its text inside the bubble.
struct MessageImagesView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let seq: Int
    let references: [ChatImageReference]
    let isUser: Bool
    var userForeground: Color = Palette.userBubbleForeground
    @Environment(\.chatImageLoader) private var loader

    var body: some View {
        if let loader, loader.isAvailable {
            VStack(alignment: isUser ? .trailing : .leading, spacing: Space.sm * interfaceScale) {
                ForEach(references, id: \.ref) { reference in
                    MessageImageTile(
                        seq: seq, reference: reference, loader: loader,
                        isUser: isUser, userForeground: userForeground
                    )
                }
            }
        }
    }
}

private struct MessageImageTile: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let seq: Int
    let reference: ChatImageReference
    let loader: ChatImageLoader
    let isUser: Bool
    let userForeground: Color

    private enum Phase {
        case loading
        case loaded(PlatformImage, animatedData: Data?)
        case hidden
        case unavailable
    }

    /// Fits the narrowest supported bubble column (375 pt screen minus page and bubble insets).
    private static let maxSide: CGFloat = 240
    private static let placeholderSize = CGSize(width: 200, height: 140)

    @State private var phase: Phase
    @Environment(\.displayScale) private var displayScale

    init(
        seq: Int, reference: ChatImageReference, loader: ChatImageLoader,
        isUser: Bool, userForeground: Color
    ) {
        self.seq = seq
        self.reference = reference
        self.loader = loader
        self.isUser = isUser
        self.userForeground = userForeground
        // A cached preview lays out at its real size in the first pass; a
        // placeholder that later resizes would shove the bubbles below it.
        let tier = loader.inlineTier()
        let cached = loader.bestCachedImage(seq: seq, ref: reference.ref, preferredTier: tier)
        let animated = cached != nil ? loader.bestCachedAnimatedData(seq: seq, ref: reference.ref, preferredTier: tier) : nil
        _phase = State(initialValue: cached.map { .loaded($0, animatedData: animated) } ?? .loading)
    }

    private struct LoadKey: Equatable {
        let seq: Int
        let ref: String
        let tier: ChatImageTier
        let clientGeneration: Int
    }

    var body: some View {
        content
            .task(id: LoadKey(seq: seq, ref: reference.ref, tier: loader.inlineTier(), clientGeneration: loader.clientGeneration)) {
                await load()
            }
    }

    private var effectivePhase: Phase {
        _ = loader.revision
        let tier = loader.inlineTier()
        if let cached = loader.bestCachedImage(seq: seq, ref: reference.ref, preferredTier: tier) {
            let animated = loader.bestCachedAnimatedData(seq: seq, ref: reference.ref, preferredTier: tier)
            return .loaded(cached, animatedData: animated)
        }
        return phase
    }

    @ViewBuilder
    private var content: some View {
        switch effectivePhase {
        case .loading:
            RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous)
                .fill(placeholderFill)
                .interfaceFrame(width: Self.placeholderSize.width, height: Self.placeholderSize.height)
                .overlay {
                    ProgressView().tint(isUser ? userForeground : Palette.accent)
                }
                .accessibilityLabel(Text("chat.image.loading"))
        case .loaded(let image, let animatedData):
            let tileSize = displaySize(of: image)
            Button(action: openFullImage) {
                Group {
                    if let animatedData {
                        AnimatedPlatformImageView(
                            animatedData: animatedData,
                            fallbackImage: image,
                            maxPixelSize: 640
                        )
                    } else {
                        Image(platformImage: image)
                            .resizable()
                    }
                }
                .interfaceFrame(width: tileSize.width, height: tileSize.height)
                .clipShape(RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous))
            }
            .buttonStyle(PressableButtonStyle())
            #if os(macOS)
            .pointerStyle(.link)
            .contextMenu {
                macImageContextMenu(image: image, animatedData: animatedData)
            }
            #endif
            .accessibilityLabel(Text(verbatim: reference.displayName))
            .accessibilityHint(Text("chat.image.open_hint"))
            .accessibilityAddTraits(.isImage)
        case .unavailable:
            Label {
                Text("chat.image.unavailable \(reference.displayName)")
            } icon: {
                Image(systemName: "photo")
            }
            .interfaceFont(.footnote)
            .foregroundStyle(isUser ? userForeground : Color.secondary)
            .lineLimit(2)
        case .hidden:
            EmptyView()
        }
    }

    private var placeholderFill: Color {
        isUser ? userForeground.opacity(0.08) : Color(.tertiarySystemFill)
    }

    private func displaySize(of image: PlatformImage) -> CGSize {
        #if os(macOS)
        // Off-screen row measurement hosts have no attached window, so
        // `@Environment(\.displayScale)` falls back to 1.0 there; match
        // `NSScreen.main` so measurement and live cells compute identical sizes.
        let scaleFactor = max(NSScreen.main?.backingScaleFactor ?? displayScale, 1)
        #else
        let scaleFactor = max(displayScale, 1)
        #endif
        let width = max(image.size.width / scaleFactor, 1)
        let height = max(image.size.height / scaleFactor, 1)
        // `.interfaceFrame(width:height:)` scales the returned base size once.
        let scale = min(1, Self.maxSide / width, Self.maxSide / height)
        return CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }

    private func load() async {
        let tier = loader.inlineTier()
        if let cached = loader.cachedImage(seq: seq, ref: reference.ref, tier: tier) {
            let animated = loader.cachedAnimatedData(seq: seq, ref: reference.ref, tier: tier)
            phase = .loaded(cached, animatedData: animated)
            return
        }
        if case .loaded = phase {} else { phase = .loading }
        switch await loader.load(seq: seq, ref: reference.ref, tier: tier) {
        case .image(let image):
            let animated = loader.cachedAnimatedData(seq: seq, ref: reference.ref, tier: tier)
            phase = .loaded(image, animatedData: animated)
        case .missing:
            // A path mentioned in prose may simply not exist; only cited images say so.
            phase = reference.kind == .explicit ? .unavailable : .hidden
        case .failed:
            if case .loaded = phase { return }
            phase = reference.kind == .explicit ? .unavailable : .hidden
        }
    }

    /// User-initiated: present the floating gallery immediately on iOS or macOS's
    /// in-pane lightbox overlay.
    private func openFullImage() {
        guard case .loaded(let inlineImage, _) = effectivePhase else { return }
        loader.openFullImage(
            seq: seq,
            ref: reference.ref,
            name: reference.displayName,
            previewImage: inlineImage
        )
    }

    #if os(macOS)
    @ViewBuilder
    private func macImageContextMenu(image: PlatformImage, animatedData: Data? = nil) -> some View {
        let loadFileURL: @MainActor () async -> URL? = {
            await loader.fullImageFile(seq: seq, ref: reference.ref, name: reference.displayName)
        }
        Button {
            openFullImage()
        } label: {
            Label("chat.image.menu.preview", systemImage: "eye")
        }
        Button {
            MacChatImageActions.copyImage(image: image, rawData: animatedData, loadFileURL: loadFileURL)
        } label: {
            Label("chat.image.menu.copy_image", systemImage: "doc.on.doc")
        }
        Button {
            MacChatImageActions.saveImage(suggestedName: reference.displayName, image: image, rawData: animatedData, loadFileURL: loadFileURL)
        } label: {
            Label("chat.image.menu.save_as", systemImage: "square.and.arrow.down")
        }
        Button {
            MacChatImageActions.openWithDefaultApp(suggestedName: reference.displayName, image: image, rawData: animatedData, loadFileURL: loadFileURL)
        } label: {
            Label("chat.image.menu.open_default", systemImage: "arrow.up.forward.app")
        }
        let localURL = MacChatImageActions.localFileURL(for: reference.ref)
        let trimmedRef = reference.ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if localURL != nil || !trimmedRef.isEmpty {
            Divider()
        }
        if let localURL {
            Button {
                MacChatImageActions.revealInFinder(localURL)
            } label: {
                Label("chat.image.menu.reveal_in_finder", systemImage: "folder")
            }
        }
        if !trimmedRef.isEmpty {
            Button {
                PlatformPasteboard.copy(trimmedRef)
            } label: {
                Label("chat.image.menu.copy_path", systemImage: "link")
            }
        }
    }
    #endif
}

/// Optimistic echo of the images a send carries.
///
/// The host confirms a send by writing the agent transcript, and only that
/// confirmed turn can fetch previews (`media.image` resolves a reference inside
/// a real message). Until then the bubble shows the staged payloads the
/// composer encoded, so the pending bubble is already the message the user sent
/// instead of a second `[image]` placeholder (owner report 2026-11-15).
struct LocalEchoImagesView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.chatImageLoader) private var imageLoader
    let payloads: [Data]
    let isUser: Bool
    #if os(iOS)
    @State private var floatingPreview: FloatingImagePreviewItem?
    #endif

    /// Matches `MessageImageTile`: the swap to the confirmed preview must not
    /// move the bubble or the messages below it.
    private static let maxSide: CGFloat = 240
    private static let placeholderSize = CGSize(width: 200, height: 140)

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: Space.sm * interfaceScale) {
            ForEach(Array(payloads.prefix(ChatImageReference.maxPerMessage).enumerated()), id: \.offset) { index, data in
                tile(for: data, at: index)
            }
        }
        #if os(iOS)
        .floatingImagePreview($floatingPreview)
        #endif
    }

    private final class DecodedEchoEntry: NSObject {
        let image: PlatformImage
        let isAnimated: Bool
        init(image: PlatformImage, isAnimated: Bool) {
            self.image = image
            self.isAnimated = isAnimated
        }
    }

    @MainActor
    private static let echoDecodeCache: NSCache<NSData, DecodedEchoEntry> = {
        let cache = NSCache<NSData, DecodedEchoEntry>()
        cache.countLimit = 16
        return cache
    }()

    @MainActor
    private static func decodedEntry(for data: Data) -> DecodedEchoEntry? {
        let key = data as NSData
        if let hit = echoDecodeCache.object(forKey: key) {
            return hit
        }
        guard let image = PlatformImage(data: data) else { return nil }
        let entry = DecodedEchoEntry(image: image, isAnimated: AnimatedImageData.isAnimated(data))
        echoDecodeCache.setObject(entry, forKey: key)
        return entry
    }

    @ViewBuilder
    private func tile(for data: Data, at index: Int) -> some View {
        if let cached = Self.decodedEntry(for: data) {
            let image = cached.image
            let isAnimated = cached.isAnimated
            let tileSize = size(of: image)
            let rendered = Group {
                if isAnimated {
                    AnimatedPlatformImageView(
                        animatedData: data,
                        fallbackImage: image,
                        maxPixelSize: 640
                    )
                } else {
                    Image(platformImage: image)
                        .resizable()
                }
            }
            .interfaceFrame(width: tileSize.width, height: tileSize.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous))
            #if os(iOS)
            Button {
                openEchoGallery(at: index)
            } label: {
                rendered
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(Text("chat.image.sending"))
            .accessibilityAddTraits(.isImage)
            #else
            let title = String(localized: "composer.image_index \(index + 1)")
            Button {
                openMacEchoGallery(at: index)
            } label: {
                rendered
            }
            .buttonStyle(PressableButtonStyle())
            .pointerStyle(.link)
            .contextMenu {
                Button {
                    openMacEchoGallery(at: index)
                } label: {
                    Label("chat.image.menu.preview", systemImage: "eye")
                }
                Button {
                    MacChatImageActions.copyImage(image: image, rawData: data)
                } label: {
                    Label("chat.image.menu.copy_image", systemImage: "doc.on.doc")
                }
                Button {
                    MacChatImageActions.saveImage(suggestedName: title, image: image, rawData: data)
                } label: {
                    Label("chat.image.menu.save_as", systemImage: "square.and.arrow.down")
                }
                Button {
                    MacChatImageActions.openWithDefaultApp(suggestedName: title, image: image, rawData: data)
                } label: {
                    Label("chat.image.menu.open_default", systemImage: "arrow.up.forward.app")
                }
            }
            .accessibilityLabel(Text("chat.image.sending"))
            .accessibilityHint(Text("chat.image.open_hint"))
            .accessibilityAddTraits(.isImage)
            #endif
        } else {
            RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous)
                .fill(isUser ? Palette.userBubbleForeground.opacity(0.12) : Color(.tertiarySystemFill))
                .interfaceFrame(
                    width: Self.placeholderSize.width,
                    height: Self.placeholderSize.height
                )
                .overlay {
                    Image(systemName: "photo")
                        .interfaceFont(.title3)
                        .foregroundStyle(isUser ? Palette.userBubbleForeground : Color.secondary)
                }
                .accessibilityLabel(Text("chat.image.sending"))
        }
    }

    #if os(iOS)
    private func openEchoGallery(at tappedIndex: Int) {
        let bounded = Array(payloads.prefix(ChatImageReference.maxPerMessage))
        var pages: [FloatingImagePage] = []
        var resolvedIndex = 0
        for (offset, data) in bounded.enumerated() {
            guard let thumb = PlatformImage(data: data) else { continue }
            if offset == tappedIndex { resolvedIndex = pages.count }
            let title = String(localized: "composer.image_index \(offset + 1)")
            let raw = data
            pages.append(FloatingImagePage(
                key: "echo-\(offset)",
                title: title,
                initialImage: thumb,
                animatedData: AnimatedImageData.isAnimated(raw) ? raw : nil
            ) {
                let decoded = await Task.detached(priority: .userInitiated) {
                    FloatingImagePreviewItem.decodeImage(data: raw)
                }.value
                return FloatingImagePreviewItem.LoadedPayload(
                    image: decoded ?? thumb,
                    fileURL: nil,
                    animatedData: AnimatedImageData.isAnimated(raw) ? raw : nil
                )
            })
        }
        guard !pages.isEmpty else { return }
        floatingPreview = FloatingImagePreviewItem(pages: pages, initialIndex: resolvedIndex)
    }
    #else
    private func openMacEchoGallery(at tappedIndex: Int) {
        let bounded = Array(payloads.prefix(ChatImageReference.maxPerMessage))
        var pages: [MacImageLightboxPage] = []
        var resolvedIndex = 0
        for (offset, data) in bounded.enumerated() {
            guard let thumb = PlatformImage(data: data) else { continue }
            if offset == tappedIndex { resolvedIndex = pages.count }
            let title = String(localized: "composer.image_index \(offset + 1)")
            pages.append(MacImageLightboxPage(
                key: "echo-\(offset)",
                title: title,
                initialImage: thumb,
                rawData: data
            ))
        }
        guard !pages.isEmpty else { return }
        imageLoader?.macLightbox = MacImageLightboxItem(pages: pages, initialIndex: resolvedIndex)
    }
    #endif

    private func size(of image: PlatformImage) -> CGSize {
        // A decoded payload is in pixels; the tile lays it out in points.
        let width = max(image.size.width, 1)
        let height = max(image.size.height, 1)
        // `.interfaceFrame(width:height:)` scales the returned base size once.
        let scale = min(1, Self.maxSide / width, Self.maxSide / height)
        return CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }
}

/// Compact chips for non-image files attached to a user turn (either optimistic
/// local echoes or confirmed host-pasted paths echoed back from history).
struct MessageFileAttachmentsView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.chatFileLoader) private var fileLoader
    let seq: Int
    let localFiles: [LocalFileAttachment]
    let hostFilePaths: [String]
    let isUser: Bool
    let userForeground: Color

    private struct ChipItem: Identifiable {
        let id: String
        let name: String
        let subtitle: String?
        let hostPath: String?
    }

    private var items: [ChipItem] {
        if !hostFilePaths.isEmpty {
            return hostFilePaths.enumerated().map { index, path in
                ChipItem(
                    id: "host-\(index)-\(path)",
                    name: HostPasteAttachment.displayName(forPastedFilePath: path),
                    subtitle: nil,
                    hostPath: path
                )
            }
        }
        return localFiles.enumerated().map { index, file in
            ChipItem(
                id: "local-\(index)-\(file.name)",
                name: file.name,
                subtitle: ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file),
                hostPath: nil
            )
        }
    }

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: Space.xs * interfaceScale) {
            ForEach(items) { item in
                chip(for: item)
            }
        }
    }

    @ViewBuilder
    private func chip(for item: ChipItem) -> some View {
        let pill = HStack(spacing: Space.xs * interfaceScale) {
            Image(systemName: fileIconName(for: item.name))
                .interfaceFont(.callout.weight(.medium))
                .foregroundStyle(isUser ? userForeground : Palette.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.name)
                    .interfaceFont(.callout.weight(.medium))
                    .foregroundStyle(isUser ? userForeground : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = item.subtitle {
                    Text(verbatim: subtitle)
                        .interfaceFont(.caption2)
                        .foregroundStyle(isUser ? userForeground.opacity(0.75) : Color.secondary)
                }
            }
        }
        .interfacePadding(.horizontal, Space.sm)
        .interfacePadding(.vertical, Space.xs)
        .background(
            RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous)
                .fill(isUser ? userForeground.opacity(0.14) : Color(.tertiarySystemFill))
        )

        if let hostPath = item.hostPath, seq > 0, let fileLoader {
            Button {
                let link = ChatFileLink(
                    ref: hostPath,
                    displayName: item.name,
                    targetLine: nil,
                    isMarkdown: ChatFileLink.isMarkdown(name: item.name)
                )
                fileLoader.open(seq: seq, link: link)
            } label: {
                pill
            }
            .buttonStyle(.plain)
        } else {
            pill
        }
    }

    private func fileIconName(for filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "zip", "tar", "gz", "7z", "rar": return "doc.zipper"
        case "md", "markdown", "txt", "rtf", "log": return "doc.text"
        case "json", "yaml", "yml", "toml", "xml", "swift", "py", "ts", "tsx", "js", "rs", "go":
            return "curlybraces.square"
        default: return "doc.fill"
        }
    }
}
