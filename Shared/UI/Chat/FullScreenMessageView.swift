#if os(iOS)
import SwiftUI

/// Native full-screen reader for long assistant messages that overflow the
/// 50%-screen chat bubble cap on iOS/iPadOS.
struct FullScreenMessageView: View {
    let message: RichMessage
    var runtimeID: String? = nil
    var onDismiss: () -> Void
    var onOpenFileLink: ((Int, ChatFileLink) -> Void)? = nil
    var onOpenDiagramInspection: ((ChatDiagramInspection) -> Void)? = nil

    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.sessionTextScale) private var sessionTextScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chatImageLoader) private var imageLoader
    @Environment(\.chatFileLoader) private var fileLoader

    @State private var copied = false

    private var displayText: String? { message.chatBodyText }

    private var navigationTitle: String {
        let name = Palette.runtimeDisplayName(runtimeID)
        if !name.isEmpty { return name }
        return String(localized: "chat.message.full_screen_title")
    }

    private var readerBackground: Color {
        colorScheme == .dark ? Palette.pageCanvas : Palette.elevatedCanvas
    }

    private var fileLinkHandler: ((URL) -> (() -> Void)?)? {
        guard message.seq > 0, fileLoader != nil || onOpenFileLink != nil else { return nil }
        let seq = message.seq
        return { url in
            guard let link = ChatFileLink.classify(url) else { return nil }
            return {
                if let onOpenFileLink {
                    onOpenFileLink(seq, link)
                } else {
                    fileLoader?.open(seq: seq, link: link)
                }
            }
        }
    }

    private var mentionImages: [ChatImageReference] {
        guard message.seq > 0, let text = message.text else { return [] }
        return ChatImageReferenceCache.references(in: text).filter { $0.kind == .mention }
    }

    private var pastedHostFilePaths: [String] {
        guard message.role.lowercased() == "user" else { return [] }
        return HostPasteAttachment.filePaths(in: message.text)
    }

    var body: some View {
        let body = displayText ?? ""
        let mentions = mentionImages
        let hostFiles = pastedHostFilePaths
        let showsFiles = !message.localFiles.isEmpty || !hostFiles.isEmpty

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md * interfaceScale) {
                    if !body.isEmpty {
                        SelectableAttributedText(
                            attributed: message.isStreaming
                                ? ChatMarkdown.attributed(body, cache: false, streaming: true)
                                : (message.seq > 0
                                    ? (imageLoader?.rendered(text: body, dark: colorScheme == .dark, seq: message.seq) ?? ChatMarkdown.attributed(body))
                                    : ChatMarkdown.attributed(body)),
                            foreground: Palette.inkPrimary,
                            tint: Palette.accent,
                            fontStyle: .bubbleBody,
                            maxHeight: nil,
                            autoFollowBottom: false,
                            sourceMarkdown: body,
                            linkHandler: fileLinkHandler,
                            isUserBubble: false,
                            hugWidth: false
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .environment(\.sessionTextScale, sessionTextScale)
                    }
                    if message.hasLocalImages && mentions.isEmpty {
                        LocalEchoImagesView(payloads: message.localImageData, isUser: false)
                    }
                    if showsFiles {
                        MessageFileAttachmentsView(
                            seq: message.seq,
                            localFiles: message.localFiles,
                            hostFilePaths: hostFiles,
                            isUser: false,
                            userForeground: Palette.userBubbleForeground
                        )
                    }
                    if !mentions.isEmpty {
                        MessageImagesView(
                            seq: message.seq,
                            references: mentions,
                            isUser: false,
                            userForeground: Palette.userBubbleForeground
                        )
                    }
                }
                .interfacePadding(.horizontal, Space.base)
                .interfacePadding(.vertical, Space.base)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(readerBackground)
            .accessibilityIdentifier("chat.message.fullscreen_reader")
            .navigationTitle(navigationTitle)
            .inlineNavigationTitle()
            .toolbar { toolbarContent }
        }
        .onChange(of: imageLoader?.diagrams.inspection?.id) { _, newID in
            guard newID != nil, let inspection = imageLoader?.diagrams.inspection else { return }
            imageLoader?.diagrams.inspection = nil
            onOpenDiagramInspection?(inspection)
        }
        .task(id: "\(message.isStreaming ? "stream" : "official")|\(imageLoader.map(ObjectIdentifier.init).map(String.init(describing:)) ?? "")|\(imageLoader?.isAvailable == true)|\(imageLoader?.clientGeneration ?? 0)|\(colorScheme)|\(message.isStreaming ? "" : body)") {
            guard !message.isStreaming else { return }
            await imageLoader?.diagrams.prepare(text: body, dark: colorScheme == .dark)
            if message.seq > 0, let text = message.text {
                await imageLoader?.prepareImages(in: text, seq: message.seq)
            }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let source = displayText, !source.allSatisfy(\.isWhitespace) {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    PlatformPasteboard.copy(source)
                    HapticFeedback.shared.emit(.selection)
                    copied = true
                    AccessibilityNotification.Announcement(String(localized: "chat.copied")).post()
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .tint(.primary)
                .accessibilityLabel(Text("chat.copy_markdown"))
                .accessibilityIdentifier("chat.message.fullscreen_copy")
            }

            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            if #available(iOS 26.0, *) {
                Button(role: .close) {
                    onDismiss()
                }
                .tint(.primary)
                .accessibilityIdentifier("chat.message.fullscreen_close")
            } else {
                Button("action.dismiss", systemImage: "xmark") {
                    onDismiss()
                }
                .labelStyle(.iconOnly)
                .tint(.primary)
                .accessibilityIdentifier("chat.message.fullscreen_close")
            }
        }
    }
}
#endif
