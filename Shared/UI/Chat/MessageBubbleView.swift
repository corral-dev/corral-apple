import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Overlong-bubble policy: cap at 50% of screen height and scroll inner text
/// instead of occupying the whole timeline. Never wrap the bubble in a
/// GeometryReader — that expands short user bubbles to fill the row.
enum MessageBubbleLayout {
    static let maxHeightFraction: CGFloat = 0.5
    /// Shared with the visible bubble so the height cap includes both insets.
    static let bubbleVerticalPadding: CGFloat = Space.md * 2
    static let minTextHeight: CGFloat = 44

    static func screenHeight() -> CGFloat {
        #if os(macOS)
        // The Mac caps against the key window's content height (the window is the "screen").
        if let height = NSApp.keyWindow?.contentLayoutRect.height, height > 1 { return height }
        return NSScreen.main?.visibleFrame.height ?? 800
        #else
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let height = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.bounds.height,
           height > 1 {
            return height
        }
        // The app's window, never the physical screen: a folding iPhone or a
        // resized window is smaller than its display.
        if let height = scenes.first?.coordinateSpace.bounds.height, height > 1 {
            return height
        }
        return 800
        #endif
    }

    static func maxTextHeight(screenHeight: CGFloat = screenHeight()) -> CGFloat {
        max(screenHeight * maxHeightFraction - bubbleVerticalPadding, minTextHeight)
    }

    /// Default overlong-bubble cap: live half-screen on iOS, uncapped on Mac.
    /// ChatView passes a per-evaluation value so rotation re-evaluates capped
    /// rows; direct constructions (tests, previews) use this live default.
    static var defaultBubbleCap: CGFloat? {
        #if os(macOS)
        // Desktop-first (owner requirement 2026-10-04): messages show at full
        // height and the conversation scrolls, as in the TUI preview.
        return nil
        #else
        return maxTextHeight()
        #endif
    }
}

#if DEBUG
/// Warm-switch diagnostics: do Equatable rows actually skip body evaluation
/// when their inputs are unchanged? Reset per inspected switch.
enum SwitchBodyCounters {
    nonisolated(unsafe) static var bubbleBodies = 0
    nonisolated(unsafe) static var toolBodies = 0
    static func reset() {
        bubbleBodies = 0
        toolBodies = 0
    }
}
#endif

struct MessageBubbleView: View, Equatable {
    let message: RichMessage
    var runtimeID: String? = nil
    var onRetry: (() -> Void)? = nil
    /// Opens the full-screen reader for overflowing assistant messages on iOS.
    var onExpand: (() -> Void)? = nil
    /// Explicit style inputs instead of environment: row equality must cover
    /// every dynamic input, or a pruned row would keep stale zoom/theme text.
    /// Callers pass the live values; previews/tests use the same defaults the
    /// environment would provide.
    var interfaceScale: CGFloat = 1
    var sessionTextScale: CGFloat = SessionTextSize.default.scale
    var colorScheme: ColorScheme = .light
    /// Height cap for overlong bubbles (live screen on iOS, nil on the Mac).
    /// Explicit so rotation re-evaluates capped rows; defaults to the live cap.
    var bubbleTextCap: CGFloat? = MessageBubbleLayout.defaultBubbleCap
    /// Identity of the retained text network backing this row (Mac only, nil
    /// elsewhere). A replaced network must re-resolve even when the messages
    /// are identical.
    var selectionDocumentID: ObjectIdentifier? = nil
    var mediaRevision: Int = 0
    @Environment(\.chatImageLoader) private var imageLoader
    @Environment(\.chatFileLoader) private var fileLoader
    #if os(macOS)
    @Environment(\.macConversationHoverState) private var macHoverState
    #endif

    /// `onRetry` is excluded: its behavior is fully determined by `message`.
    static func == (lhs: MessageBubbleView, rhs: MessageBubbleView) -> Bool {
        lhs.message == rhs.message
            && lhs.runtimeID == rhs.runtimeID
            && lhs.interfaceScale == rhs.interfaceScale
            && lhs.sessionTextScale == rhs.sessionTextScale
            && lhs.colorScheme == rhs.colorScheme
            && lhs.bubbleTextCap == rhs.bubbleTextCap
            && lhs.selectionDocumentID == rhs.selectionDocumentID
            && lhs.mediaRevision == rhs.mediaRevision
    }

    /// Capped text still has hidden lines above/below its fades.
    @State private var hasMoreAbove = false
    @State private var hasMoreBelow = false
    #if os(iOS)
    @State private var isTextOverflowing = false
    #endif
    #if os(macOS)
    @State private var hovering = false
    @State private var copied = false
    #endif

    private var isUser: Bool { message.role.lowercased() == "user" }
    private var isFailedUser: Bool {
        isUser && (message.delivery == .failed || message.delivery == .needsReview)
    }
    private var userForeground: Color {
        Palette.userBubbleForeground
    }

    var body: some View {
        #if DEBUG
        let _ = SwitchBodyCounters.bubbleBodies &+= 1
        #endif
        VStack(alignment: .trailing, spacing: Space.xs * interfaceScale) {
            HStack(alignment: .bottom, spacing: Space.sm * interfaceScale) {
                if isUser {
                    Spacer(minLength: userLeadingMinimum * interfaceScale)
                    #if os(macOS)
                    copySlot(usesOverlayPill: false)
                    #endif
                }
                messageBubble
                    #if os(macOS)
                    .overlay(alignment: .bottomTrailing) {
                        if !isUser {
                            copySlot(usesOverlayPill: true)
                                .interfacePadding(.trailing, 2)
                                .interfacePadding(.bottom, 2)
                        }
                    }
                    #endif
            }
            #if os(macOS)
            .onHover { isHovering in
                guard macHoverState == nil else { return }
                hovering = isHovering
            }
            #endif
            if isFailedUser {
                deliveryFeedback
            }
        }
    }

    private var failureReason: String {
        let detail = message.failureDetail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !detail.isEmpty { return detail }
        return String(localized: String.LocalizationValue(
            message.delivery == .needsReview ? "chat.delivery.unknown" : "chat.delivery.no_reason"
        ))
    }

    /// One compact block under the bubble (owner correction 2026-10-11): it hugs the
    /// bubble's trailing edge, but its lines read left to right like a paragraph.
    /// Status and Retry share the first line; the cause hangs under the status.
    /// The block is capped to a readable measure so a short bubble does not
    /// leave a full-column cause paragraph beside it.
    private static let feedbackMaxWidth: CGFloat = 360

    private var deliveryFeedback: some View {
        let unconfirmed = message.delivery == .needsReview
        return HStack(alignment: .firstTextBaseline, spacing: Space.xs * interfaceScale) {
            Image(systemName: unconfirmed ? "questionmark.circle" : "exclamationmark.circle")
                .foregroundStyle(unconfirmed ? Palette.inkSecondary : Palette.danger)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xs / 2 * interfaceScale) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm * interfaceScale) {
                    Text(unconfirmed ? "chat.delivery.unconfirmed" : "chat.delivery.failed")
                        .foregroundStyle(unconfirmed ? Palette.inkPrimary : Palette.danger)
                    if let onRetry {
                        Button(action: onRetry) {
                            Text(unconfirmed ? "chat.delivery.retry_check" : "chat.delivery.retry")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.accent)
                        .modifier(CompactHitTarget())
                    }
                }
                .interfaceFont(.footnote.weight(.semibold))
                Text(verbatim: failureReason)
                    .interfaceFont(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
            }
        }
        .interfaceFont(.footnote)
        .interfaceFrame(maxWidth: Self.feedbackMaxWidth * interfaceScale, alignment: .trailing)
        .interfaceFrame(maxWidth: .infinity, alignment: .trailing)
        .interfacePadding(.leading, Space.xxl)
    }

    /// The bubble's readable body (`RichMessage.chatBodyText`: a user turn's
    /// host-pasted attachment paths are the images, not prose).
    private var displayText: String? { message.chatBodyText }

    private var fileLinkHandler: ((URL) -> (() -> Void)?)? {
        guard message.seq > 0, let fileLoader else { return nil }
        let seq = message.seq
        return { url in
            guard let link = ChatFileLink.classify(url) else { return nil }
            return { fileLoader.open(seq: seq, link: link) }
        }
    }

    /// Bare path mentions keep the tile row; explicit Markdown images are inline
    /// attachments at their own position in the text.
    private var mentionImages: [ChatImageReference] {
        guard message.seq > 0, let text = message.text else { return [] }
        return ChatImageReferenceCache.references(in: text).filter { $0.kind == .mention }
    }

    private var pastedHostFilePaths: [String] {
        guard message.role.lowercased() == "user" else { return [] }
        return HostPasteAttachment.filePaths(in: message.text)
    }

    @ViewBuilder
    private var messageBubble: some View {
        let body = displayText ?? ""
        let mentions = mentionImages
        let hostFiles = pastedHostFilePaths
        let showsFiles = !message.localFiles.isEmpty || !hostFiles.isEmpty
        if !body.isEmpty || !mentions.isEmpty || message.hasLocalImages || showsFiles {
            VStack(alignment: isUser ? .trailing : .leading, spacing: Space.sm * interfaceScale) {
                if !body.isEmpty {
                    SelectableAttributedText(
                        attributed: message.isStreaming
                            ? ChatMarkdown.attributed(body, cache: false, streaming: true)
                            : (message.seq > 0
                                ? (imageLoader?.rendered(text: body, dark: colorScheme == .dark, seq: message.seq) ?? ChatMarkdown.attributed(body))
                                : ChatMarkdown.attributed(body)),
                        foreground: isUser ? userForeground : Palette.inkPrimary,
                        // Match links and selection handles to the bubble's contrast pair.
                        tint: isUser ? userForeground : Palette.accent,
                        fontStyle: .bubbleBody,
                        maxHeight: bubbleTextCap,
                        autoFollowBottom: message.isStreaming,
                        onMoreAboveChange: { hasMoreAbove = $0 },
                        onMoreBelowChange: { hasMoreBelow = $0 },
                        onOverflowChange: { overflowing in
                            #if os(iOS)
                            isTextOverflowing = overflowing
                            #else
                            _ = overflowing
                            #endif
                        },
                        sourceMarkdown: body,
                        linkHandler: fileLinkHandler,
                        isUserBubble: isUser,
                        hugWidth: isUser
                    )
                    .frame(
                        maxWidth: isUser ? nil : .infinity,
                        alignment: isUser ? .trailing : .leading
                    )
                    .environment(\.sessionTextScale, sessionTextScale)
                    #if os(macOS)
                    .environment(\.macMessageSelectionID, message.seq)
                    #endif
                    .overlay(alignment: .top) {
                        if hasMoreAbove { scrollTopFadeHint }
                    }
                    .overlay(alignment: .bottom) {
                        if hasMoreBelow { scrollMoreHint }
                    }
                }
                if message.hasLocalImages && mentions.isEmpty {
                    // The host has not confirmed this send yet (or omitted attachment
                    // paths on confirmation): show the staged payloads so the bubble
                    // keeps what was sent without duplicating host-loaded images.
                    LocalEchoImagesView(payloads: message.localImageData, isUser: isUser)
                }
                if showsFiles {
                    MessageFileAttachmentsView(
                        seq: message.seq,
                        localFiles: message.localFiles,
                        hostFilePaths: hostFiles,
                        isUser: isUser,
                        userForeground: userForeground
                    )
                }
                if !mentions.isEmpty {
                    MessageImagesView(
                        seq: message.seq, references: mentions, isUser: isUser,
                        userForeground: userForeground
                    )
                }
            }
            .interfacePadding(.horizontal, hasBubble ? Space.base : 0)
            .interfacePadding(.vertical, hasBubble ? MessageBubbleLayout.bubbleVerticalPadding / 2 : Space.xs)
            // 助手铺满内容区；页边距由对话列表的 Space.base 承担，不要再卡死宽度。
            .frame(
                maxWidth: isUser ? nil : .infinity,
                alignment: isUser ? .trailing : .leading
            )
            .background(hasBubble ? bubbleFill : Color.clear, in: bubbleShape)
            .overlay {
                if isUser {
                    bubbleShape.strokeBorder(userBubbleBorder, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            #if os(iOS)
            .overlay(alignment: .topTrailing) {
                if !isUser, isTextOverflowing, let onExpand {
                    expandFullScreenButton(action: onExpand)
                }
            }
            .onChange(of: displayText) { _, newValue in
                if newValue == nil || newValue?.isEmpty == true {
                    isTextOverflowing = false
                }
            }
            #endif
            .task(id: "\(message.isStreaming ? "stream" : "official")|\(imageLoader.map(ObjectIdentifier.init).map(String.init(describing:)) ?? "")|\(imageLoader?.isAvailable == true)|\(imageLoader?.clientGeneration ?? 0)|\(colorScheme)|\(message.isStreaming ? "" : body)") {
                guard !message.isStreaming else { return }
                await imageLoader?.diagrams.prepare(text: body, dark: colorScheme == .dark)
                if message.seq > 0, let text = message.text {
                    await imageLoader?.prepareImages(in: text, seq: message.seq)
                }
            }
        }
    }

    /// Leading room a user bubble keeps free. On the Mac the copy slot sits in
    /// that room, so the bubble's widest size is unchanged.
    private var userLeadingMinimum: CGFloat {
        #if os(macOS)
        max(0, Space.xxl - TouchTarget.iconVisual - Space.sm)
        #else
        Space.xxl
        #endif
    }

    #if os(macOS)
    /// Hover copy (owner request 2026-11-08; assistant full-width refinement 2026-12-12):
    /// copies the message's original Markdown. User bubbles keep their open-left
    /// borderless slot; fallback SwiftUI assistant rows span the full reading column
    /// and overlay a subtle circular pill at the bottom-right corner on hover.
    @ViewBuilder
    private func copySlot(usesOverlayPill: Bool) -> some View {
        if let source = displayText, !source.allSatisfy(\.isWhitespace) {
            Button {
                PlatformPasteboard.copy(source)
                copied = true
                AccessibilityNotification.Announcement(String(localized: "chat.copied")).post()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .interfaceFont(.system(size: 11, weight: .semibold))
                    .interfaceFrame(width: TouchTarget.iconVisual, height: TouchTarget.iconVisual)
                    .background {
                        if usesOverlayPill {
                            Circle()
                                .fill(Color(nsColor: Self.overlayPillFill))
                                .overlay(Circle().strokeBorder(Color(nsColor: Self.overlayPillBorder), lineWidth: 0.5))
                        }
                    }
                    .contentShape(usesOverlayPill ? AnyShape(Circle()) : AnyShape(Rectangle()))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.secondary)
            .allowsWindowActivationEvents()
            .help(Text(copied ? "chat.copied" : "chat.copy_markdown"))
            .accessibilityLabel(Text("chat.copy_markdown"))
            .opacity(copyVisible ? 1 : 0)
            .allowsHitTesting(copyVisible)
            .accessibilityHidden(!copyVisible)
            .animation(copyVisible ? MacMotion.state : nil, value: copyVisible)
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }

    private var effectiveHovering: Bool {
        if let macHoverState {
            return macHoverState.hoveredFallbackSeq == message.seq
        }
        return hovering
    }

    private var copyVisible: Bool {
        effectiveHovering || copied || MessageCopyInspection.alwaysVisible
    }

    private static let overlayPillFill = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.165, green: 0.180, blue: 0.212, alpha: 0.94)
            : NSColor(srgbRed: 0.953, green: 0.965, blue: 0.961, alpha: 0.94)
    }

    private static let overlayPillBorder = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.882, green: 0.894, blue: 0.918, alpha: 0.16)
            : NSColor(srgbRed: 0.086, green: 0.125, blue: 0.110, alpha: 0.12)
    }
    #endif

    /// Smooth top fade scrim replacing offscreen `CALayer.mask` on capped bubbles.
    private var scrollTopFadeHint: some View {
        let baseFill = hasBubble ? bubbleFill : Palette.pageCanvas
        return LinearGradient(
            stops: [
                .init(color: baseFill.opacity(0.98), location: 0.0),
                .init(color: baseFill.opacity(0.70), location: 0.45),
                .init(color: baseFill.opacity(0), location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(maxWidth: .infinity)
        .frame(height: 28 * interfaceScale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Smooth bottom fade scrim + chevron indicating more text scrolls inside this bubble.
    /// Never intercepts inner scrolling or text selection; the scrim prevents the arrow
    /// from colliding with the last visible line of text.
    private var scrollMoreHint: some View {
        let baseFill = hasBubble ? bubbleFill : Palette.pageCanvas
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .interfaceFont(.caption.weight(.bold))
                .foregroundStyle(isUser ? userForeground.opacity(0.85) : Palette.inkSecondary)
                .padding(.bottom, 1 * interfaceScale)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 36 * interfaceScale)
        .background {
            LinearGradient(
                stops: [
                    .init(color: baseFill.opacity(0), location: 0.0),
                    .init(color: baseFill.opacity(0.78), location: 0.55),
                    .init(color: baseFill.opacity(0.98), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    #if os(iOS)
    private func expandFullScreenButton(action: @escaping () -> Void) -> some View {
        let visualSize = 28 * interfaceScale
        let hitSize = 40 * interfaceScale
        let surfaceFill = Palette.pageCanvas.opacity(colorScheme == .dark ? 0.88 : 0.92)
        let borderColor = Palette.inkPrimary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        return Button {
            HapticFeedback.shared.emit(.selection)
            action()
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .interfaceFont(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
                .frame(width: visualSize, height: visualSize)
                .background(surfaceFill, in: Circle())
                .overlay(Circle().strokeBorder(borderColor, lineWidth: 0.5))
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06), radius: 3, y: 1)
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .padding(.top, 2 * interfaceScale)
        .padding(.trailing, 2 * interfaceScale)
        .accessibilityLabel(Text("chat.message.expand_fullscreen"))
        .accessibilityHint(Text("chat.message.expand_fullscreen_hint"))
        .accessibilityIdentifier("chat.message.expand_button.\(message.seq)")
    }
    #endif

    /// User messages always sit in a bubble; assistant text is bubble-free on the Mac.
    private var hasBubble: Bool { isUser || ChatLayout.assistantUsesBubble }

    private var bubbleFill: Color {
        if isUser {
            Palette.userBubble
        } else {
            Palette.assistantBubble
        }
    }

    private var userBubbleBorder: Color {
        if colorScheme == .dark {
            Color(red: 0.863, green: 0.941, blue: 0.910, opacity: 0.11)
        } else {
            Color(red: 0.082, green: 0.137, blue: 0.118, opacity: 0.07)
        }
    }

    /// A tail belongs to a bubble that hugs its text. The assistant surface spans the
    /// whole column, so it keeps even corners and only the user bubble points home.
    private var bubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: Radius.bubble * interfaceScale,
            bottomLeadingRadius: Radius.bubble * interfaceScale,
            bottomTrailingRadius: (isUser ? Radius.bubbleTail : Radius.bubble) * interfaceScale,
            topTrailingRadius: Radius.bubble * interfaceScale,
            style: .continuous
        )
    }
}

/// A 44-point hit area around a text-sized control without adding layout height,
/// so the cause stays directly below the status line.
private struct CompactHitTarget: ViewModifier {
    func body(content: Content) -> some View {
        let slop = Space.md
        content
            .interfacePadding(slop)
            .contentShape(Rectangle())
            .interfacePadding(-slop)
    }
}

#if os(macOS)
/// Debug-only `-CorralInspectMessageCopy`: show every hover copy slot so a
/// window capture can inspect it without driving the pointer.
enum MessageCopyInspection {
    static let alwaysVisible: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-CorralInspectMessageCopy")
        #else
        false
        #endif
    }()
}
#endif
