#if os(iOS)
import SwiftUI
import UIKit
import QuartzCore

/// 超长气泡内滚时的上下边缘淡出：提示“里面还能滑”。只有被 50% 屏高封顶、
/// 真正进入内滚的气泡才启用；当外层已提供实色渐变遮罩（`usesExternalEdgeFade`）时
/// 不挂 `layer.mask`，避免 Core Animation 离屏渲染导致 120Hz 滚动掉帧。
private final class EdgeFadeTextView: UITextView {
    private static let fadeLength: CGFloat = 28
    private var fadeMask: CAGradientLayer?
    private var animatedAttachmentOverlays: [String: AnimatedGIFUIImageView] = [:]
    private var hasAnimatedAttachments = false
    /// Original markdown source for Copy. When set, Copy puts this instead of
    /// the rendered plain text so a selection pastes as markdown.
    var sourceMarkdown: String?
    /// Tells SwiftUI whether hidden text remains above/below, for edge fades & chevron.
    var onMoreAboveChange: ((Bool) -> Void)?
    var onMoreBelowChange: ((Bool) -> Void)?
    var usesExternalEdgeFade = false {
        didSet {
            if usesExternalEdgeFade, layer.mask != nil {
                layer.mask = nil
            }
        }
    }
    private var reportedMoreAbove: Bool?
    private var reportedMoreBelow: Bool?

    override var attributedText: NSAttributedString! {
        didSet {
            hasAnimatedAttachments = Self.containsAnimatedAttachment(in: attributedText)
        }
    }

    private static func containsAnimatedAttachment(in text: NSAttributedString?) -> Bool {
        guard let text, text.length > 0 else { return false }
        var found = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if let attachment = value as? ChatImageAttachment, attachment.animatedData != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    override func copy(_ sender: Any?) {
        if let source = sourceMarkdown, !source.isEmpty {
            // Full-message Copy pastes the original markdown. A partial
            // selection keeps the selected fragment so Copy never pastes
            // more than the user highlighted.
            let selected = selectedRange
            let fullLength = (attributedText?.length ?? 0)
            let coversAll = selected.length > 0
                && selected.location == 0
                && selected.length >= fullLength
            if coversAll {
                super.copy(sender)
                var items = UIPasteboard.general.items
                if items.isEmpty { items = [[:]] }
                items[0]["public.utf8-plain-text"] = source
                UIPasteboard.general.items = items
                return
            }
        }
        if let plain = ChatDiagramAttachment.plainText(attributedText, range: selectedRange) {
            // Keep the native rich/image representations alongside source text.
            super.copy(sender)
            var items = UIPasteboard.general.items
            if items.isEmpty { items = [[:]] }
            items[0]["public.utf8-plain-text"] = plain
            UIPasteboard.general.items = items
        } else { super.copy(sender) }
    }

    /// Media may change height without changing the message characters. Keep
    /// the first visible native glyph at the same viewport offset, not an old
    /// absolute y that points at different text after the attachment reflows.
    func replaceContent(_ text: NSAttributedString) {
        var anchor: (index: Int, offset: CGFloat)?
        if attributedText?.string == text.string, !text.string.isEmpty {
            let layout = layoutManager
            let container = textContainer
            let point = CGPoint(x: 0, y: contentOffset.y + textContainerInset.top)
            let glyph = layout.glyphIndex(for: point, in: container)
            if glyph < layout.numberOfGlyphs {
                let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                anchor = (layout.characterIndexForGlyph(at: glyph), rect.minY - contentOffset.y)
            }
        }
        let previous = selectedRange
        attributedText = text
        if previous.length > 0, NSMaxRange(previous) <= text.length { selectedRange = previous }
        if let anchor, anchor.index < text.length {
            layoutManager.ensureLayout(for: textContainer)
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: anchor.index, length: 1), actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            let maximum = max(0, contentSize.height - bounds.height)
            setContentOffset(CGPoint(x: contentOffset.x, y: min(maximum, max(0, rect.minY - anchor.offset))), animated: false)
        }
        syncAnimatedAttachmentOverlays()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if hasAnimatedAttachments || !animatedAttachmentOverlays.isEmpty {
            syncAnimatedAttachmentOverlays()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshEdgeFade()
        if hasAnimatedAttachments || !animatedAttachmentOverlays.isEmpty {
            syncAnimatedAttachmentOverlays()
        }
    }

    private func syncAnimatedAttachmentOverlays() {
        guard hasAnimatedAttachments, let text = attributedText, text.length > 0 else {
            if !animatedAttachmentOverlays.isEmpty {
                for view in animatedAttachmentOverlays.values {
                    view.clearAnimatedData()
                    view.removeFromSuperview()
                }
                animatedAttachmentOverlays.removeAll()
            }
            return
        }
        var animatedRuns: [(key: String, range: NSRange, attachment: ChatImageAttachment, data: Data)] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let attachment = value as? ChatImageAttachment, let data = attachment.animatedData {
                animatedRuns.append(("\(range.location)|\(attachment.ref)", range, attachment, data))
            }
        }
        if animatedRuns.isEmpty {
            if !animatedAttachmentOverlays.isEmpty {
                for view in animatedAttachmentOverlays.values {
                    view.clearAnimatedData()
                    view.removeFromSuperview()
                }
                animatedAttachmentOverlays.removeAll()
            }
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        var activeKeys = Set<String>()
        for entry in animatedRuns {
            activeKeys.insert(entry.key)
            let glyphRange = layoutManager.glyphRange(forCharacterRange: entry.range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textContainerInset.left
            rect.origin.y += textContainerInset.top
            guard rect.width > 1, rect.height > 1 else { continue }
            let overlay: AnimatedGIFUIImageView
            if let existing = animatedAttachmentOverlays[entry.key] {
                overlay = existing
            } else {
                overlay = AnimatedGIFUIImageView(frame: rect)
                overlay.contentMode = .scaleAspectFit
                overlay.clipsToBounds = true
                overlay.isUserInteractionEnabled = false
                addSubview(overlay)
                animatedAttachmentOverlays[entry.key] = overlay
            }
            if overlay.frame != rect {
                overlay.frame = rect
            }
            overlay.setAnimatedData(entry.data, fallback: entry.attachment.image, maxPixelSize: 640)
        }
        for (key, view) in animatedAttachmentOverlays where !activeKeys.contains(key) {
            view.clearAnimatedData()
            view.removeFromSuperview()
            animatedAttachmentOverlays.removeValue(forKey: key)
        }
    }

    func refreshEdgeFade() {
        let visibleH = bounds.height
        let contentH = contentSize.height
        let canScroll = isScrollEnabled && visibleH > 1 && contentH > visibleH + 1
        let topActive = canScroll && contentOffset.y > 1
        let bottomActive = canScroll && contentOffset.y + visibleH < contentH - 1
        reportMoreAbove(topActive)
        reportMoreBelow(bottomActive)
        if usesExternalEdgeFade {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        guard topActive || bottomActive else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let topStop = topActive ? min(Self.fadeLength / visibleH, 0.4) : 0
        let bottomStop = bottomActive ? min(Self.fadeLength / visibleH, 0.4) : 0
        let mask: CAGradientLayer
        if let existing = fadeMask {
            mask = existing
        } else {
            mask = CAGradientLayer()
            mask.startPoint = CGPoint(x: 0.5, y: 0)
            mask.endPoint = CGPoint(x: 0.5, y: 1)
            fadeMask = mask
            layer.mask = mask
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        mask.colors = [
            UIColor.black.withAlphaComponent(topActive ? 0 : 1).cgColor,
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(bottomActive ? 0 : 1).cgColor,
        ]
        mask.locations = [0, topStop, 1 - bottomStop, 1] as [NSNumber]
        CATransaction.commit()
    }

    /// Runs inside layout/scroll callbacks; SwiftUI state changes hop to the next turn.
    private func reportMoreAbove(_ value: Bool) {
        guard let onMoreAboveChange, reportedMoreAbove != value else { return }
        reportedMoreAbove = value
        DispatchQueue.main.async { onMoreAboveChange(value) }
    }

    /// Runs inside layout/scroll callbacks; SwiftUI state changes hop to the next turn.
    private func reportMoreBelow(_ value: Bool) {
        guard let onMoreBelowChange, reportedMoreBelow != value else { return }
        reportedMoreBelow = value
        DispatchQueue.main.async { onMoreBelowChange(value) }
    }
}

/// Chat / tool body text that supports iOS range selection (loupe + drag handles).
///
/// SwiftUI `Text` + `.textSelection(.enabled)` is not enough: on iOS it often only
/// offers a whole-string menu, not sliding partial selection. A non-editable
/// `UITextView` is the system path Messages-style selection uses.
///
/// Height must come from `sizeThatFits` — an invisible `Text` + overlay collapses to
/// one line inside `ScrollView` / `LazyVStack` (UITextView intrinsic size ignores
/// the proposed width until SwiftUI asks explicitly).
///
/// Optional `maxHeight` caps overlong bubbles (50% screen) and enables inner
/// scrolling. Short text still hugs — never wrap this view in a GeometryReader
/// just to learn the parent size; that expands short user bubbles across the row.
struct SelectableAttributedText: View {
    let attributed: AttributedString
    var foreground: Color = Palette.inkPrimary
    var tint: Color = Palette.accent
    var fontStyle: SessionFontStyle = .bubbleBody
    var maxHeight: CGFloat? = nil
    /// Keeps a capped streaming bubble scrolled to its live bottom unless dragging.
    var autoFollowBottom: Bool = false
    /// Reports whether capped text still has hidden content above the visible part.
    var onMoreAboveChange: ((Bool) -> Void)? = nil
    /// Reports whether capped text still has hidden content below the visible part.
    var onMoreBelowChange: ((Bool) -> Void)? = nil
    /// Reports whether natural text height exceeds `maxHeight`.
    var onOverflowChange: ((Bool) -> Void)? = nil
    /// Original markdown source; iOS Copy puts this so selection pastes as markdown.
    var sourceMarkdown: String? = nil
    /// Optional handler for `.link` taps; returning a closure intercepts the link.
    var linkHandler: ((URL) -> (() -> Void)?)? = nil
    /// Keeps Markdown chrome (code cards/highlighting) legible inside user bubbles.
    var isUserBubble: Bool = false
    /// Shrink-wrap width to content (used for user bubbles and table cells);
    /// full-width assistant replies pass `false`.
    var hugWidth: Bool = true

    @Environment(\.sessionTextScale) private var sessionTextScale
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let _ = dynamicTypeSize
        SelectableTextView(
            attributed: attributed,
            font: Typography.sessionUIFont(fontStyle, scale: sessionTextScale * interfaceScale),
            foreground: UIColor(foreground),
            tint: UIColor(tint),
            maxHeight: maxHeight,
            autoFollowBottom: autoFollowBottom,
            onMoreAboveChange: onMoreAboveChange,
            onMoreBelowChange: onMoreBelowChange,
            onOverflowChange: onOverflowChange,
            sourceMarkdown: sourceMarkdown,
            linkHandler: linkHandler,
            isUserBubble: isUserBubble,
            hugWidth: hugWidth
        )
        .accessibilityLabel(Text(String(attributed.characters)))
    }
}

private struct SelectableTextView: UIViewRepresentable {
    let attributed: AttributedString
    let font: UIFont
    let foreground: UIColor
    let tint: UIColor
    let maxHeight: CGFloat?
    let autoFollowBottom: Bool
    let onMoreAboveChange: ((Bool) -> Void)?
    let onMoreBelowChange: ((Bool) -> Void)?
    let onOverflowChange: ((Bool) -> Void)?
    let sourceMarkdown: String?
    let linkHandler: ((URL) -> (() -> Void)?)?
    let isUserBubble: Bool
    let hugWidth: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        // Explicit TextKit 1 stack backed by `ChatMarkdownLayoutManager` so
        // iOS shares the same code cards, pills, quote bars and exact sizer
        // geometry as macOS without TextKit 2 estimated-height drift.
        let storage = NSTextStorage()
        let layout = ChatMarkdownLayoutManager()
        let container = NSTextContainer(size: .zero)
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let view = EdgeFadeTextView(frame: .zero, textContainer: container)
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.isUserInteractionEnabled = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.contentInsetAdjustmentBehavior = .never
        // Dynamic Type flows through SwiftUI's dynamicTypeSize -> sessionUIFont so
        // the live view never rescales fonts independently of the detached sizer.
        view.adjustsFontForContentSizeCategory = false
        // Let the parent width win so long lines wrap instead of stretching.
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        apply(to: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        apply(to: uiView, coordinator: context.coordinator)
    }

    /// Drive multi-line height from the proposed width (required inside ScrollView).
    /// Also hug short content so user bubbles stay Messages-tight; assistant bubbles
    /// still fill via `MessageBubbleView`'s `frame(maxWidth: .infinity)`.
    /// When natural height exceeds `maxHeight`, report the cap and scroll inside.
    ///
    /// Must stay side-effect free: SwiftUI calls this during the layout pass, and
    /// mutating the live UITextView here (attributedText, isScrollEnabled, hugging
    /// priorities, layer mask) re-enters layout and corrupts the AttributeGraph
    /// (2026-10-01真机 EXC_BAD_ACCESS in AG::data::zone::realloc_bytes during
    /// ScrollViewDisplayList commit). Measure with a detached sizer and defer the
    /// scroll-mode switch to the next runloop.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UITextView,
        context: Context
    ) -> CGSize? {
        if proposal.width == 0 {
            return CGSize(width: 1, height: ceil(font.lineHeight))
        }
        let maxWidth = proposal.width ?? (uiView.bounds.width > 1 ? uiView.bounds.width : nil)
        guard let maxWidth, maxWidth.isFinite, maxWidth > 0 else { return nil }

        let coordinator = context.coordinator
        let ns = converted(coordinator)
        let natural: CGSize
        if let cached = coordinator.sizes[maxWidth] {
            natural = cached
        } else {
            natural = Self.naturalSize(for: ns, font: font, proposalWidth: maxWidth, hugWidth: hugWidth)
            if coordinator.sizes.count >= 24 { coordinator.sizes.removeAll() }
            coordinator.sizes[maxWidth] = natural
        }
        let shouldScroll: Bool
        let result: CGSize
        if let maxHeight, natural.height > maxHeight + 0.5 {
            shouldScroll = true
            result = CGSize(width: natural.width, height: maxHeight)
        } else {
            shouldScroll = false
            result = natural
        }
        if coordinator.reportedOverflow != shouldScroll {
            coordinator.reportedOverflow = shouldScroll
            if let onOverflowChange {
                DispatchQueue.main.async { onOverflowChange(shouldScroll) }
            }
        }
        // SwiftUI measures each bubble several times per pass; only a changed mode
        // needs the deferred update.
        guard coordinator.scheduledScrollMode != shouldScroll else { return result }
        coordinator.scheduledScrollMode = shouldScroll
        let view = uiView
        DispatchQueue.main.async {
            Self.applyScrollMode(to: view, scrolling: shouldScroll)
        }
        return result
    }

    private func apply(to view: UITextView, coordinator: Coordinator) {
        coordinator.linkHandler = linkHandler
        let ns = converted(coordinator)
        if let stable = view as? EdgeFadeTextView { stable.sourceMarkdown = sourceMarkdown }
        let wasNearBottom = !view.isScrollEnabled
            || view.contentSize.height <= view.bounds.height + 24
            || (view.contentOffset.y + view.bounds.height >= view.contentSize.height - 32)
        let textChanged = coordinator.appliedText !== ns
        if textChanged {
            if let stable = view as? EdgeFadeTextView { stable.replaceContent(ns) }
            else { view.attributedText = ns }
            coordinator.appliedText = ns
        }
        view.linkTextAttributes = [
            .foregroundColor: tint,
            .underlineStyle: 0,
        ]
        view.tintColor = tint
        if let stable = view as? EdgeFadeTextView {
            stable.onMoreAboveChange = onMoreAboveChange
            stable.onMoreBelowChange = onMoreBelowChange
            stable.usesExternalEdgeFade = (onMoreAboveChange != nil && onMoreBelowChange != nil)
            stable.refreshEdgeFade()
        }
        if maxHeight == nil, coordinator.reportedOverflow != false {
            coordinator.reportedOverflow = false
            if let onOverflowChange {
                DispatchQueue.main.async { onOverflowChange(false) }
            }
        }
        if textChanged && autoFollowBottom && wasNearBottom && !view.isTracking && !view.isDragging && !view.isDecelerating {
            DispatchQueue.main.async {
                guard view.isScrollEnabled, !view.isTracking, !view.isDragging, !view.isDecelerating else { return }
                view.layoutManager.ensureLayout(for: view.textContainer)
                let maxY = max(0, view.contentSize.height - view.bounds.height)
                if maxY > view.contentOffset.y + 1 {
                    view.setContentOffset(CGPoint(x: view.contentOffset.x, y: maxY), animated: false)
                    (view as? EdgeFadeTextView)?.refreshEdgeFade()
                }
            }
        }
    }

    private static func applyScrollMode(to view: UITextView, scrolling: Bool) {
        if view.isScrollEnabled != scrolling {
            view.isScrollEnabled = scrolling
        }
        view.showsVerticalScrollIndicator = scrolling
        if scrolling {
            view.setContentHuggingPriority(.defaultLow, for: .vertical)
            view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        } else {
            view.setContentHuggingPriority(.required, for: .vertical)
            view.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        (view as? EdgeFadeTextView)?.refreshEdgeFade()
    }

    @MainActor
    private static let sizerTextView: UITextView = {
        let storage = NSTextStorage()
        let layout = ChatMarkdownLayoutManager()
        let container = NSTextContainer(size: .zero)
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let sizer = UITextView(frame: .zero, textContainer: container)
        sizer.backgroundColor = .clear
        sizer.isOpaque = false
        sizer.isEditable = false
        sizer.isSelectable = false
        sizer.isScrollEnabled = false
        sizer.textContainerInset = .zero
        sizer.textContainer.lineFragmentPadding = 0
        sizer.textContainer.widthTracksTextView = false
        return sizer
    }()

    /// Stateless measurement: a detached sizer mirrors makeUIView's text-container
    /// config but never joins the hierarchy, so the result can't depend on (or
    /// disturb) the live view's scroll state. Measuring the live view here used
    /// to toggle isScrollEnabled mid-layout and oscillate around the cap.
    private static func naturalSize(
        for ns: NSAttributedString,
        font: UIFont,
        proposalWidth: CGFloat,
        hugWidth: Bool
    ) -> CGSize {
        let sizer = Self.sizerTextView
        sizer.textContainer.size = CGSize(width: proposalWidth, height: .greatestFiniteMagnitude)
        sizer.attributedText = ns
        sizer.layoutManager.ensureLayout(for: sizer.textContainer)
        let used = sizer.layoutManager.usedRect(for: sizer.textContainer)
        if !hugWidth {
            let height = ceil(max(used.maxY, used.height, font.lineHeight))
            sizer.attributedText = nil
            return CGSize(width: proposalWidth, height: height)
        }
        let fittedWidth = min(ceil(max(used.maxX, 1)), proposalWidth)
        sizer.textContainer.size = CGSize(width: fittedWidth, height: .greatestFiniteMagnitude)
        sizer.layoutManager.ensureLayout(for: sizer.textContainer)
        let fitted = sizer.sizeThatFits(CGSize(width: fittedWidth, height: .greatestFiniteMagnitude))
        sizer.attributedText = nil
        return CGSize(width: fittedWidth, height: ceil(max(fitted.height, font.lineHeight)))
    }

    /// Conversion and measurement repeat for every layout pass and scroll-in of a
    /// bubble; cache both until the text or its styling changes (as on the Mac).
    private func converted(_ coordinator: Coordinator) -> NSAttributedString {
        let source = Source(attributed: attributed, fontSize: font.pointSize, foreground: foreground)
        if coordinator.source == source, let converted = coordinator.converted {
            return converted
        }
        let ns = nsAttributedString(coordinator)
        coordinator.source = source
        coordinator.converted = ns
        coordinator.sizes.removeAll()
        return ns
    }

    private func nsAttributedString(_ coordinator: Coordinator) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        let full = NSRange(location: 0, length: mutable.length)
        guard full.length > 0 else { return mutable }

        let reference = ChatMarkdown.referenceBodyPointSize
        var fontUpdates: [(NSRange, UIFont)] = []
        var foregroundRanges: [NSRange] = []
        mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            if let existing = attrs[.font] as? UIFont {
                // ChatMarkdown bakes fonts at a fixed reference size; rescale to the
                // session text size while keeping weight / monospaced / italic.
                let ratio = existing.pointSize / max(reference, 1)
                fontUpdates.append((range, Self.resized(existing, to: font.pointSize * ratio)))
            } else if let inline = attrs[.inlinePresentationIntent] as? InlinePresentationIntent {
                fontUpdates.append((range, Self.font(for: inline, base: font)))
            } else {
                fontUpdates.append((range, font))
            }
            if attrs[.foregroundColor] == nil {
                foregroundRanges.append(range)
            }
        }
        mutable.beginEditing()
        for (range, updatedFont) in fontUpdates {
            mutable.addAttribute(.font, value: updatedFont, range: range)
        }
        for range in foregroundRanges {
            mutable.addAttribute(.foregroundColor, value: foreground, range: range)
        }
        mutable.endEditing()
        ChatMarkdownDecorator.applyInPlaceStyles(
            to: mutable,
            source: attributed,
            bodyFont: font,
            isUser: isUserBubble
        )
        MobileMarkdownTable.apply(to: mutable, source: attributed, bodyFont: font, foreground: foreground)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)
        ChatMarkdownDecorator.replaceMathExpressions(in: mutable, bodyFont: font, foreground: foreground)
        return mutable
    }

    private struct ResizedUIFontKey: Hashable {
        let descriptor: UIFontDescriptor
        let sizeBits: UInt
    }

    private static var resizedFontCache: [ResizedUIFontKey: UIFont] = [:]
    private static let resizedFontCacheLimit = 256

    private static func resized(_ font: UIFont, to size: CGFloat) -> UIFont {
        if abs(size - font.pointSize) < 0.01 { return font }
        let descriptor = font.fontDescriptor
        let key = ResizedUIFontKey(descriptor: descriptor, sizeBits: size.bitPattern)
        if let hit = resizedFontCache[key] { return hit }
        if resizedFontCache.count >= resizedFontCacheLimit {
            resizedFontCache.removeAll(keepingCapacity: true)
        }
        let resolved = UIFont(descriptor: descriptor, size: size)
        resizedFontCache[key] = resolved
        return resolved
    }

    private static func font(for intent: InlinePresentationIntent, base: UIFont) -> UIFont {
        if intent.contains(.code) {
            return UIFont.monospacedSystemFont(ofSize: base.pointSize * 0.92, weight: .regular)
        }
        var traits = base.fontDescriptor.symbolicTraits
        if intent.contains(.stronglyEmphasized) {
            return UIFont.systemFont(ofSize: base.pointSize, weight: .semibold)
        }
        if intent.contains(.emphasized) {
            traits.insert(.traitItalic)
            if let descriptor = base.fontDescriptor.withSymbolicTraits(traits) {
                return UIFont(descriptor: descriptor, size: base.pointSize)
            }
        }
        return base
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var appliedText: NSAttributedString?
        var source: Source?
        var converted: NSAttributedString?
        var sizes: [CGFloat: CGSize] = [:]
        /// Last scroll mode queued for the live view; nil until the first measurement.
        var scheduledScrollMode: Bool?
        /// Last overflow state reported through `onOverflowChange`.
        var reportedOverflow: Bool?
        var linkHandler: ((URL) -> (() -> Void)?)?

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            switch textItem.content {
            case .textAttachment(let attachment):
                guard let openable = attachment as? any ChatTextAttachmentOpening else { return defaultAction }
                return UIAction { _ in openable.open() }
            case .link(let url):
                guard let action = linkHandler?(url) else { return defaultAction }
                return UIAction { _ in action() }
            default:
                return defaultAction
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            (scrollView as? EdgeFadeTextView)?.refreshEdgeFade()
        }
    }

    struct Source: Equatable {
        let attributed: AttributedString
        let fontSize: CGFloat
        let foreground: UIColor

        static func == (lhs: Source, rhs: Source) -> Bool {
            lhs.fontSize == rhs.fontSize && lhs.foreground == rhs.foreground
                && ChatTextPresentation.matches(lhs.attributed, rhs.attributed)
        }
    }
}
#elseif os(macOS)
import SwiftUI
import AppKit
import QuartzCore

/// Mac counterpart of the iOS selectable bubble text: a non-editable
/// `NSTextView` gives native partial selection, Copy, link handling and the
/// context menu. Overlong text scrolls inside the bubble behind the same
/// height cap, with edge fades and the scroll-more report used on iOS.
struct SelectableAttributedText: View {
    let attributed: AttributedString
    var foreground: Color = Palette.inkPrimary
    var tint: Color = Palette.accent
    var fontStyle: SessionFontStyle = .bubbleBody
    var maxHeight: CGFloat? = nil
    /// Keeps parity with the iOS interface; macOS conversations scroll externally.
    var autoFollowBottom: Bool = false
    var onMoreAboveChange: ((Bool) -> Void)? = nil
    var onMoreBelowChange: ((Bool) -> Void)? = nil
    /// Kept in sync with the iOS interface; macOS bubbles are uncapped.
    var onOverflowChange: ((Bool) -> Void)? = nil
    /// Original markdown source; Mac hover copy uses it (selection copy stays native).
    var sourceMarkdown: String? = nil
    /// Kept in sync with the iOS interface; macOS uses `MacPathLinks`.
    var linkHandler: ((URL) -> (() -> Void)?)? = nil
    /// Keeps Markdown chrome (code cards/highlighting) legible inside user bubbles.
    var isUserBubble: Bool = false
    /// Shrink-wrap width to content (used for user bubbles and table cells);
    /// full-width assistant replies pass `false`.
    var hugWidth: Bool = true

    @Environment(\.sessionTextScale) private var sessionTextScale
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.macConversationTextDocument) private var document
    @Environment(\.macMessageSelectionID) private var selectionID
    @Environment(\.macRowMeasurement) private var measurementOnly
    @Environment(\.chatWorkingDirectory) private var workingDirectory

    var body: some View {
        MacSelectableTextView(
            attributed: attributed,
            font: Typography.sessionUIFont(fontStyle, scale: sessionTextScale * interfaceScale),
            foreground: NSColor(foreground),
            tint: NSColor(tint),
            maxHeight: maxHeight,
            onMoreBelowChange: onMoreBelowChange,
            document: document,
            selectionID: selectionID,
            measurementOnly: measurementOnly,
            sourceMarkdown: sourceMarkdown,
            workingDirectory: workingDirectory,
            hugWidth: hugWidth
        )
        .accessibilityLabel(Text(String(attributed.characters)))
    }
}

/// Scroll container that fades the clipped edges and reports hidden text below.
private final class FadingTextScrollView: NSScrollView {
    private static let fadeLength: CGFloat = 24
    var onMoreBelowChange: ((Bool) -> Void)?
    private var reportedMoreBelow: Bool?
    private var fadeMask: CAGradientLayer?

    override func layout() {
        super.layout()
        syncDocumentFrame()
        refreshEdgeFade()
    }

    private func syncDocumentFrame() {
        guard let textView = documentView as? NSTextView else { return }
        let width = max(1, contentSize.width)
        var targetHeight = max(0, contentSize.height)
        if let container = textView.textContainer, let layout = textView.layoutManager {
            if abs(container.size.width - width) > 0.25 || container.size.height != .greatestFiniteMagnitude {
                container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
            }
            layout.ensureLayout(for: container)
            let used = ceil(layout.usedRect(for: container).height + textView.textContainerInset.height * 2)
            targetHeight = max(targetHeight, used)
        }
        if abs(textView.frame.width - width) > 0.5 || abs(textView.frame.height - targetHeight) > 0.5 {
            textView.setFrameSize(NSSize(width: width, height: targetHeight))
        }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        refreshEdgeFade()
    }

    /// A non-scrolling bubble passes wheel events to the conversation.
    override func scrollWheel(with event: NSEvent) {
        if hasVerticalScroller {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }

    func refreshEdgeFade() {
        // Full-height Mac rows have no clipped tail. Native layout invokes this
        // even when apply skipped it, so avoid forcing a backing layer here.
        guard hasVerticalScroller else {
            if layer?.mask != nil { layer?.mask = nil }
            reportMoreBelow(false)
            return
        }
        wantsLayer = true
        let visible = contentView.bounds
        let contentHeight = documentView?.frame.height ?? 0
        let canScroll = hasVerticalScroller && visible.height > 1 && contentHeight > visible.height + 1
        let topActive = canScroll && visible.minY > 1
        let bottomActive = canScroll && visible.maxY < contentHeight - 1
        reportMoreBelow(bottomActive)
        guard let layer else { return }
        guard topActive || bottomActive else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let height = max(bounds.height, 1)
        let topStop = topActive ? min(Self.fadeLength / height, 0.4) : 0
        let bottomStop = bottomActive ? min(Self.fadeLength / height, 0.4) : 0
        let mask = fadeMask ?? CAGradientLayer()
        if fadeMask == nil {
            fadeMask = mask
        }
        layer.mask = mask
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = layer.bounds
        // The scroll view's backing layer is geometry-flipped: location 0 is the top edge
        // (verified on screen 2026-10-04; the unflipped assumption faded the wrong edge).
        mask.startPoint = CGPoint(x: 0.5, y: 0)
        mask.endPoint = CGPoint(x: 0.5, y: 1)
        mask.colors = [
            NSColor.black.withAlphaComponent(topActive ? 0 : 1).cgColor,
            NSColor.black.cgColor,
            NSColor.black.cgColor,
            NSColor.black.withAlphaComponent(bottomActive ? 0 : 1).cgColor,
        ]
        mask.locations = [0, topStop, 1 - bottomStop, 1] as [NSNumber]
        CATransaction.commit()
    }

    private func reportMoreBelow(_ value: Bool) {
        guard let onMoreBelowChange, reportedMoreBelow != value else { return }
        reportedMoreBelow = value
        DispatchQueue.main.async { onMoreBelowChange(value) }
    }
}

private struct MacSelectableTextView: NSViewRepresentable {
    let attributed: AttributedString
    let font: NSFont
    let foreground: NSColor
    let tint: NSColor
    let maxHeight: CGFloat?
    let onMoreBelowChange: ((Bool) -> Void)?
    var document: MacConversationTextDocument?
    var selectionID: Int?
    /// Off-screen row measurement: size through the same detached TextKit
    /// path, but never take the document-owned text view from a live row.
    var measurementOnly = false
    /// Original markdown source (hover copy uses it; selection copy stays native).
    var sourceMarkdown: String? = nil
    /// Session project directory: relative paths in the text resolve against it.
    var workingDirectory: String? = nil
    var hugWidth: Bool = true

    /// Conversion to NSAttributedString and measurement are the cost of a
    /// window resize (SwiftUI measures each visible bubble several times per
    /// width), so both are cached until the text or its styling changes.
    final class Coordinator {
        var appliedText: NSAttributedString?
        var source: Source?
        var converted: NSAttributedString?
        lazy var standaloneEngine = MacSingleTextEngine()
        var standaloneView: MacDirectMessageTextView?
        /// Keep the chosen native text network alive through representable updates.
        var textStorage: NSTextStorage?
    }

    struct Source: Equatable {
        let attributed: AttributedString
        let fontSize: CGFloat
        let foreground: NSColor
        let workingDirectory: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The Mac shows full-height bubbles (no cap): the conversation owns
    /// scrolling, so a per-row scroll wrapper is pure overhead. Only capped
    /// rows keep the fading scroll container.
    private var usesScrollWrapper: Bool { maxHeight != nil }

    private func configureStaticAttributes(on textView: NSTextView) {
        // These flags are shared across the message text view. Reassigning them
        // needlessly on reuse can trigger layout work even when already set.
        if textView.isEditable { textView.isEditable = false }
        if !textView.isSelectable { textView.isSelectable = true }
        if textView.drawsBackground { textView.drawsBackground = false }
        if !textView.isRichText { textView.isRichText = true }
        if textView.textContainerInset != .zero { textView.textContainerInset = .zero }
        // SwiftUI and FadingTextScrollView own the text view's frame explicitly;
        // letting TextKit auto-resize during drawRect: mutates autoresizing
        // constraints in the display cycle and crashes AppKit.
        if textView.isVerticallyResizable { textView.isVerticallyResizable = false }
        if textView.isHorizontallyResizable { textView.isHorizontallyResizable = false }
        let maximumSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if textView.maxSize != maximumSize { textView.maxSize = maximumSize }
        if !textView.autoresizingMask.isEmpty { textView.autoresizingMask = [] }
        if textView.focusRingType != .none { textView.focusRingType = .none }
        if textView.isAutomaticLinkDetectionEnabled { textView.isAutomaticLinkDetectionEnabled = false }
        if textView.isAutomaticDataDetectionEnabled { textView.isAutomaticDataDetectionEnabled = false }
        if textView.isAutomaticTextCompletionEnabled { textView.isAutomaticTextCompletionEnabled = false }
        if textView.isContinuousSpellCheckingEnabled { textView.isContinuousSpellCheckingEnabled = false }
        if textView.isGrammarCheckingEnabled { textView.isGrammarCheckingEnabled = false }
        if textView.isAutomaticSpellingCorrectionEnabled { textView.isAutomaticSpellingCorrectionEnabled = false }
        if textView.isAutomaticQuoteSubstitutionEnabled { textView.isAutomaticQuoteSubstitutionEnabled = false }
        if textView.isAutomaticDashSubstitutionEnabled { textView.isAutomaticDashSubstitutionEnabled = false }
        if textView.isAutomaticTextReplacementEnabled { textView.isAutomaticTextReplacementEnabled = false }
        if textView.isIncrementalSearchingEnabled { textView.isIncrementalSearchingEnabled = false }
    }

    private func standaloneDirectTextView(coordinator: Coordinator) -> MacDirectMessageTextView {
        if let existing = coordinator.standaloneView {
            return existing
        }
        let created = MacDirectMessageTextView(frame: .zero, textContainer: coordinator.standaloneEngine.container)
        coordinator.standaloneView = created
        return created
    }

    private func makeConfiguredTextView(coordinator: Coordinator) -> NSTextView {
        let textView: NSTextView
        if !usesScrollWrapper, let selectionID, let existing = document?.textView(for: selectionID) {
            textView = existing
        } else if usesScrollWrapper {
            textView = MacMessageTextView(frame: .zero, textContainer: coordinator.standaloneEngine.container)
        } else {
            textView = standaloneDirectTextView(coordinator: coordinator)
        }
        configureStaticAttributes(on: textView)
        return textView
    }

    func makeNSView(context: Context) -> NSView {
        #if DEBUG
        MacTextRowSwitchCounters.makes &+= 1
        MacFirstScrollAttribution.makeCalls += 1
        let makeStart = DispatchTime.now().uptimeNanoseconds
        #endif
        if measurementOnly { return NSView() }
        let storage: NSTextStorage
        if !usesScrollWrapper, let selectionID, let docStorage = document?.storage(for: selectionID) {
            storage = docStorage
        } else {
            storage = context.coordinator.standaloneEngine.storage
        }
        context.coordinator.textStorage = storage
        #if DEBUG
        let textView = macAttr(&MacFirstScrollAttribution.textViewMs) {
            makeConfiguredTextView(coordinator: context.coordinator)
        }
        #else
        let textView = makeConfiguredTextView(coordinator: context.coordinator)
        #endif
        guard usesScrollWrapper else {
            let mount = MacMessageTextMount()
            bindRecovery(on: mount, coordinator: context.coordinator)
            #if DEBUG
            macAttr(&MacFirstScrollAttribution.attachMs) { mount.attach(textView) }
            macAttr(&MacFirstScrollAttribution.applyMs) {
                apply(to: textView, scroll: nil, coordinator: context.coordinator)
            }
            MacFirstScrollAttribution.makeMs += Double(DispatchTime.now().uptimeNanoseconds - makeStart) / 1_000_000
            #else
            mount.attach(textView)
            apply(to: textView, scroll: nil, coordinator: context.coordinator)
            #endif
            return mount
        }
        let scroll = FadingTextScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.frame.size = textView.frame.size
        scroll.documentView = textView
        apply(to: textView, scroll: scroll, coordinator: context.coordinator)
        return scroll
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        #if DEBUG
        MacFirstScrollAttribution.updateCalls += 1
        let updateStart = DispatchTime.now().uptimeNanoseconds
        #endif
        if let scroll = nsView as? FadingTextScrollView {
            guard let textView = scroll.documentView as? NSTextView else { return }
            apply(to: textView, scroll: scroll, coordinator: context.coordinator)
        } else if let mount = nsView as? MacMessageTextMount {
            bindRecovery(on: mount, coordinator: context.coordinator)
            // Re-attach when a document block becomes ready after initial mount
            // or when another cell detached this mount's text view; otherwise a
            // fallback row stays blank while `sizeThatFits` reports full height.
            let targetView: NSTextView
            if let selectionID, let docView = document?.textView(for: selectionID) {
                context.coordinator.textStorage = document?.storage(for: selectionID)
                targetView = docView
            } else {
                context.coordinator.textStorage = context.coordinator.standaloneEngine.storage
                targetView = standaloneDirectTextView(coordinator: context.coordinator)
            }
            if mount.textView !== targetView || targetView.superview !== mount {
                configureStaticAttributes(on: targetView)
                mount.attach(targetView)
            }
            apply(to: targetView, scroll: nil, coordinator: context.coordinator)
        }
        #if DEBUG
        MacFirstScrollAttribution.updateMs += Double(DispatchTime.now().uptimeNanoseconds - updateStart) / 1_000_000
        #endif
    }

    private func bindRecovery(on mount: MacMessageTextMount, coordinator: Coordinator) {
        // Drop the strong reference to `document` from the captured template so
        // `mount -> closure -> document -> textView -> superview(mount)` never cycles.
        var template = self
        template.document = nil
        let doc = document
        let selID = selectionID
        mount.onNeedsAttachment = { [weak doc, weak coordinator] in
            guard let coordinator else { return nil }
            var live = template
            live.document = doc
            let target: NSTextView
            if let selID, let docView = doc?.textView(for: selID) {
                coordinator.textStorage = doc?.storage(for: selID)
                target = docView
            } else {
                coordinator.textStorage = coordinator.standaloneEngine.storage
                target = live.standaloneDirectTextView(coordinator: coordinator)
            }
            live.configureStaticAttributes(on: target)
            live.apply(to: target, scroll: nil, coordinator: coordinator)
            return target
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        #if DEBUG
        MacTextRowSwitchCounters.dismantles &+= 1
        #endif
        if let scroll = nsView as? FadingTextScrollView {
            scroll.onMoreBelowChange = nil
            if let view = scroll.documentView as? NSTextView, view.enclosingScrollView === scroll {
                MacConversationTextDocument.retireTextView(view)
            }
        } else if let mount = nsView as? MacMessageTextMount {
            mount.onNeedsAttachment = nil
            mount.releaseTextView()
        }
        coordinator.textStorage = nil
    }

    /// Single-authority measurement directly through the block's own TextKit 1
    /// engine (or the standalone block engine outside a conversation document).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let coordinator = context.coordinator
        let natural: CGSize
        if !usesScrollWrapper, let selectionID,
           let docSize = {
               #if DEBUG
               MacFirstScrollAttribution.measureCalls += 1
               return macAttr(&MacFirstScrollAttribution.measureMs) {
                   document?.size(for: selectionID, proposalWidth: width, font: font, hugWidth: hugWidth)
               }
               #else
               return document?.size(for: selectionID, proposalWidth: width, font: font, hugWidth: hugWidth)
               #endif
           }() {
            natural = docSize
        } else {
            let ns = converted(coordinator)
            coordinator.standaloneEngine.setText(ns, font: font)
            #if DEBUG
            natural = macAttr(&MacFirstScrollAttribution.measureMs) {
                coordinator.standaloneEngine.size(forProposalWidth: width, font: font, hugWidth: hugWidth)
            }
            MacFirstScrollAttribution.measureCalls += 1
            #else
            natural = coordinator.standaloneEngine.size(forProposalWidth: width, font: font, hugWidth: hugWidth)
            #endif
        }
        let scrolling = maxHeight.map { natural.height > $0 + 0.5 } ?? false
        let result = scrolling ? CGSize(width: natural.width, height: maxHeight ?? natural.height) : natural
        // Uncapped (the Mac default) and already unscrolled: nothing to update.
        guard let scroll = nsView as? FadingTextScrollView else { return result }
        coordinator.standaloneEngine.syncContainerWidth(natural.width)
        guard scrolling || scroll.hasVerticalScroller else { return result }
        DispatchQueue.main.async {
            if scroll.hasVerticalScroller != scrolling {
                scroll.hasVerticalScroller = scrolling
            }
            scroll.refreshEdgeFade()
        }
        return result
    }

    private func apply(to textView: NSTextView, scroll: FadingTextScrollView?, coordinator: Coordinator) {
        // Gate standalone storage updates by the mounted text view's actual
        // container, never merely by whether the document owns a block.
        let managedByDocument = !usesScrollWrapper && selectionID != nil
            && textView.textContainer === document?.container(for: selectionID!)
        if !managedByDocument {
            let ns = converted(coordinator)
            if coordinator.appliedText !== ns {
                let isFirstFill = coordinator.appliedText == nil
                let previous = textView.selectedRange()
                coordinator.standaloneEngine.setText(ns, font: font)
                #if DEBUG
                MacTextRowSwitchCounters.textSets &+= 1
                #endif
                if previous.length > 0, NSMaxRange(previous) <= ns.length {
                    textView.setSelectedRange(previous)
                }
                coordinator.appliedText = ns
                if isFirstFill, let scroll {
                    // A capped bubble starts at its first line (the document view is flipped).
                    scroll.contentView.scroll(to: .zero)
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        }
        let linkAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: tint,
            .underlineStyle: 0,
            .cursor: NSCursor.pointingHand,
        ]
        if !(textView.linkTextAttributes.map { NSDictionary(dictionary: $0).isEqual(to: linkAttributes) } ?? false) {
            textView.linkTextAttributes = linkAttributes
        }
        let selectionAttributes: [NSAttributedString.Key: Any] = [
            .backgroundColor: NSColor.selectedTextBackgroundColor,
        ]
        if !NSDictionary(dictionary: textView.selectedTextAttributes).isEqual(to: selectionAttributes) {
            textView.selectedTextAttributes = selectionAttributes
        }
        if maxHeight != nil, let scroll {
            scroll.onMoreBelowChange = onMoreBelowChange
            scroll.refreshEdgeFade()
        } else if scroll?.onMoreBelowChange != nil {
            scroll?.onMoreBelowChange = nil
        }
    }

    private func converted(_ coordinator: Coordinator) -> NSAttributedString {
        #if DEBUG
        MacFirstScrollAttribution.convertedCalls += 1
        let convertedStart = DispatchTime.now().uptimeNanoseconds
        #endif
        if let selectionID, let text = document?.text(for: selectionID) {
            if coordinator.converted !== text {
                coordinator.converted = text
            }
            #if DEBUG
            MacFirstScrollAttribution.convertedMs += Double(DispatchTime.now().uptimeNanoseconds - convertedStart) / 1_000_000
            #endif
            return text
        }
        let source = Source(attributed: attributed, fontSize: font.pointSize, foreground: foreground,
                            workingDirectory: workingDirectory)
        if coordinator.source == source, let converted = coordinator.converted {
            return converted
        }
        let ns = MacMessageTextRenderer.convert(attributed, font: font, foreground: foreground,
                                                workingDirectory: workingDirectory)
        coordinator.source = source
        coordinator.converted = ns
        #if DEBUG
        MacFirstScrollAttribution.convertedMs += Double(DispatchTime.now().uptimeNanoseconds - convertedStart) / 1_000_000
        #endif
        return ns
    }

}

/// Shared conversion for measurement, drawing and the conversation text network.
enum MacMessageTextRenderer {
    /// Process-wide cache key for one resolved display font: the value-equal
    /// source descriptor plus the exact target size. Sharing `NSFont` instances
    /// across all messages prevents AppKit/UIFoundation from allocating a fresh
    /// ~368 KB `_glyphAdvancementCache` per message.
    private struct ResolvedFontKey: Hashable {
        let descriptor: NSFontDescriptor
        let sizeBits: UInt
    }

    private static var scaledFontCache: [ResolvedFontKey: NSFont] = [:]
    private static let scaledFontCacheLimit = 256
    private static var internedFontPool: [ResolvedFontKey: NSFont] = [:]
    private static let internedFontPoolLimit = 512

    /// Deduplicates `NSFont` attributes (especially AppKit `fixAttributes` CJK
    /// and emoji fallback fonts such as `.PingFangUITextSC-*`) to canonical
    /// process-wide instances so UIFoundation shares one `_glyphAdvancementCache`
    /// per `(descriptor, size)` instead of allocating ~368 KB per duplicate.
    static func internFonts(in mutable: NSMutableAttributedString, range: NSRange? = nil) {
        let target = range ?? NSRange(location: 0, length: mutable.length)
        guard target.length > 0 else { return }
        var replacements: [(NSRange, NSFont)] = []
        mutable.enumerateAttribute(.font, in: target, options: []) { value, subRange, _ in
            guard let font = value as? NSFont else { return }
            let key = ResolvedFontKey(descriptor: font.fontDescriptor, sizeBits: font.pointSize.bitPattern)
            if let canonical = internedFontPool[key] {
                if canonical !== font {
                    replacements.append((subRange, canonical))
                }
            } else {
                if internedFontPool.count >= internedFontPoolLimit {
                    internedFontPool.removeAll(keepingCapacity: true)
                }
                internedFontPool[key] = font
            }
        }
        guard !replacements.isEmpty else { return }
        for (subRange, canonical) in replacements {
            mutable.addAttribute(.font, value: canonical, range: subRange)
        }
    }

    static func convert(_ attributed: AttributedString, font: NSFont, foreground: NSColor,
                        workingDirectory: String? = nil, isUser: Bool = false) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        let full = NSRange(location: 0, length: mutable.length)
        guard full.length > 0 else { return mutable }
        let reference = ChatMarkdown.referenceBodyPointSize
        // Collect first, apply after: reaching the text while enumerating it is
        // not supported, and replacing each run's whole attribute dictionary
        // cost more than setting the two attributes this pass owns (0.3 ms vs
        // 0.1 ms per message, 120-message probe 2026-11-16). The result is the
        // same attributes: the font rescaled from the reference size and a
        // foreground only where the run has none.
        var fonts: [(NSRange, NSFont)] = []
        var colorless: [NSRange] = []
        mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            if let existing = attrs[.font] as? NSFont {
                let size = font.pointSize * (existing.pointSize / max(reference, 1))
                if abs(size - existing.pointSize) < 0.01 {
                    // Identity scale: keep existing font without allocating a new NSCTFont.
                } else {
                    let descriptor = existing.fontDescriptor
                    let key = ResolvedFontKey(descriptor: descriptor, sizeBits: size.bitPattern)
                    if let hit = scaledFontCache[key] {
                        fonts.append((range, hit))
                    } else {
                        if scaledFontCache.count >= scaledFontCacheLimit {
                            scaledFontCache.removeAll(keepingCapacity: true)
                        }
                        let resolved = NSFont(descriptor: descriptor, size: size) ?? font
                        scaledFontCache[key] = resolved
                        fonts.append((range, resolved))
                    }
                }
            } else {
                fonts.append((range, font))
            }
            if attrs[.foregroundColor] == nil { colorless.append(range) }
        }
        for (range, resolved) in fonts { mutable.addAttribute(.font, value: resolved, range: range) }
        for range in colorless { mutable.addAttribute(.foregroundColor, value: foreground, range: range) }
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: isUser)
        MacMarkdownTable.apply(to: mutable, source: attributed, bodyFont: font)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)
        ChatMarkdownDecorator.replaceMathExpressions(in: mutable, bodyFont: font, foreground: foreground)
        MacPathLinks.apply(to: mutable, workingDirectory: workingDirectory)
        internFonts(in: mutable)
        return mutable
    }
}

/// Message text view outside the conversation network (capped rows); path
/// links open Finder like the network's own text views.
final class MacMessageTextView: NSTextView {
    private var isDrawing = false

    override func draw(_ dirtyRect: NSRect) {
        isDrawing = true
        defer { isDrawing = false }
        super.draw(dirtyRect)
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard !isDrawing else { return }
        super.setFrameSize(newSize)
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if MacPathLinks.open(link) { return }
        super.clicked(onLink: link, at: charIndex)
    }
}

private struct MacConversationTextDocumentKey: EnvironmentKey {
    static let defaultValue: MacConversationTextDocument? = nil
}

private struct MacMessageSelectionIDKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    var macConversationTextDocument: MacConversationTextDocument? {
        get { self[MacConversationTextDocumentKey.self] }
        set { self[MacConversationTextDocumentKey.self] = newValue }
    }

    var macMessageSelectionID: Int? {
        get { self[MacMessageSelectionIDKey.self] }
        set { self[MacMessageSelectionIDKey.self] = newValue }
    }

    /// Set only by the conversation table's off-screen row measurement.
    @Entry var macRowMeasurement = false

    /// Project directory of the session a conversation belongs to (Mac panes);
    /// relative path mentions resolve against it.
    @Entry var chatWorkingDirectory: String? = nil

    /// Revision counter bumped by `MacConversationTextSelection` whenever
    /// `MacConversationTextDocument.update` changes blocks or style, ensuring
    /// SwiftUI invalidates `MacConversationTable` even when `rows` are unchanged.
    @Entry var macConversationDocumentRevision: UInt64 = 0

    /// Single-owner hover state shared by `MacConversationTable` with fallback
    /// SwiftUI message rows so at most one message ever shows a copy icon.
    @Entry var macConversationHoverState: MacConversationHoverState? = nil
}

/// Per-table hover bridge for rare SwiftUI fallback message rows (`RowCell`).
/// Mutated only when a fallback row enters or leaves hover, so pure-AppKit
/// `MacMessageRowCell` hover transitions emit zero SwiftUI observations.
@MainActor
@Observable
final class MacConversationHoverState {
    var hoveredFallbackSeq: Int?
}

struct MacConversationTextSelection: ViewModifier {
    let identity: ObjectIdentifier
    let messages: [RichMessage]
    /// Retained document from the pane cache. Nil outside Mac panes (previews,
    /// layout tests), where the modifier keeps owning a private one.
    var documentOverride: MacConversationTextDocument? = nil
    var renderText: ((String, Int) -> AttributedString)? = nil
    var mediaRevisions: [Int: Int] = [:]
    @Environment(\.sessionTextScale) private var sessionTextScale
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chatWorkingDirectory) private var workingDirectory
    @State private var document = MacConversationTextDocument()

    func body(content: Content) -> some View {
        let sources = messages.compactMap { message -> MacConversationTextDocument.Source? in
            // The retained document is what a Mac bubble shows, so it renders
            // the same body the bubble does (a user turn's pasted attachment
            // paths stay out of the text).
            guard let text = message.chatBodyText, !text.allSatisfy(\.isWhitespace) else { return nil }
            return .init(id: message.seq, text: text, isUser: message.role.lowercased() == "user",
                         mediaRevision: mediaRevisions[message.seq] ?? 0,
                         isStreaming: message.isStreaming)
        }
        let font = Typography.sessionUIFont(.bubbleBody, scale: sessionTextScale * interfaceScale)
        let style = MacConversationTextDocument.Style(
            font: font, foreground: NSColor(Palette.inkPrimary),
            userForeground: NSColor(Palette.userBubbleForeground),
            isDark: colorScheme == .dark
        )
        let document = documentOverride ?? document
        // This updates AppKit reference objects only, never SwiftUI state. The
        // identity/source/style gate makes ordinary view updates a no-op.
        document.update(identity: identity, sources: sources, style: style) { source in
            let rendered = source.isStreaming
                ? ChatMarkdown.attributed(source.text, cache: false, streaming: true)
                : (renderText?(source.text, source.id) ?? ChatMarkdown.attributed(source.text))
            return MacMessageTextRenderer.convert(
                rendered, font: font,
                foreground: source.isUser ? style.userForeground : style.foreground,
                workingDirectory: workingDirectory,
                isUser: source.isUser
            )
        }
        return content
            .environment(\.macConversationTextDocument, document)
            .environment(\.macConversationDocumentRevision, document.layoutRevision)
            .id(identity)
    }
}
#endif
