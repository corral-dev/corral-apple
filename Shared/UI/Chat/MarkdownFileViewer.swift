import CryptoKit
import ImageIO
import QuickLook
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Full-screen Markdown document reader supporting multi-layer navigation
/// inside a single `NavigationStack`, in-viewer Quick Look for non-Markdown
/// linked files, Rendered/Source switching, outline & line/anchor jumping, and
/// external URL opening.
struct MarkdownFileViewer: View {
    let presentation: ChatFileLoader.MarkdownPresentation
    let hostID: String
    var loader: ChatFileLoader? = nil
    var onRetry: () -> Void
    var onDismiss: () -> Void
    var onSystemPreview: ((URL) -> Void)? = nil
    var onOpenLocalLink: (([String], ChatFileLink) -> ChatFileLoader.MarkdownPresentation?)? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var localStack: [ChatFileLoader.MarkdownPresentation] = []
    @State private var localQuickLookURL: URL?
    #if os(iOS)
    @State private var localFloatingImage: FloatingImagePreviewItem?
    #endif

    private var pushedIDsBinding: Binding<[UUID]> {
        if let loader {
            return Binding(
                get: { loader.pushedMarkdownIDs },
                set: { loader.pushedMarkdownIDs = $0 }
            )
        }
        return Binding(
            get: { localStack.map(\.id) },
            set: { newIDs in
                let remaining = Set(newIDs)
                localStack = newIDs.compactMap { id in
                    localStack.first(where: { $0.id == id && remaining.contains($0.id) })
                }
            }
        )
    }

    private var quickLookBinding: Binding<URL?> {
        if let loader {
            return Binding(
                get: { loader.viewerQuickLookURL },
                set: { loader.viewerQuickLookURL = $0 }
            )
        }
        return $localQuickLookURL
    }

    #if os(iOS)
    private var floatingImageBinding: Binding<FloatingImagePreviewItem?> {
        if let loader {
            return Binding(
                get: { loader.viewerFloatingImagePreview },
                set: { loader.viewerFloatingImagePreview = $0 }
            )
        }
        return $localFloatingImage
    }

    private func handleFloatingImagePreview(_ item: FloatingImagePreviewItem) {
        if let loader {
            loader.viewerFloatingImagePreview = item
        } else {
            localFloatingImage = item
        }
    }
    #endif

    private func layerPresentation(for layerID: UUID) -> ChatFileLoader.MarkdownPresentation? {
        if let loader {
            return loader.presentation(for: layerID)
        }
        if presentation.id == layerID {
            return presentation
        }
        return localStack.first(where: { $0.id == layerID })
    }

    private func openNestedLink(from layer: ChatFileLoader.MarkdownPresentation, link: ChatFileLink) {
        if let loader {
            loader.openFromViewer(seq: layer.seq, via: layer.childVia, link: link)
            return
        }
        if let onOpenLocalLink, let next = onOpenLocalLink(layer.childVia, link) {
            if case .loaded(let file) = next.phase, !file.isMarkdown {
                localQuickLookURL = file.localURL
            } else {
                localStack.append(next)
            }
        }
    }

    private func handleSystemPreview(_ url: URL) {
        if let loader {
            loader.viewerQuickLookURL = url
        } else if onOpenLocalLink != nil {
            localQuickLookURL = url
        } else if let onSystemPreview {
            onDismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                onSystemPreview(url)
            }
        } else {
            localQuickLookURL = url
        }
    }

    var body: some View {
        let rootLayer = loader?.markdownPresentation ?? presentation
        NavigationStack(path: pushedIDsBinding) {
            pageView(for: rootLayer, isRoot: true)
                .navigationDestination(for: UUID.self) { layerID in
                    if let layer = layerPresentation(for: layerID) {
                        pageView(for: layer, isRoot: false)
                    } else {
                        ContentUnavailableView(
                            "chat.file.unavailable.title",
                            systemImage: "doc.text.magnifyingglass"
                        )
                    }
                }
        }
        .quickLookPreview(quickLookBinding)
        #if os(iOS)
        .floatingImagePreview(floatingImageBinding)
        .overlay {
            if let download = loader?.nonMarkdownDownload, download.error == nil {
                inViewerDownloadOverlay(download)
            }
        }
        .alert(
            "chat.file.unavailable.title",
            isPresented: Binding(
                get: { loader?.nonMarkdownDownload?.error != nil },
                set: { if !$0 { loader?.dismissNonMarkdown() } }
            )
        ) {
            Button("action.retry") { loader?.retryNonMarkdown() }
            Button("action.cancel", role: .cancel) { loader?.dismissNonMarkdown() }
        } message: {
            Text(verbatim: loader?.nonMarkdownDownload?.error ?? "")
        }
        #endif
    }

    @ViewBuilder
    private func pageView(
        for layer: ChatFileLoader.MarkdownPresentation,
        isRoot: Bool
    ) -> some View {
        let onRetryLayer: () -> Void = {
            if let loader {
                loader.retryMarkdown(layerID: layer.id)
            } else if isRoot {
                onRetry()
            }
        }
        let onNested: (ChatFileLink) -> Void = { link in
            openNestedLink(from: layer, link: link)
        }
        let onPreviewFallback: (_ title: String, _ image: PlatformImage, _ fileURL: URL?) -> Void = { title, _, fileURL in
            #if !os(iOS)
            if let fileURL {
                handleSystemPreview(fileURL)
            }
            #else
            if let fileURL {
                handleFloatingImagePreview(FloatingImagePreviewItem(title: title, fileURL: fileURL))
            }
            #endif
        }
        #if os(iOS)
        MarkdownFilePageView(
            presentation: layer,
            hostID: hostID,
            loader: loader,
            canOpenNestedFiles: loader != nil || onOpenLocalLink != nil,
            onRetry: onRetryLayer,
            onDismiss: onDismiss,
            onSystemPreview: handleSystemPreview,
            onFloatingImagePreview: { item in
                handleFloatingImagePreview(item)
            },
            onImagePreview: onPreviewFallback,
            onOpenNestedLink: onNested
        )
        #else
        MarkdownFilePageView(
            presentation: layer,
            hostID: hostID,
            loader: loader,
            canOpenNestedFiles: loader != nil || onOpenLocalLink != nil,
            onRetry: onRetryLayer,
            onDismiss: onDismiss,
            onSystemPreview: handleSystemPreview,
            onImagePreview: onPreviewFallback,
            onOpenNestedLink: onNested
        )
        #endif
    }

    private func inViewerDownloadOverlay(_ download: ChatFileLoader.NonMarkdownDownload) -> some View {
        VStack(spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                if let progress = download.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 140)
                } else {
                    ProgressView()
                }
                Text("chat.file.loading_named \(download.link.displayName)")
                    .interfaceFont(.footnote.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("action.cancel") {
                    loader?.dismissNonMarkdown()
                }
                .interfaceFont(.footnote.weight(.medium))
                .foregroundStyle(Palette.accent)
            }
        }
        .padding(.horizontal, Space.base)
        .padding(.vertical, Space.md)
        .modifier(FloatingCapsuleSurface(shape: Capsule(), reduceTransparency: reduceTransparency, colorScheme: colorScheme))
        .padding(Space.base)
    }
}

// MARK: - Single Document Layer Page

private struct MarkdownFilePageView: View {
    struct ScrollTarget: Equatable {
        let id = UUID()
        let blockID: Int
        let anchor: UnitPoint
        let highlight: Bool
    }

    let presentation: ChatFileLoader.MarkdownPresentation
    let hostID: String
    let loader: ChatFileLoader?
    let canOpenNestedFiles: Bool
    let onRetry: () -> Void
    let onDismiss: () -> Void
    let onSystemPreview: ((URL) -> Void)?
    #if os(iOS)
    let onFloatingImagePreview: ((FloatingImagePreviewItem) -> Void)?
    #endif
    let onImagePreview: ((_ title: String, _ image: PlatformImage, _ fileURL: URL?) -> Void)?
    let onOpenNestedLink: (ChatFileLink) -> Void

    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.openURL) private var openURL

    @State private var viewMode: ViewMode = .rendered
    @State private var document: MarkdownDocument?
    @State private var rawSource: String?
    @State private var isDecoding = false
    @State private var showDecodingSpinner = false
    @State private var nonUTF8 = false
    @State private var noticeMessage: String?
    @State private var noticeTask: Task<Void, Never>?
    @State private var pendingScrollTarget: ScrollTarget?
    @State private var highlightedBlockID: Int?
    @State private var highlightClearTask: Task<Void, Never>?
    @State private var appliedInitialTarget = false

    private enum ViewMode: Hashable {
        case rendered
        case source
    }

    private var loadedFile: LoadedChatFile? {
        if case .loaded(let file) = presentation.phase { return file }
        return nil
    }

    private static var canvasBackground: Color {
        Palette.pageCanvas
    }

    private static var surfaceBackground: Color {
        Palette.elevatedCanvas
    }

    private static var surfaceHeaderBackground: Color {
        Palette.pageCanvas
    }

    var body: some View {
        Group {
            switch presentation.phase {
            case .loading(let progress):
                loadingView(progress: progress)
            case .failed(let message):
                errorView(message: message)
            case .loaded(let file):
                loadedContent(file: file)
            }
        }
        .background(Self.canvasBackground)
        .navigationTitle(loadedFile?.name ?? presentation.link.displayName)
        .inlineNavigationTitle()
        .toolbar { toolbarContent }
        .task(id: loadedFile?.id) {
            await prepareDocument()
        }
        .onDisappear {
            noticeTask?.cancel()
            highlightClearTask?.cancel()
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let file = loadedFile {
            ToolbarItemGroup(placement: .corralTrailing) {
                if !nonUTF8 && !(document?.truncatedToSource ?? false) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewMode = (viewMode == .rendered) ? .source : .rendered
                        }
                    } label: {
                        Label(
                            viewMode == .rendered ? "chat.file.switch_to_source" : "chat.file.switch_to_rendered",
                            systemImage: viewMode == .rendered ? "chevron.left.forwardslash.chevron.right" : "doc.richtext"
                        )
                    }
                    .labelStyle(.iconOnly)
                    .tint(.primary)
                }

                Menu {
                    if !nonUTF8 && !(document?.truncatedToSource ?? false) {
                        Picker("", selection: $viewMode) {
                            Label("chat.file.view.rendered", systemImage: "doc.richtext").tag(ViewMode.rendered)
                            Label("chat.file.view.source", systemImage: "chevron.left.forwardslash.chevron.right").tag(ViewMode.source)
                        }
                    }
                    ShareLink(item: file.localURL) {
                        Label("action.share", systemImage: "square.and.arrow.up")
                    }
                    if let rawSource {
                        Button {
                            PlatformPasteboard.copy(rawSource)
                            showNotice(String(localized: "chat.file.copied"))
                        } label: {
                            Label("chat.file.copy_markdown", systemImage: "doc.on.doc")
                        }
                    }
                    Button {
                        PlatformPasteboard.copy(file.displayPath)
                        showNotice(String(localized: "chat.file.copied_path"))
                    } label: {
                        Label("chat.file.copy_path", systemImage: "link")
                    }
                    if let onSystemPreview {
                        Button {
                            onSystemPreview(file.localURL)
                        } label: {
                            Label("chat.file.system_preview", systemImage: "eye")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .tint(.primary)
                .accessibilityLabel(Text("action.more"))
            }

            if #available(iOS 26.0, macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .corralTrailing)
            }
        }

        ToolbarItem(placement: .corralTrailing) {
            if #available(iOS 26.0, macOS 26.0, *) {
                Button(role: .close) {
                    onDismiss()
                }
                .tint(.primary)
            } else {
                Button("action.dismiss", systemImage: "xmark") {
                    onDismiss()
                }
                .labelStyle(.iconOnly)
                .tint(.primary)
            }
        }
    }

    // MARK: - States

    private func loadingView(progress: Double?) -> some View {
        VStack(spacing: Space.base * interfaceScale) {
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 220)
            } else {
                ProgressView()
            }
            Text("chat.file.loading")
                .interfaceFont(.subheadline)
                .foregroundStyle(.secondary)
            Text(verbatim: presentation.link.displayName)
                .interfaceFont(.footnote)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(message: String) -> some View {
        ContentUnavailableView {
            Label("chat.file.unavailable.title", systemImage: "doc.text.magnifyingglass")
        } description: {
            Text(verbatim: message)
        } actions: {
            Button("action.retry", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func loadedContent(file: LoadedChatFile) -> some View {
        ZStack(alignment: .top) {
            if isDecoding {
                if showDecodingSpinner {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Self.canvasBackground.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if nonUTF8 {
                ContentUnavailableView {
                    Label("chat.file.unavailable.title", systemImage: "doc")
                } description: {
                    Text(verbatim: file.mime)
                } actions: {
                    ShareLink(item: file.localURL) {
                        Label("action.share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewMode == .source || document?.truncatedToSource == true, let rawSource {
                MarkdownSourceScrollView(
                    source: rawSource,
                    targetLine: file.targetLine,
                    header: { documentMetadataHeader(file: file, showOutline: false) },
                    truncatedNotice: document?.truncatedToSource == true
                        ? String(localized: "chat.file.large_source_notice")
                        : nil,
                    canvasBackground: Self.canvasBackground
                )
            } else if let document {
                MarkdownRenderedScrollView(
                    document: document,
                    hostID: hostID,
                    seq: presentation.seq,
                    childVia: presentation.childVia,
                    documentDirectory: file.localURL.deletingLastPathComponent(),
                    loader: loader,
                    colorScheme: colorScheme,
                    canvasBackground: Self.canvasBackground,
                    surfaceBackground: Self.surfaceBackground,
                    surfaceHeaderBackground: Self.surfaceHeaderBackground,
                    scrollTarget: pendingScrollTarget,
                    highlightedBlockID: highlightedBlockID,
                    header: { documentMetadataHeader(file: file, showOutline: true) },
                    linkHandler: { url in
                        handleInDocumentLink(url)
                    },
                    onSystemPreview: onSystemPreview,
                    onImagePreview: { tappedImage, bitmap, previewURL in
                        openEmbeddedImageGallery(
                            tappedImage: tappedImage,
                            bitmap: bitmap,
                            previewURL: previewURL,
                            in: document,
                            file: file
                        )
                    }
                )
            }

            if let noticeMessage {
                noticeBanner(message: noticeMessage)
                    .padding(.top, Space.sm)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func openEmbeddedImageGallery(
        tappedImage: MarkdownDocument.EmbeddedImage,
        bitmap: PlatformImage,
        previewURL: URL?,
        in document: MarkdownDocument,
        file: LoadedChatFile
    ) {
        #if os(iOS)
        let allImages = document.embeddedImages
        let initialIndex = allImages.firstIndex(where: { $0.id == tappedImage.id }) ?? 0
        let docDir = file.localURL.deletingLastPathComponent()
        let seq = presentation.seq
        let via = presentation.childVia
        let weakLoader = loader
        let pages: [FloatingImagePage]
        if allImages.isEmpty {
            pages = [
                FloatingImagePage(
                    key: tappedImage.id,
                    title: tappedImage.displayName,
                    initialImage: bitmap,
                    fileURL: previewURL
                )
            ]
        } else {
            pages = allImages.map { embedded in
                let isTapped = embedded.id == tappedImage.id
                let memKey = MarkdownImageCache.cacheKey(
                    hostID: weakLoader?.hostID,
                    seq: seq,
                    via: via,
                    ref: embedded.ref
                )
                let cachedBitmap = isTapped ? bitmap : MarkdownImageCache.memory.object(forKey: memKey as NSString)
                let cachedAnimated = MarkdownImageCache.animatedMemory.object(forKey: memKey as NSString) as Data?
                let cachedURL = isTapped
                    ? previewURL
                    : (weakLoader?.cachedEmbeddedFile(seq: seq, via: via, ref: embedded.ref)?.localURL
                        ?? MarkdownImageCache.cachedLocalPreviewURL(for: embedded.ref, relativeTo: docDir))
                let ref = embedded.ref
                let loaderClosure: (@MainActor () async -> FloatingImagePreviewItem.LoadedPayload?)?
                if cachedBitmap != nil && cachedURL != nil {
                    loaderClosure = nil
                } else {
                    loaderClosure = {
                        if case .loaded(let img, let url, let anim) = await MarkdownImageCache.resolveEmbeddedImage(
                            ref: ref,
                            seq: seq,
                            via: via,
                            documentDirectory: docDir,
                            loader: weakLoader
                        ) {
                            return FloatingImagePreviewItem.LoadedPayload(image: img, fileURL: url, animatedData: anim)
                        }
                        return nil
                    }
                }
                return FloatingImagePage(
                    key: embedded.id,
                    title: embedded.displayName,
                    initialImage: cachedBitmap,
                    fileURL: cachedURL,
                    animatedData: cachedAnimated,
                    loadFull: loaderClosure
                )
            }
        }
        onFloatingImagePreview?(FloatingImagePreviewItem(pages: pages, initialIndex: initialIndex))
        #else
        onImagePreview?(tappedImage.displayName, bitmap, previewURL)
        #endif
    }

    @ViewBuilder
    private func documentMetadataHeader(file: LoadedChatFile, showOutline: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
            Button {
                PlatformPasteboard.copy(file.displayPath)
                showNotice(String(localized: "chat.file.copied_path"))
            } label: {
                HStack(spacing: Space.xs) {
                    Image(systemName: "folder")
                        .interfaceFont(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(verbatim: file.displayPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: Space.sm * interfaceScale) {
                Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                    .interfaceFont(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()

                if !presentation.via.isEmpty {
                    Label {
                        Text(verbatim: "\(presentation.via.count + 1)")
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "arrow.turn.down.right")
                    }
                    .interfaceFont(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Self.surfaceBackground, in: Capsule())
                }

                if let line = file.targetLine {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewMode = (viewMode == .source) ? .rendered : .source
                        }
                    } label: {
                        Text("chat.file.line_badge \(line)")
                            .interfaceFont(.caption2.weight(.semibold))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Palette.accent.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)

                if showOutline,
                   let document,
                   document.headings.count >= 2,
                   !document.truncatedToSource {
                    Menu {
                        ForEach(document.headings) { item in
                            Button {
                                triggerScroll(blockID: item.id, anchor: .top, highlight: true)
                            } label: {
                                Text(verbatim: String(repeating: "  ", count: max(0, item.level - 1)) + item.title)
                            }
                        }
                    } label: {
                        Label("chat.file.outline", systemImage: "list.bullet.indent")
                            .interfaceFont(.caption.weight(.medium))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Palette.accent.opacity(0.10), in: Capsule())
                    }
                }
            }

            Divider()
                .opacity(0.6)
                .padding(.top, Space.xs)
        }
        .padding(.bottom, Space.xs)
    }

    private func noticeBanner(message: String) -> some View {
        HStack(spacing: Space.xs * interfaceScale) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Palette.accent)
            Text(verbatim: message)
                .interfaceFont(.footnote.weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .modifier(FloatingCapsuleSurface(shape: Capsule(), reduceTransparency: reduceTransparency, colorScheme: colorScheme))
    }

    // MARK: - Helpers

    private func prepareDocument() async {
        guard let file = loadedFile else {
            document = nil
            rawSource = nil
            nonUTF8 = false
            appliedInitialTarget = false
            return
        }
        isDecoding = true
        showDecodingSpinner = false
        let spinnerTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            if isDecoding {
                showDecodingSpinner = true
            }
        }
        let fileURL = file.localURL
        let parsed: (String?, MarkdownDocument?) = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
                return (nil, nil)
            }
            return (text, MarkdownDocument.parse(text))
        }.value
        spinnerTask.cancel()

        isDecoding = false
        showDecodingSpinner = false
        if let text = parsed.0, let doc = parsed.1 {
            rawSource = text
            document = doc
            nonUTF8 = false
            if file.targetLine != nil && viewMode == .rendered && doc.truncatedToSource {
                viewMode = .source
            } else if !appliedInitialTarget {
                appliedInitialTarget = true
                if let line = file.targetLine, let blockID = doc.blockID(forLine: line) {
                    triggerScroll(blockID: blockID, anchor: .center, highlight: true)
                } else if let anchor = file.targetAnchor, let blockID = doc.blockID(forAnchor: anchor) {
                    triggerScroll(blockID: blockID, anchor: .top, highlight: true)
                }
            }
        } else {
            rawSource = nil
            document = nil
            nonUTF8 = true
        }
    }

    private func triggerScroll(blockID: Int, anchor: UnitPoint, highlight: Bool) {
        pendingScrollTarget = ScrollTarget(blockID: blockID, anchor: anchor, highlight: highlight)
        if highlight {
            highlightClearTask?.cancel()
            withAnimation(.easeInOut(duration: 0.2)) {
                highlightedBlockID = blockID
            }
            highlightClearTask = Task {
                try? await Task.sleep(for: .seconds(2.4))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.35)) {
                    highlightedBlockID = nil
                }
            }
        }
    }

    /// Routes in-document links:
    /// - `#anchor` scrolls to matching heading in the same document
    /// - host file links (`file://` or relative/absolute paths) push/preview via `media.file`
    /// - external URLs (`http(s)` / `mailto:`) open via system handler.
    private func handleInDocumentLink(_ url: URL) -> (() -> Void)? {
        let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("#"), let doc = document {
            let fragment = String(raw.dropFirst())
            if let blockID = doc.blockID(forAnchor: fragment) {
                return { [self] in
                    triggerScroll(blockID: blockID, anchor: .top, highlight: true)
                }
            }
            return {}
        }

        if let link = ChatFileLink.classify(url) {
            if canOpenNestedFiles {
                return { [self] in
                    onOpenNestedLink(link)
                }
            }
            return { [self] in
                showNotice(String(localized: "chat.file.secondary_link_unsupported"))
            }
        }

        if let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
            return {
                openURL(url)
            }
        }
        return {}
    }

    private func showNotice(_ message: String) {
        noticeTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            noticeMessage = message
        }
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                noticeMessage = nil
            }
        }
    }
}

// MARK: - Rendered Markdown View

private struct MarkdownRenderedScrollView<Header: View>: View {
    let document: MarkdownDocument
    let hostID: String
    let seq: Int
    let childVia: [String]
    let documentDirectory: URL
    let loader: ChatFileLoader?
    let colorScheme: ColorScheme
    let canvasBackground: Color
    let surfaceBackground: Color
    let surfaceHeaderBackground: Color
    let scrollTarget: MarkdownFilePageView.ScrollTarget?
    let highlightedBlockID: Int?
    @ViewBuilder let header: () -> Header
    let linkHandler: (URL) -> (() -> Void)?
    let onSystemPreview: ((URL) -> Void)?
    let onImagePreview: ((_ image: MarkdownDocument.EmbeddedImage, _ bitmap: PlatformImage, _ fileURL: URL?) -> Void)?

    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.md * interfaceScale) {
                    header()

                    ForEach(Array(document.blocks.enumerated()), id: \.element.id) { index, block in
                        blockRow(block, isFirst: index == 0)
                            .id(block.id)
                    }
                }
                .padding(.horizontal, Space.base)
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(canvasBackground)
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(target.blockID, anchor: target.anchor)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func blockRow(_ block: MarkdownDocument.Block, isFirst: Bool) -> some View {
        let isHighlighted = highlightedBlockID == block.id
        blockView(block, isFirst: isFirst)
            .overlay(alignment: .leading) {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Palette.accent)
                        .frame(width: 3)
                        .offset(x: -Space.sm)
                }
            }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownDocument.Block, isFirst: Bool) -> some View {
        switch block {
        case .heading(_, let level, let text):
            let scale: CGFloat = switch level {
            case 1: 1.44
            case 2: 1.24
            case 3: 1.12
            default: 1.04
            }
            VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                SelectableAttributedText(
                    attributed: ChatMarkdown.styledInline(text, scale: scale, baseWeight: .semibold),
                    foreground: .primary,
                    tint: Palette.accent,
                    fontStyle: .bubbleBody,
                    maxHeight: nil,
                    linkHandler: linkHandler
                )
                if level == 1 {
                    Divider().opacity(0.45)
                }
            }
            .padding(.top, isFirst ? 0 : (level <= 2 ? Space.md : Space.xs))

        case .paragraph(_, let text):
            SelectableAttributedText(
                attributed: ChatMarkdown.styledInline(text),
                foreground: .primary,
                tint: Palette.accent,
                fontStyle: .bubbleBody,
                maxHeight: nil,
                linkHandler: linkHandler
            )

        case .image(_, let image):
            MarkdownImageBlockView(
                image: image,
                seq: seq,
                via: childVia,
                documentDirectory: documentDirectory,
                loader: loader,
                surfaceBackground: surfaceBackground,
                linkHandler: linkHandler,
                onSystemPreview: onSystemPreview,
                onImagePreview: onImagePreview
            )

        case .list(_, let items):
            VStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.sm * interfaceScale) {
                            listMarker(for: item)
                            if !item.text.characters.isEmpty {
                                SelectableAttributedText(
                                    attributed: ChatMarkdown.styledInline(item.text),
                                    foreground: .primary,
                                    tint: Palette.accent,
                                    fontStyle: .bubbleBody,
                                    maxHeight: nil,
                                    linkHandler: linkHandler
                                )
                            } else {
                                Spacer(minLength: 0)
                            }
                        }
                        ForEach(item.images) { embedded in
                            MarkdownImageBlockView(
                                image: embedded,
                                seq: seq,
                                via: childVia,
                                documentDirectory: documentDirectory,
                                loader: loader,
                                surfaceBackground: surfaceBackground,
                                linkHandler: linkHandler,
                                onSystemPreview: onSystemPreview,
                                onImagePreview: onImagePreview
                            )
                            .padding(.leading, Space.lg * interfaceScale)
                        }
                    }
                    .padding(.leading, CGFloat(item.depth) * 18 * interfaceScale)
                }
            }

        case .codeBlock(_, let language, let code, let diagram):
            if let diagram {
                MarkdownDiagramBlockView(
                    hostID: hostID,
                    diagram: diagram,
                    language: language,
                    code: code,
                    colorScheme: colorScheme,
                    surfaceBackground: surfaceBackground,
                    surfaceHeaderBackground: surfaceHeaderBackground
                )
            } else {
                MarkdownCodeBlockView(
                    language: language,
                    code: code,
                    surfaceBackground: surfaceBackground,
                    surfaceHeaderBackground: surfaceHeaderBackground
                )
            }

        case .blockQuote(_, let text, let images):
            HStack(alignment: .top, spacing: Space.sm * interfaceScale) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Palette.accent.opacity(0.7))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
                    if !text.characters.isEmpty {
                        SelectableAttributedText(
                            attributed: ChatMarkdown.styledInline(text),
                            foreground: .secondary,
                            tint: Palette.accent,
                            fontStyle: .bubbleBody,
                            maxHeight: nil,
                            linkHandler: linkHandler
                        )
                    }
                    ForEach(images) { embedded in
                        MarkdownImageBlockView(
                            image: embedded,
                            seq: seq,
                            via: childVia,
                            documentDirectory: documentDirectory,
                            loader: loader,
                            surfaceBackground: surfaceBackground,
                            linkHandler: linkHandler,
                            onSystemPreview: onSystemPreview
                        )
                    }
                }
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                surfaceBackground.opacity(0.75),
                in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
            )

        case .table(_, let alignments, let headers, let rows):
            MarkdownGridTableView(
                alignments: alignments,
                headers: headers,
                rows: rows,
                surfaceBackground: surfaceBackground,
                surfaceHeaderBackground: surfaceHeaderBackground,
                linkHandler: linkHandler
            )

        case .thematicBreak:
            Divider()
                .opacity(0.7)
                .padding(.vertical, Space.xs)
        }
    }

    @ViewBuilder
    private func listMarker(for item: MarkdownDocument.ListItem) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .sessionFont(.bubbleBody)
                .foregroundStyle(checked ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.tertiary))
        } else if item.ordered {
            Text(verbatim: "\(item.ordinal).")
                .sessionFont(.bubbleBody)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        } else {
            Text(verbatim: "•")
                .sessionFont(.bubbleBody)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
        }
    }
}

private struct MarkdownCodeBlockView: View {
    let language: String?
    let code: String
    let surfaceBackground: Color
    let surfaceHeaderBackground: Color

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language?.isEmpty == false ? language! : "code")
                    .interfaceFont(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .textCase(.lowercase)
                Spacer(minLength: 0)
                Button {
                    copy()
                } label: {
                    Label(
                        copied ? "chat.file.copied" : "chat.file.copy_code",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                    .interfaceFont(.caption.weight(.medium))
                    .foregroundStyle(copied ? Palette.accent : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .background(surfaceHeaderBackground)

            Divider().opacity(0.5)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(Space.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(surfaceBackground)
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func copy() {
        PlatformPasteboard.copy(code)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

private struct MarkdownDiagramBlockView: View {
    let hostID: String
    let diagram: ChatDiagramBlock
    let language: String?
    let code: String
    let colorScheme: ColorScheme
    let surfaceBackground: Color
    let surfaceHeaderBackground: Color

    @State private var drawing: ChatDiagramDrawing?
    @State private var inspection: ChatDiagramInspection?

    var body: some View {
        Group {
            if let drawing {
                Button {
                    inspection = ChatDiagramInspection(drawing: drawing, source: code)
                } label: {
                    Image(platformImage: drawing.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 360)
                        .padding(Space.sm)
                        .background(
                            surfaceBackground,
                            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                }
                .buttonStyle(PressableButtonStyle())
            } else {
                MarkdownCodeBlockView(
                    language: language,
                    code: code,
                    surfaceBackground: surfaceBackground,
                    surfaceHeaderBackground: surfaceHeaderBackground
                )
            }
        }
        .task(id: "\(hostID)|\(colorScheme)|\(code)") {
            ChatDiagramRenderer.shared.allow(host: hostID)
            drawing = await ChatDiagramRenderer.shared.render(
                host: hostID,
                block: diagram,
                dark: colorScheme == .dark
            )
        }
        .sheet(item: $inspection) { item in
            ChatDiagramViewer(inspection: item)
        }
    }
}

private struct MarkdownGridTableView: View {
    let alignments: [PresentationIntent.TableColumn.Alignment]
    let headers: [AttributedString]
    let rows: [[AttributedString]]
    let surfaceBackground: Color
    let surfaceHeaderBackground: Color
    let linkHandler: (URL) -> (() -> Void)?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { col, cell in
                        cellView(cell, column: col, isHeader: true)
                    }
                }
                .background(surfaceHeaderBackground)

                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider().opacity(0.5)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            cellView(cell, column: col, isHeader: false)
                        }
                    }
                }
            }
            .background(surfaceBackground)
            .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
            )
        }
    }

    private func cellView(_ text: AttributedString, column: Int, isHeader: Bool) -> some View {
        let styled = ChatMarkdown.styledInline(
            text,
            scale: 0.92,
            baseWeight: isHeader ? .semibold : .regular
        )
        return SelectableAttributedText(
            attributed: styled,
            foreground: .primary,
            tint: Palette.accent,
            fontStyle: .bubbleBody,
            maxHeight: nil,
            linkHandler: linkHandler
        )
        .frame(minWidth: 96, maxWidth: 260, alignment: alignment(for: column))
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
    }

    private func alignment(for column: Int) -> Alignment {
        guard column < alignments.count else { return .leading }
        switch alignments[column] {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }
}

// MARK: - Embedded Images

@MainActor
private enum MarkdownImageCache {
    static let memory: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 64
        return cache
    }()

    static let animatedMemory: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 16
        return cache
    }()

    nonisolated static let maxDecodedPixels = 2048
    static let maxRemoteBytes = 20 * 1024 * 1024

    static func cacheKey(hostID: String?, seq: Int, via: [String], ref: String) -> String {
        let raw = "\(hostID ?? "local")\u{1f}\(seq)\u{1f}\(via.joined(separator: "\u{1e}"))\u{1f}\(ref)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func remoteDiskURL(for urlString: String) -> URL {
        let digest = SHA256.hash(data: Data(urlString.utf8)).map { String(format: "%02x", $0) }.joined()
        return AppStorageLocation.cachesDirectory
            .appendingPathComponent("markdown-remote-images", isDirectory: true)
            .appendingPathComponent(digest)
    }

    static func cost(of image: PlatformImage) -> Int {
        guard let cgImage = image.corralCGImage else { return 1 }
        return cgImage.bytesPerRow * cgImage.height
    }

    nonisolated static func decodeCGImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDecodedPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func decodeDataURI(_ ref: String) -> Data? {
        guard ref.lowercased().hasPrefix("data:"),
              let comma = ref.firstIndex(of: ",") else {
            return nil
        }
        let header = ref[..<comma].lowercased()
        let payload = String(ref[ref.index(after: comma)...])
        if header.contains(";base64") {
            return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        }
        return payload.removingPercentEncoding.flatMap { Data($0.utf8) }
    }

    nonisolated static func resolveLocalURL(ref: String, relativeTo directory: URL) -> URL? {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("file://"), let url = URL(string: trimmed) {
            return url
        }
        let withoutFragment = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmed
        let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? withoutFragment
        let decoded = withoutQuery.removingPercentEncoding ?? withoutQuery
        guard !decoded.isEmpty else { return nil }
        let expanded = (decoded as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded)
        }
        return directory.appendingPathComponent(expanded).standardizedFileURL
    }

    nonisolated static func fileExtension(for data: Data, fallbackURL: URL?) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if data.count >= 12,
           data.starts(with: [0x52, 0x49, 0x46, 0x46]),
           data[8..<12] == Data([0x57, 0x45, 0x42, 0x50]) {
            return "webp"
        }
        let ext = fallbackURL?.pathExtension.lowercased() ?? ""
        return ext.isEmpty ? "png" : ext
    }

    static func cachedLocalPreviewURL(for ref: String, relativeTo directory: URL) -> URL? {
        if let url = URL(string: ref), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            let disk = remoteDiskURL(for: url.absoluteString)
            return FileManager.default.fileExists(atPath: disk.path) ? disk : nil
        }
        return resolveLocalURL(ref: ref, relativeTo: directory)
    }

    enum ResolveOutcome {
        case loaded(PlatformImage, URL?, Data?)
        case failed(retryable: Bool)
        case cancelled
    }

    static func resolveEmbeddedImage(
        ref rawRef: String,
        seq: Int,
        via: [String],
        documentDirectory: URL,
        loader: ChatFileLoader?
    ) async -> ResolveOutcome {
        let memKey = cacheKey(hostID: loader?.hostID, seq: seq, via: via, ref: rawRef)
        if let hit = memory.object(forKey: memKey as NSString) {
            let previewURL = loader?.cachedEmbeddedFile(seq: seq, via: via, ref: rawRef)?.localURL
                ?? cachedLocalPreviewURL(for: rawRef, relativeTo: documentDirectory)
            let anim = animatedMemory.object(forKey: memKey as NSString) as Data?
            return .loaded(hit, previewURL, anim)
        }

        let ref = rawRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ref.isEmpty else { return .failed(retryable: false) }

        if ref.lowercased().hasPrefix("data:") {
            let (cgImage, animData): (CGImage?, Data?) = await Task.detached(priority: .userInitiated) {
                guard let data = decodeDataURI(ref) else { return (nil, nil) }
                let anim: Data? = AnimatedImageData.isAnimated(data) ? data : nil
                return (decodeCGImage(data), anim)
            }.value
            guard !Task.isCancelled else { return .cancelled }
            if let cgImage {
                let decoded = PlatformImage(corralCGImage: cgImage)
                memory.setObject(decoded, forKey: memKey as NSString, cost: cost(of: decoded))
                if let animData {
                    animatedMemory.setObject(animData as NSData, forKey: memKey as NSString, cost: animData.count)
                }
                return .loaded(decoded, nil, animData)
            }
            return .failed(retryable: false)
        }

        if let url = URL(string: ref),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            let diskURL = remoteDiskURL(for: url.absoluteString)
            if let existing = try? Data(contentsOf: diskURL),
               let cgImage = await Task.detached(priority: .userInitiated, operation: { decodeCGImage(existing) }).value {
                let decoded = PlatformImage(corralCGImage: cgImage)
                let animData: Data? = AnimatedImageData.isAnimated(existing) ? existing : nil
                memory.setObject(decoded, forKey: memKey as NSString, cost: cost(of: decoded))
                if let animData {
                    animatedMemory.setObject(animData as NSData, forKey: memKey as NSString, cost: animData.count)
                }
                return .loaded(decoded, diskURL, animData)
            }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                let (data, response) = try await URLSession.shared.data(for: request)
                guard !Task.isCancelled else { return .cancelled }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return .failed(retryable: http.statusCode >= 500)
                }
                guard !data.isEmpty, data.count <= maxRemoteBytes else {
                    return .failed(retryable: false)
                }
                let (cgImage, animData): (CGImage?, Data?) = await Task.detached(priority: .userInitiated) {
                    let anim: Data? = AnimatedImageData.isAnimated(data) ? data : nil
                    return (decodeCGImage(data), anim)
                }.value
                guard !Task.isCancelled else { return .cancelled }
                if let cgImage {
                    let decoded = PlatformImage(corralCGImage: cgImage)
                    let ext = fileExtension(for: data, fallbackURL: url)
                    let savedURL = diskURL.appendingPathExtension(ext)
                    try? FileManager.default.createDirectory(
                        at: savedURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try? data.write(to: savedURL, options: .atomic)
                    try? data.write(to: diskURL, options: .atomic)
                    memory.setObject(decoded, forKey: memKey as NSString, cost: cost(of: decoded))
                    if let animData {
                        animatedMemory.setObject(animData as NSData, forKey: memKey as NSString, cost: animData.count)
                    }
                    return .loaded(decoded, savedURL, animData)
                }
                return .failed(retryable: false)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed(retryable: true)
            }
        }

        if let loader {
            do {
                let loaded = try await loader.loadEmbeddedFile(seq: seq, via: via, ref: ref)
                guard !Task.isCancelled else { return .cancelled }
                let localURL = loaded.localURL
                let (cgImage, animData): (CGImage?, Data?) = await Task.detached(priority: .userInitiated) {
                    guard let data = try? Data(contentsOf: localURL) else { return (nil, nil) }
                    let anim: Data? = AnimatedImageData.isAnimated(data) ? data : nil
                    return (decodeCGImage(data), anim)
                }.value
                guard !Task.isCancelled else { return .cancelled }
                if let cgImage {
                    let decoded = PlatformImage(corralCGImage: cgImage)
                    memory.setObject(decoded, forKey: memKey as NSString, cost: cost(of: decoded))
                    if let animData {
                        animatedMemory.setObject(animData as NSData, forKey: memKey as NSString, cost: animData.count)
                    }
                    return .loaded(decoded, localURL, animData)
                }
                return .failed(retryable: false)
            } catch is CancellationError {
                return .cancelled
            } catch let remoteError as RemoteCallError where remoteError.code == WireProtocol.eNotFound {
                return .failed(retryable: false)
            } catch {
                return .failed(retryable: true)
            }
        }

        guard let localURL = resolveLocalURL(ref: ref, relativeTo: documentDirectory) else {
            return .failed(retryable: false)
        }
        let (cgImage, animData): (CGImage?, Data?) = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: localURL) else { return (nil, nil) }
            let anim: Data? = AnimatedImageData.isAnimated(data) ? data : nil
            return (decodeCGImage(data), anim)
        }.value
        guard !Task.isCancelled else { return .cancelled }
        if let cgImage {
            let decoded = PlatformImage(corralCGImage: cgImage)
            memory.setObject(decoded, forKey: memKey as NSString, cost: cost(of: decoded))
            if let animData {
                animatedMemory.setObject(animData as NSData, forKey: memKey as NSString, cost: animData.count)
            }
            return .loaded(decoded, localURL, animData)
        }
        return .failed(retryable: false)
    }
}

private struct MarkdownImageBlockView: View {
    let image: MarkdownDocument.EmbeddedImage
    let seq: Int
    let via: [String]
    let documentDirectory: URL
    let loader: ChatFileLoader?
    let surfaceBackground: Color
    let linkHandler: (URL) -> (() -> Void)?
    let onSystemPreview: ((URL) -> Void)?
    let onImagePreview: ((_ image: MarkdownDocument.EmbeddedImage, _ bitmap: PlatformImage, _ fileURL: URL?) -> Void)?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.interfaceScale) private var interfaceScale

    private enum LoadPhase {
        case loading
        case loaded(PlatformImage, URL?, Data?)
        case failed(retryable: Bool)
    }

    @State private var phase: LoadPhase
    @State private var reloadNonce = 0

    init(
        image: MarkdownDocument.EmbeddedImage,
        seq: Int,
        via: [String],
        documentDirectory: URL,
        loader: ChatFileLoader?,
        surfaceBackground: Color,
        linkHandler: @escaping (URL) -> (() -> Void)?,
        onSystemPreview: ((URL) -> Void)?,
        onImagePreview: ((_ image: MarkdownDocument.EmbeddedImage, _ bitmap: PlatformImage, _ fileURL: URL?) -> Void)? = nil
    ) {
        self.image = image
        self.seq = seq
        self.via = via
        self.documentDirectory = documentDirectory
        self.loader = loader
        self.surfaceBackground = surfaceBackground
        self.linkHandler = linkHandler
        self.onSystemPreview = onSystemPreview
        self.onImagePreview = onImagePreview

        let memKey = MarkdownImageCache.cacheKey(hostID: loader?.hostID, seq: seq, via: via, ref: image.ref)
        if let hit = MarkdownImageCache.memory.object(forKey: memKey as NSString) {
            let cachedURL = loader?.cachedEmbeddedFile(seq: seq, via: via, ref: image.ref)?.localURL
                ?? MarkdownImageCache.cachedLocalPreviewURL(for: image.ref, relativeTo: documentDirectory)
            let cachedAnim = MarkdownImageCache.animatedMemory.object(forKey: memKey as NSString) as Data?
            _phase = State(initialValue: .loaded(hit, cachedURL, cachedAnim))
        } else {
            _phase = State(initialValue: .loading)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
            switch phase {
            case .loading:
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .fill(surfaceBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 160 * interfaceScale)
                    .overlay {
                        ProgressView()
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .accessibilityLabel(Text("chat.image.loading"))

            case .loaded(let bitmap, let previewURL, let animatedData):
                let naturalWidth = naturalPointWidth(for: bitmap)
                let naturalHeight = naturalPointHeight(for: bitmap, fittedWidth: naturalWidth)
                let rendered = Group {
                    if let animatedData {
                        AnimatedPlatformImageView(
                            animatedData: animatedData,
                            fallbackImage: bitmap,
                            maxPixelSize: 1024
                        )
                        .aspectRatio(
                            max(bitmap.size.width, 1) / max(bitmap.size.height, 1),
                            contentMode: .fit
                        )
                        .frame(maxWidth: naturalWidth, maxHeight: min(naturalHeight, 440 * interfaceScale), alignment: .leading)
                    } else {
                        Image(platformImage: bitmap)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: naturalWidth, maxHeight: 440 * interfaceScale, alignment: .leading)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                if let linkURL = image.linkURL, let action = linkHandler(linkURL) {
                    Button(action: action) {
                        rendered
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(Text(verbatim: image.displayName))
                    .accessibilityAddTraits(.isImage)
                } else if let onImagePreview {
                    Button {
                        onImagePreview(image, bitmap, previewURL)
                    } label: {
                        rendered
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(Text(verbatim: image.displayName))
                    .accessibilityHint(Text("chat.image.open_hint"))
                    .accessibilityAddTraits(.isImage)
                } else if let previewURL, let onSystemPreview {
                    Button {
                        onSystemPreview(previewURL)
                    } label: {
                        rendered
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(Text(verbatim: image.displayName))
                    .accessibilityHint(Text("chat.image.open_hint"))
                    .accessibilityAddTraits(.isImage)
                } else {
                    rendered
                        .accessibilityLabel(Text(verbatim: image.displayName))
                        .accessibilityAddTraits(.isImage)
                }

                if !image.alt.isEmpty {
                    Text(verbatim: image.alt)
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

            case .failed(let retryable):
                HStack(spacing: Space.sm * interfaceScale) {
                    Image(systemName: "photo")
                        .interfaceFont(.footnote)
                        .foregroundStyle(.secondary)
                    Text("chat.image.unavailable \(image.displayName)")
                        .interfaceFont(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if retryable {
                        Button("action.retry") {
                            phase = .loading
                            reloadNonce &+= 1
                        }
                        .interfaceFont(.footnote.weight(.medium))
                        .foregroundStyle(Palette.accent)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    surfaceBackground,
                    in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(image.ref)|\(reloadNonce)") {
            await loadImage()
        }
    }

    private func naturalPointWidth(for bitmap: PlatformImage) -> CGFloat {
        let pixelWidth: CGFloat
        if let cg = bitmap.corralCGImage {
            pixelWidth = CGFloat(cg.width)
        } else {
            pixelWidth = bitmap.size.width * max(displayScale, 1)
        }
        let divisor = min(max(displayScale, 1), 2)
        return max(32, (pixelWidth / divisor).rounded())
    }

    private func naturalPointHeight(for bitmap: PlatformImage, fittedWidth: CGFloat) -> CGFloat {
        let w = max(bitmap.size.width, 1)
        let h = max(bitmap.size.height, 1)
        return max(32, (fittedWidth * (h / w)).rounded())
    }

    private func loadImage() async {
        switch await MarkdownImageCache.resolveEmbeddedImage(
            ref: image.ref,
            seq: seq,
            via: via,
            documentDirectory: documentDirectory,
            loader: loader
        ) {
        case .loaded(let bitmap, let url, let anim):
            phase = .loaded(bitmap, url, anim)
        case .failed(let retryable):
            phase = .failed(retryable: retryable)
        case .cancelled:
            return
        }
    }
}

// MARK: - Source View

private struct MarkdownSourceScrollView<Header: View>: View {
    let source: String
    let targetLine: Int?
    @ViewBuilder let header: () -> Header
    let truncatedNotice: String?
    let canvasBackground: Color

    private var lines: [String] {
        source.components(separatedBy: .newlines)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    header()
                        .padding(.horizontal, Space.base)

                    if let truncatedNotice {
                        HStack(spacing: Space.xs) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(Palette.accent)
                            Text(verbatim: truncatedNotice)
                                .interfaceFont(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, Space.base)
                        .padding(.bottom, Space.sm)
                    }

                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        let lineNumber = index + 1
                        let isHighlighted = targetLine == lineNumber
                        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                            Text(verbatim: "\(lineNumber)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(isHighlighted ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.tertiary))
                                .monospacedDigit()
                                .frame(minWidth: 34, alignment: .trailing)
                            Text(verbatim: line.isEmpty ? " " : line)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, Space.sm)
                        .padding(.vertical, 2)
                        .background(isHighlighted ? Palette.accent.opacity(0.14) : Color.clear)
                        .id(lineNumber)
                    }
                }
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xl)
            }
            .background(canvasBackground)
            .onAppear {
                if let targetLine, targetLine > 0, targetLine <= lines.count {
                    DispatchQueue.main.async {
                        proxy.scrollTo(targetLine, anchor: .center)
                    }
                }
            }
        }
    }
}
