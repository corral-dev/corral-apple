#if os(macOS)
import AppKit
import ImageIO
import SwiftUI

/// One image page inside `MacImageLightboxItem`.
struct MacImageLightboxPage {
    let key: String
    let title: String
    let ref: String?
    let initialImage: NSImage?
    let rawData: Data?
    let loadFileURL: (@MainActor () async -> URL?)?

    init(
        key: String = UUID().uuidString,
        title: String,
        ref: String? = nil,
        initialImage: NSImage? = nil,
        rawData: Data? = nil,
        loadFileURL: (@MainActor () async -> URL?)? = nil
    ) {
        self.key = key
        self.title = title
        self.ref = ref
        self.initialImage = initialImage
        self.rawData = rawData
        self.loadFileURL = loadFileURL
    }
}

/// Payload for presenting an in-pane image lightbox gallery over the macOS chat panel.
struct MacImageLightboxItem: Identifiable {
    let id: UUID
    let pages: [MacImageLightboxPage]
    let initialIndex: Int

    init(
        id: UUID = UUID(),
        pages: [MacImageLightboxPage],
        initialIndex: Int = 0
    ) {
        self.id = id
        self.pages = pages
        self.initialIndex = pages.isEmpty ? 0 : min(max(0, initialIndex), pages.count - 1)
    }

    nonisolated static func decodeImage(from url: URL, maxPixelSize: CGFloat = 3840) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        return decodeImage(from: source, maxPixelSize: maxPixelSize) ?? NSImage(contentsOf: url)
    }

    nonisolated static func decodeImage(data: Data, maxPixelSize: CGFloat = 3840) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return NSImage(data: data)
        }
        return decodeImage(from: source, maxPixelSize: maxPixelSize) ?? NSImage(data: data)
    }

    private nonisolated static func decodeImage(from source: CGImageSource, maxPixelSize: CGFloat) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

/// In-pane macOS lightbox overlay covering the conversation panel with a
/// translucent backdrop, keyboard navigation (Left/Right/Up/Down, Esc/Space),
/// click-outside dismissal, double-click zoom, and native image actions.
struct MacImageLightboxOverlay: View {
    let item: MacImageLightboxItem
    let onDismiss: () -> Void

    @State private var currentIndex: Int
    @State private var loadedImages: [String: NSImage] = [:]
    @State private var loadedAnimatedData: [String: Data] = [:]
    @State private var loadedFileURLs: [String: URL] = [:]
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var keyMonitor: Any?

    init(item: MacImageLightboxItem, onDismiss: @escaping () -> Void) {
        self.item = item
        self.onDismiss = onDismiss
        _currentIndex = State(initialValue: item.initialIndex)
    }

    private var currentPage: MacImageLightboxPage? {
        guard item.pages.indices.contains(currentIndex) else { return nil }
        return item.pages[currentIndex]
    }

    private var canGoPrevious: Bool { currentIndex > 0 }
    private var canGoNext: Bool { currentIndex + 1 < item.pages.count }

    var body: some View {
        ZStack {
            // Translucent dark backdrop covering the chat pane; clicking it dismisses.
            Color.black.opacity(0.78)
                .background(.ultraThinMaterial.opacity(0.45))
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }

            if let page = currentPage {
                GeometryReader { proxy in
                    let maxImageWidth = max(120, proxy.size.width - (item.pages.count > 1 ? 148 : 80))
                    let maxImageHeight = max(120, proxy.size.height - 128)
                    let activeImage = loadedImages[page.key] ?? page.initialImage
                    let activeAnimatedData = loadedAnimatedData[page.key]
                        ?? page.rawData.flatMap { AnimatedImageData.isAnimated($0) ? $0 : nil }

                    ZStack {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { onDismiss() }

                        if let image = activeImage {
                            let fitted = fittedSize(
                                imageSize: image.size,
                                maxWidth: maxImageWidth,
                                maxHeight: maxImageHeight
                            )
                            Group {
                                if let activeAnimatedData {
                                    AnimatedPlatformImageView(
                                        animatedData: activeAnimatedData,
                                        fallbackImage: image
                                    )
                                } else {
                                    Image(nsImage: image)
                                        .resizable()
                                        .interpolation(.high)
                                        .aspectRatio(contentMode: .fit)
                                }
                            }
                            .frame(width: fitted.width, height: fitted.height)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
                            .scaleEffect(zoomScale)
                            .offset(panOffset)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                toggleZoom()
                            }
                            .onTapGesture(count: 1) {
                                // Absorb clicks on the image itself so backdrop tap doesn't fire.
                            }
                            .gesture(panGesture)
                            .contextMenu {
                                imageContextMenu(for: page, image: image)
                            }
                        } else {
                            ProgressView()
                                .controlSize(.large)
                                .tint(.white)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }

                // Top floating bar (title, counter, actions, close)
                VStack {
                    topBar(for: page)
                    Spacer()
                }
                .padding(.top, 14)
                .padding(.horizontal, 16)

                // Left / Right navigation arrows for multi-image conversations
                if item.pages.count > 1 {
                    HStack {
                        navButton(systemImage: "chevron.left", enabled: canGoPrevious) {
                            step(-1)
                        }
                        Spacer()
                        navButton(systemImage: "chevron.right", enabled: canGoNext) {
                            step(1)
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
        }
        .ignoresSafeArea()
        .task(id: currentPage?.key) {
            await loadFullCurrentPage()
        }
        .onAppear {
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
        }
    }

    @ViewBuilder
    private func topBar(for page: MacImageLightboxPage) -> some View {
        let activeImage = loadedImages[page.key] ?? page.initialImage
        let loadURL: (@MainActor () async -> URL?) = {
            if let cached = loadedFileURLs[page.key] { return cached }
            return await page.loadFileURL?()
        }

        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(page.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if item.pages.count > 1 {
                    Text("\(currentIndex + 1) / \(item.pages.count)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.48), in: Capsule())

            Spacer(minLength: 12)

            HStack(spacing: 6) {
                actionButton(systemImage: "doc.on.doc", help: String(localized: "chat.image.menu.copy_image")) {
                    MacChatImageActions.copyImage(image: activeImage, rawData: page.rawData, loadFileURL: loadURL)
                }
                actionButton(systemImage: "square.and.arrow.down", help: String(localized: "chat.image.menu.save_as")) {
                    MacChatImageActions.saveImage(suggestedName: page.title, image: activeImage, rawData: page.rawData, loadFileURL: loadURL)
                }
                actionButton(systemImage: "arrow.up.forward.app", help: String(localized: "chat.image.menu.open_default")) {
                    MacChatImageActions.openWithDefaultApp(suggestedName: page.title, image: activeImage, rawData: page.rawData, loadFileURL: loadURL)
                }
                actionButton(systemImage: "xmark", help: "Close (Esc)") {
                    onDismiss()
                }
            }
        }
    }

    private func actionButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.48), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(help)
    }

    private func navButton(systemImage: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 0.92 : 0.25))
                .frame(width: 40, height: 40)
                .background(.black.opacity(enabled ? 0.52 : 0.24), in: Circle())
                .overlay(Circle().stroke(.white.opacity(enabled ? 0.16 : 0.06), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .pointerStyle(enabled ? .link : .default)
    }

    @ViewBuilder
    private func imageContextMenu(for page: MacImageLightboxPage, image: NSImage) -> some View {
        let loadURL: (@MainActor () async -> URL?) = {
            if let cached = loadedFileURLs[page.key] { return cached }
            return await page.loadFileURL?()
        }
        Button {
            MacChatImageActions.copyImage(image: image, rawData: page.rawData, loadFileURL: loadURL)
        } label: {
            Label("chat.image.menu.copy_image", systemImage: "doc.on.doc")
        }
        Button {
            MacChatImageActions.saveImage(suggestedName: page.title, image: image, rawData: page.rawData, loadFileURL: loadURL)
        } label: {
            Label("chat.image.menu.save_as", systemImage: "square.and.arrow.down")
        }
        Button {
            MacChatImageActions.openWithDefaultApp(suggestedName: page.title, image: image, rawData: page.rawData, loadFileURL: loadURL)
        } label: {
            Label("chat.image.menu.open_default", systemImage: "arrow.up.forward.app")
        }
        let localURL = MacChatImageActions.localFileURL(for: page.ref)
        let trimmedRef = page.ref?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard zoomScale > 1.01 else { return }
                panOffset = CGSize(
                    width: dragStartOffset.width + value.translation.width,
                    height: dragStartOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                dragStartOffset = panOffset
            }
    }

    private func toggleZoom() {
        withAnimation(.easeInOut(duration: 0.16)) {
            if zoomScale > 1.05 {
                resetZoom()
            } else {
                zoomScale = 2.0
                panOffset = .zero
                dragStartOffset = .zero
            }
        }
    }

    private func adjustZoom(by delta: CGFloat) {
        withAnimation(.easeInOut(duration: 0.12)) {
            let next = min(5.0, max(1.0, zoomScale + delta))
            zoomScale = next
            if next <= 1.01 {
                panOffset = .zero
                dragStartOffset = .zero
            }
        }
    }

    private func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
        dragStartOffset = .zero
    }

    private func step(_ delta: Int) {
        let target = currentIndex + delta
        guard item.pages.indices.contains(target) else { return }
        resetZoom()
        currentIndex = target
    }

    private func fittedSize(imageSize: NSSize, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: maxWidth, height: maxHeight)
        }
        let scale = min(maxWidth / imageSize.width, maxHeight / imageSize.height)
        return CGSize(
            width: max(1, (imageSize.width * scale).rounded()),
            height: max(1, (imageSize.height * scale).rounded())
        )
    }

    private func loadFullCurrentPage() async {
        guard let page = currentPage else { return }
        if loadedImages[page.key] != nil { return }
        if let rawData = page.rawData {
            let (decoded, animated) = await Task.detached(priority: .userInitiated) { () -> (NSImage?, Data?) in
                let anim: Data? = AnimatedImageData.isAnimated(rawData) ? rawData : nil
                return (MacImageLightboxItem.decodeImage(data: rawData), anim)
            }.value
            if let decoded {
                loadedImages[page.key] = decoded
            }
            if let animated {
                loadedAnimatedData[page.key] = animated
            }
            return
        }
        guard let url = await page.loadFileURL?() else { return }
        loadedFileURLs[page.key] = url
        let (decoded, animated) = await Task.detached(priority: .userInitiated) { () -> (NSImage?, Data?) in
            let anim: Data? = if AnimatedImageData.isAnimated(at: url), let raw = try? Data(contentsOf: url) {
                raw
            } else {
                nil
            }
            return (MacImageLightboxItem.decodeImage(from: url), anim)
        }.value
        if let decoded {
            loadedImages[page.key] = decoded
        }
        if let animated {
            loadedAnimatedData[page.key] = animated
        }
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
                if let page = currentPage {
                    let activeImage = loadedImages[page.key] ?? page.initialImage
                    let loadURL: (@MainActor () async -> URL?) = {
                        if let cached = loadedFileURLs[page.key] { return cached }
                        return await page.loadFileURL?()
                    }
                    MacChatImageActions.copyImage(image: activeImage, rawData: page.rawData, loadFileURL: loadURL)
                }
                return nil
            }
            switch event.keyCode {
            case 53, 49: // Escape, Space
                onDismiss()
                return nil
            case 123, 126: // Left Arrow, Up Arrow
                step(-1)
                return nil
            case 124, 125: // Right Arrow, Down Arrow
                step(1)
                return nil
            case 24: // + / =
                adjustZoom(by: 0.5)
                return nil
            case 27: // -
                adjustZoom(by: -0.5)
                return nil
            case 29: // 0
                withAnimation(.easeInOut(duration: 0.14)) { resetZoom() }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
#endif
