import CoreText
import Foundation
import os
#if canImport(AppKit)
import AppKit
typealias MarkdownColor = NSColor
typealias MarkdownFont = NSFont
typealias MarkdownImage = NSImage
#elseif canImport(UIKit)
import UIKit
typealias MarkdownColor = UIColor
typealias MarkdownFont = UIFont
typealias MarkdownImage = UIImage
#endif

// MARK: - Custom TextKit 1 Attributes

extension NSAttributedString.Key {
    nonisolated static let chatInlineCode = NSAttributedString.Key("com.caozc.corral.chatInlineCode")
    nonisolated static let chatCodeBlock = NSAttributedString.Key("com.caozc.corral.chatCodeBlock")
    nonisolated static let chatBlockQuote = NSAttributedString.Key("com.caozc.corral.chatBlockQuote")
    nonisolated static let chatThematicBreak = NSAttributedString.Key("com.caozc.corral.chatThematicBreak")
    nonisolated static let chatHeadingRule = NSAttributedString.Key("com.caozc.corral.chatHeadingRule")
}

nonisolated enum ChatAlertKind: String, Sendable, Equatable {
    case note = "NOTE"
    case tip = "TIP"
    case important = "IMPORTANT"
    case warning = "WARNING"
    case caution = "CAUTION"

    var displayTitle: String {
        switch self {
        case .note: "Note"
        case .tip: "Tip"
        case .important: "Important"
        case .warning: "Warning"
        case .caution: "Caution"
        }
    }

    static func parse(from firstLine: String) -> (kind: Self, markerLength: Int)? {
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[!"), let close = trimmed.firstIndex(of: "]") else { return nil }
        let token = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close]).uppercased()
        guard let kind = Self(rawValue: token) else { return nil }
        let consumed = trimmed.distance(from: trimmed.startIndex, to: trimmed.index(after: close))
        let leadingSpaces = firstLine.prefix(while: { $0 == " " || $0 == "\t" }).count
        return (kind, leadingSpaces + consumed)
    }
}

nonisolated final class ChatCodeBlockDecoration: NSObject, Sendable {
    let blockID: Int
    let language: String?
    let isUser: Bool
    let isHeader: Bool

    init(blockID: Int, language: String?, isUser: Bool, isHeader: Bool = false) {
        self.blockID = blockID
        self.language = language
        self.isUser = isUser
        self.isHeader = isHeader
        super.init()
    }

    var displayLanguage: String {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "code"
        }
        return raw.lowercased()
    }
}

nonisolated final class ChatBlockQuoteDecoration: NSObject, Sendable {
    let blockID: Int
    let depth: Int
    let alertKind: ChatAlertKind?
    let isUser: Bool

    init(blockID: Int, depth: Int, alertKind: ChatAlertKind?, isUser: Bool) {
        self.blockID = blockID
        self.depth = depth
        self.alertKind = alertKind
        self.isUser = isUser
        super.init()
    }
}

// MARK: - Dynamic Light / Dark Editorial Palette (NeatMark-inspired)

nonisolated enum ChatMarkdownPalette {
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat, CGFloat),
                                dark: (CGFloat, CGFloat, CGFloat, CGFloat)) -> MarkdownColor {
        #if canImport(AppKit)
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [
                .darkAqua, .vibrantDark,
                .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark,
            ]) != nil
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        }
        #else
        UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: c.3)
        }
        #endif
    }

    static let inkHeading = dynamic(
        light: (0.078, 0.102, 0.094, 1.0),
        dark: (0.949, 0.957, 0.969, 1.0)
    )
    static let inkPrimary = dynamic(
        light: (0.133, 0.161, 0.149, 1.0),
        dark: (0.882, 0.894, 0.910, 1.0)
    )
    static let inkSecondary = dynamic(
        light: (0.357, 0.400, 0.380, 1.0),
        dark: (0.588, 0.616, 0.651, 1.0)
    )

    static let codeCardBackground = dynamic(
        light: (0.957, 0.969, 0.961, 1.0),
        dark: (0.106, 0.122, 0.149, 1.0)
    )
    static let codeCardBorder = dynamic(
        light: (0.082, 0.137, 0.118, 0.07),
        dark: (0.882, 0.894, 0.918, 0.09)
    )
    static let userCodeCardBackground = dynamic(
        light: (0.078, 0.133, 0.106, 0.045),
        dark: (0.0, 0.0, 0.0, 0.22)
    )
    static let userCodeCardBorder = dynamic(
        light: (0.078, 0.133, 0.106, 0.07),
        dark: (0.882, 0.925, 0.906, 0.12)
    )

    static let quoteBar = dynamic(
        light: (0.710, 0.745, 0.729, 1.0),
        dark: (0.322, 0.345, 0.388, 1.0)
    )
    static let hairline = dynamic(
        light: (0.086, 0.125, 0.110, 0.10),
        dark: (0.882, 0.894, 0.918, 0.11)
    )
    static let codeHeaderText = dynamic(
        light: (0.440, 0.490, 0.467, 1.0),
        dark: (0.561, 0.588, 0.631, 1.0)
    )
    static let copiedText = dynamic(
        light: (0.16, 0.48, 0.30, 1.0),
        dark: (0.38, 0.78, 0.56, 1.0)
    )

    static let tableHeaderBorder = dynamic(
        light: (0.086, 0.125, 0.110, 0.18),
        dark: (0.882, 0.894, 0.918, 0.20)
    )
    static let tableBorder = dynamic(
        light: (0.086, 0.125, 0.110, 0.08),
        dark: (0.882, 0.894, 0.918, 0.09)
    )

    // Semantic GFM Alert accents (ultra-subtle tint; regular quotes stay fill-free)
    static func alertColors(for kind: ChatAlertKind) -> (accent: MarkdownColor, wash: MarkdownColor) {
        switch kind {
        case .note:
            return (
                dynamic(light: (0.180, 0.420, 0.620, 1), dark: (0.420, 0.651, 0.839, 1)),
                dynamic(light: (0.180, 0.420, 0.620, 0.045), dark: (0.420, 0.651, 0.839, 0.07))
            )
        case .tip:
            return (
                dynamic(light: (0.180, 0.490, 0.357, 1), dark: (0.388, 0.722, 0.569, 1)),
                dynamic(light: (0.180, 0.490, 0.357, 0.045), dark: (0.388, 0.722, 0.569, 0.07))
            )
        case .important:
            return (
                dynamic(light: (0.431, 0.298, 0.620, 1), dark: (0.655, 0.525, 0.851, 1)),
                dynamic(light: (0.431, 0.298, 0.620, 0.045), dark: (0.655, 0.525, 0.851, 0.07))
            )
        case .warning:
            return (
                dynamic(light: (0.698, 0.447, 0.118, 1), dark: (0.878, 0.627, 0.294, 1)),
                dynamic(light: (0.698, 0.447, 0.118, 0.05), dark: (0.878, 0.627, 0.294, 0.08))
            )
        case .caution:
            return (
                dynamic(light: (0.722, 0.231, 0.231, 1), dark: (0.886, 0.439, 0.439, 1)),
                dynamic(light: (0.722, 0.231, 0.231, 0.05), dark: (0.886, 0.439, 0.439, 0.08))
            )
        }
    }

    // Syntax highlighting palette (calibrated for both Light & Dark legibility)
    static let syntaxKeyword = dynamic(
        light: (0.561, 0.247, 0.322, 1),
        dark: (0.851, 0.482, 0.576, 1)
    )
    static let syntaxString = dynamic(
        light: (0.212, 0.420, 0.278, 1),
        dark: (0.490, 0.722, 0.565, 1)
    )
    static let syntaxType = dynamic(
        light: (0.176, 0.365, 0.486, 1),
        dark: (0.478, 0.659, 0.780, 1)
    )
    static let syntaxFunction = dynamic(
        light: (0.478, 0.306, 0.153, 1),
        dark: (0.831, 0.631, 0.416, 1)
    )
    static let syntaxNumber = dynamic(
        light: (0.604, 0.302, 0.180, 1),
        dark: (0.871, 0.553, 0.408, 1)
    )
    static let syntaxComment = dynamic(
        light: (0.502, 0.486, 0.455, 1),
        dark: (0.510, 0.505, 0.495, 1)
    )
    static let syntaxAttribute = dynamic(
        light: (0.420, 0.298, 0.549, 1),
        dark: (0.698, 0.573, 0.839, 1)
    )
    static let syntaxProperty = dynamic(
        light: (0.184, 0.388, 0.400, 1),
        dark: (0.439, 0.698, 0.710, 1)
    )
    static let syntaxDiffInsertedFg = dynamic(
        light: (0.169, 0.416, 0.243, 1),
        dark: (0.475, 0.769, 0.557, 1)
    )
    static let syntaxDiffInsertedBg = dynamic(
        light: (0.169, 0.416, 0.243, 0.11),
        dark: (0.475, 0.769, 0.557, 0.14)
    )
    static let syntaxDiffDeletedFg = dynamic(
        light: (0.639, 0.204, 0.204, 1),
        dark: (0.898, 0.451, 0.451, 1)
    )
    static let syntaxDiffDeletedBg = dynamic(
        light: (0.639, 0.204, 0.204, 0.10),
        dark: (0.898, 0.451, 0.451, 0.14)
    )
}

// MARK: - Zero-Copy Code Card Header Attachment

/// Reserves exact vertical height for a fenced code card's top header strip
/// (language badge + click-to-copy action). Renders cleanly via
/// `ChatMarkdownLayoutManager.drawBackground` without inserting fake text into
/// selection/Copy (`original == ""`) and without clipping at character offset 0.
nonisolated final class ChatCodeHeaderAttachment: NSTextAttachment {
    static let headerHeight: CGFloat = 26

    let languageLabel: String
    let rawCode: String
    let isUser: Bool

    private let copiedLock = OSAllocatedUnfairLock<Date?>(initialState: nil)

    var isCopied: Bool {
        copiedLock.withLock { until in
            guard let until else { return false }
            return until > Date.now
        }
    }

    var original: String { "" }
    var selectionLength: Int { 0 }

    private static let emptyImage: MarkdownImage = {
        #if canImport(AppKit)
        let img = NSImage(size: NSSize(width: 1, height: 1))
        img.lockFocus()
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        img.unlockFocus()
        return img
        #else
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        return renderer.image { _ in }
        #endif
    }()

    init(languageLabel: String, rawCode: String, isUser: Bool) {
        self.languageLabel = languageLabel
        self.rawCode = rawCode
        self.isUser = isUser
        super.init(data: nil, ofType: nil)
        image = Self.emptyImage
        bounds = CGRect(x: 0, y: 0, width: 1, height: Self.headerHeight)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @MainActor
    func open() {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rawCode, forType: .string)
        #else
        UIPasteboard.general.string = rawCode
        #endif
        copiedLock.withLock { $0 = Date.now.addingTimeInterval(1.5) }
    }

    override func attachmentBounds(
        for textContainer: NSTextContainer?,
        proposedLineFragment lineFrag: CGRect,
        glyphPosition position: CGPoint,
        characterIndex charIndex: Int
    ) -> CGRect {
        let available = max(60, min(textContainer?.size.width ?? lineFrag.width, lineFrag.width))
        // User bubbles hug short code blocks instead of expanding to full column width;
        // assistant replies span the full readable width cleanly without pass-2 shrink drift.
        let width = isUser ? min(available, 140) : available
        return CGRect(x: 0, y: -4, width: width, height: Self.headerHeight)
    }
}

/// Zero-copy bottom spacer (`6 pt`) appended only when a fenced code card is
/// the very last block in a message so its bottom border never clips tight
/// against the final code line while keeping `usedRect(for:)` exact.
nonisolated final class ChatCodeFooterAttachment: NSTextAttachment {
    static let footerHeight: CGFloat = 6
    var original: String { "" }
    var selectionLength: Int { 0 }

    private static let emptyImage: MarkdownImage = {
        #if canImport(AppKit)
        let img = NSImage(size: NSSize(width: 1, height: 1))
        img.lockFocus()
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        img.unlockFocus()
        return img
        #else
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        return renderer.image { _ in }
        #endif
    }()

    override init(data contentData: Data?, ofType uti: String?) {
        super.init(data: contentData, ofType: uti)
        image = Self.emptyImage
        bounds = CGRect(x: 0, y: 0, width: 1, height: Self.footerHeight)
    }

    convenience init() {
        self.init(data: nil, ofType: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @MainActor func open() {}
}

// MARK: - TextKit 1 Layout Manager (Shared macOS + iOS)

/// Custom TextKit 1 `NSLayoutManager` that draws editorial block chrome
/// (rounded code cards with language header + copy affordance, inline code
/// pills, blockquote vertical accent bars & GFM alert washes, thematic breaks,
/// and H1 bottom hairlines) directly behind native selectable text.
nonisolated final class ChatMarkdownLayoutManager: NSLayoutManager {
    private struct CodeHeaderOverlay {
        let cardRect: CGRect
        let headerLineMaxY: CGFloat
        let language: String
        let isCopied: Bool
    }

    private struct HeaderLineKey: Hashable {
        let text: String
        let isMonospace: Bool
        let isDark: Bool
        let isCopiedColor: Bool
    }

    private struct CachedHeaderLine: @unchecked Sendable {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
    }

    private static let headerLineCache = OSAllocatedUnfairLock<[HeaderLineKey: CachedHeaderLine]>(initialState: [:])

    private static var currentIsDark: Bool {
        #if canImport(AppKit)
        NSAppearance.currentDrawing().bestMatch(from: [
            .darkAqua, .vibrantDark,
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark,
        ]) != nil
        #else
        UITraitCollection.current.userInterfaceStyle == .dark
        #endif
    }

    private static func cachedHeaderLine(text: String, isMonospace: Bool, isDark: Bool, isCopiedColor: Bool) -> CachedHeaderLine {
        let key = HeaderLineKey(text: text, isMonospace: isMonospace, isDark: isDark, isCopiedColor: isCopiedColor)
        if let hit = headerLineCache.withLock({ $0[key] }) {
            return hit
        }
        let font = isMonospace
            ? MarkdownFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
            : MarkdownFont.systemFont(ofSize: 10.5, weight: .medium)
        let cgColor = (isCopiedColor ? ChatMarkdownPalette.copiedText : ChatMarkdownPalette.codeHeaderText).cgColor
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font as CTFont,
            kCTForegroundColorAttributeName: cgColor,
        ]
        let cfAtt = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)
        let line = CTLineCreateWithAttributedString(cfAtt!)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let entry = CachedHeaderLine(line: line, width: width, ascent: ascent, descent: descent)
        headerLineCache.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[key] = entry
        }
        return entry
    }

    private struct BlockDecorationIndex {
        var codeBlocks: [(range: NSRange, decoration: ChatCodeBlockDecoration)] = []
        var quoteBlocks: [(range: NSRange, decoration: ChatBlockQuoteDecoration)] = []
        var thematicBreaks: [NSRange] = []
        var headingRules: [NSRange] = []

        var isEmpty: Bool {
            codeBlocks.isEmpty && quoteBlocks.isEmpty && thematicBreaks.isEmpty && headingRules.isEmpty
        }
    }

    private var cachedBlockIndex: BlockDecorationIndex?
    private weak var cachedBlockStorage: NSTextStorage?
    private var cachedBlockStorageLength = -1

    private func invalidateBlockDecorationCache() {
        cachedBlockIndex = nil
        cachedBlockStorage = nil
        cachedBlockStorageLength = -1
    }

    #if canImport(AppKit)
    override func replaceTextStorage(_ newTextStorage: NSTextStorage) {
        invalidateBlockDecorationCache()
        super.replaceTextStorage(newTextStorage)
    }

    override func processEditing(
        for textStorage: NSTextStorage,
        edited editMask: NSTextStorageEditActions,
        range newCharRange: NSRange,
        changeInLength delta: Int,
        invalidatedRange invalidatedCharRange: NSRange
    ) {
        invalidateBlockDecorationCache()
        super.processEditing(
            for: textStorage,
            edited: editMask,
            range: newCharRange,
            changeInLength: delta,
            invalidatedRange: invalidatedCharRange
        )
    }
    #else
    override func processEditing(
        for textStorage: NSTextStorage,
        edited editMask: NSTextStorage.EditActions,
        range newCharRange: NSRange,
        changeInLength delta: Int,
        invalidatedRange invalidatedCharRange: NSRange
    ) {
        invalidateBlockDecorationCache()
        super.processEditing(
            for: textStorage,
            edited: editMask,
            range: newCharRange,
            changeInLength: delta,
            invalidatedRange: invalidatedCharRange
        )
    }
    #endif

    /// Scans the four custom block-decoration attributes once per storage edit
    /// using targeted single-key enumeration (avoiding per-tile `[Key: Any]`
    /// dictionary bridging during scrolling).
    private func blockDecorationIndex(for storage: NSTextStorage) -> BlockDecorationIndex {
        if let cached = cachedBlockIndex,
           cachedBlockStorage === storage,
           cachedBlockStorageLength == storage.length {
            return cached
        }
        var index = BlockDecorationIndex()
        let full = NSRange(location: 0, length: storage.length)
        if full.length > 0 {
            var seenCodeIDs = Set<Int>()
            storage.enumerateAttribute(.chatCodeBlock, in: full, options: []) { value, range, _ in
                if let dec = value as? ChatCodeBlockDecoration, seenCodeIDs.insert(dec.blockID).inserted {
                    let fullRange = fullBlockRange(in: storage, seedRange: range, key: .chatCodeBlock) { val in
                        (val as? ChatCodeBlockDecoration)?.blockID == dec.blockID
                    }
                    index.codeBlocks.append((fullRange, dec))
                }
            }
            var seenQuoteIDs = Set<Int>()
            storage.enumerateAttribute(.chatBlockQuote, in: full, options: []) { value, range, _ in
                if let dec = value as? ChatBlockQuoteDecoration, seenQuoteIDs.insert(dec.blockID).inserted {
                    let fullRange = fullBlockRange(in: storage, seedRange: range, key: .chatBlockQuote) { val in
                        (val as? ChatBlockQuoteDecoration)?.blockID == dec.blockID
                    }
                    index.quoteBlocks.append((fullRange, dec))
                }
            }
            storage.enumerateAttribute(.chatThematicBreak, in: full, options: []) { value, range, _ in
                if (value as? Bool) == true {
                    index.thematicBreaks.append(range)
                }
            }
            storage.enumerateAttribute(.chatHeadingRule, in: full, options: []) { value, range, _ in
                if (value as? Bool) == true {
                    index.headingRules.append(range)
                }
            }
        }
        cachedBlockIndex = index
        cachedBlockStorage = storage
        cachedBlockStorageLength = storage.length
        return index
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        var headerOverlays: [CodeHeaderOverlay] = []
        if glyphsToShow.length > 0, let storage = textStorage, storage.length > 0 {
            let index = blockDecorationIndex(for: storage)
            if !index.isEmpty {
                let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
                if charRange.length > 0, NSMaxRange(charRange) <= storage.length {
                    #if canImport(AppKit)
                    let ctx = NSGraphicsContext.current?.cgContext
                    #else
                    let ctx = UIGraphicsGetCurrentContext()
                    #endif
                    if let ctx {
                        ctx.saveGState()
                        headerOverlays = drawBlockDecorations(
                            in: ctx,
                            storage: storage,
                            index: index,
                            charRange: charRange,
                            origin: origin
                        )
                        ctx.restoreGState()
                    }
                }
            }
        }
        // Paint block card backgrounds before AppKit/UIKit background runs so
        // native text selection highlights and diff line washes layer on top.
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        if !headerOverlays.isEmpty {
            #if canImport(AppKit)
            let ctx = NSGraphicsContext.current?.cgContext
            #else
            let ctx = UIGraphicsGetCurrentContext()
            #endif
            if let ctx {
                ctx.saveGState()
                drawCodeHeaderOverlays(headerOverlays, in: ctx, origin: origin)
                ctx.restoreGState()
            }
        }
    }

    private func codeCardGeometry(
        _ decoration: ChatCodeBlockDecoration,
        seedRange: NSRange,
        storage: NSTextStorage,
        origin: CGPoint
    ) -> (cardRect: CGRect, headerAttachment: ChatCodeHeaderAttachment?, headerLineMaxY: CGFloat?)? {
        let fullChars = fullBlockRange(in: storage, seedRange: seedRange, key: .chatCodeBlock) { val in
            (val as? ChatCodeBlockDecoration)?.blockID == decoration.blockID
        }
        let glyphs = glyphRange(forCharacterRange: fullChars, actualCharacterRange: nil)
        guard glyphs.length > 0, let container = textContainer(forGlyphAt: glyphs.location, effectiveRange: nil) else {
            return nil
        }

        var minY = CGFloat.greatestFiniteMagnitude
        var maxY: CGFloat = 0
        var headerAttachment: ChatCodeHeaderAttachment?
        var headerLineMaxY: CGFloat?

        if fullChars.location < storage.length,
           let att = storage.attribute(.attachment, at: fullChars.location, effectiveRange: nil) as? ChatCodeHeaderAttachment {
            headerAttachment = att
        }

        var lineIndex = 0
        enumerateLineFragments(forGlyphRange: glyphs) { lineRect, usedRect, _, _, _ in
            if lineIndex == 0 {
                minY = lineRect.minY
                if headerAttachment != nil {
                    headerLineMaxY = lineRect.maxY
                }
            }
            // Use `usedRect.maxY` on the final line so paragraphSpacing after the
            // card stays outside the card border as breathing room.
            maxY = max(maxY, usedRect.maxY)
            lineIndex += 1
        }
        guard minY < maxY, container.size.width > 16 else { return nil }

        let cardTop = origin.y + minY
        let hasFooter = NSMaxRange(fullChars) > fullChars.location
            && (storage.attribute(.attachment, at: NSMaxRange(fullChars) - 1, effectiveRange: nil) is ChatCodeFooterAttachment)
        let cardBottom = hasFooter ? (origin.y + maxY) : (origin.y + maxY + 8)
        let cardWidth = max(40, container.size.width)
        let cardRect = CGRect(x: origin.x, y: cardTop, width: cardWidth, height: max(24, cardBottom - cardTop))
        return (cardRect, headerAttachment, headerLineMaxY)
    }

    private func drawCodeHeaderOverlays(
        _ overlays: [CodeHeaderOverlay],
        in ctx: CGContext,
        origin: CGPoint
    ) {
        let radius: CGFloat = 8
        for overlay in overlays {
            let cardRect = overlay.cardRect
            let cardPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.saveGState()
            ctx.addPath(cardPath)
            ctx.clip()
            let headerBottom = origin.y + overlay.headerLineMaxY
            let headerH = max(22, headerBottom - cardRect.minY)
            let headerRect = CGRect(x: cardRect.minX, y: cardRect.minY + 1, width: cardRect.width, height: headerH)
            drawCodeHeaderLabels(language: overlay.language, isCopied: overlay.isCopied, in: headerRect, ctx: ctx)
            ctx.restoreGState()
        }
    }

    private func drawBlockDecorations(
        in ctx: CGContext,
        storage: NSTextStorage,
        index: BlockDecorationIndex,
        charRange: NSRange,
        origin: CGPoint
    ) -> [CodeHeaderOverlay] {
        var headerOverlays: [CodeHeaderOverlay] = []
        for entry in index.codeBlocks where NSIntersectionRange(entry.range, charRange).length > 0 {
            if let overlay = drawCodeCard(entry.decoration, seedRange: entry.range, storage: storage, origin: origin, ctx: ctx) {
                headerOverlays.append(overlay)
            }
        }
        for entry in index.quoteBlocks where NSIntersectionRange(entry.range, charRange).length > 0 {
            drawBlockQuote(entry.decoration, seedRange: entry.range, storage: storage, origin: origin, ctx: ctx)
        }
        for range in index.thematicBreaks where NSIntersectionRange(range, charRange).length > 0 {
            drawThematicBreak(range: range, origin: origin, ctx: ctx)
        }
        for range in index.headingRules where NSIntersectionRange(range, charRange).length > 0 {
            drawHeadingRule(range: range, origin: origin, ctx: ctx)
        }
        return headerOverlays
    }

    private func fullBlockRange(
        in storage: NSTextStorage,
        seedRange: NSRange,
        key: NSAttributedString.Key,
        matches: (Any?) -> Bool
    ) -> NSRange {
        var start = seedRange.location
        var end = NSMaxRange(seedRange)
        while start > 0 {
            var effective = NSRange()
            let val = storage.attribute(key, at: start - 1, effectiveRange: &effective)
            if matches(val) {
                start = effective.location
            } else {
                break
            }
        }
        while end < storage.length {
            var effective = NSRange()
            let val = storage.attribute(key, at: end, effectiveRange: &effective)
            if matches(val) {
                end = NSMaxRange(effective)
            } else {
                break
            }
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    private func drawCodeCard(
        _ decoration: ChatCodeBlockDecoration,
        seedRange: NSRange,
        storage: NSTextStorage,
        origin: CGPoint,
        ctx: CGContext
    ) -> CodeHeaderOverlay? {
        guard let geometry = codeCardGeometry(decoration, seedRange: seedRange, storage: storage, origin: origin) else {
            return nil
        }
        let cardRect = geometry.cardRect
        let radius: CGFloat = 8
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Card fill
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        let bgColor = decoration.isUser ? ChatMarkdownPalette.userCodeCardBackground : ChatMarkdownPalette.codeCardBackground
        ctx.setFillColor(bgColor.cgColor)
        ctx.fill(cardRect)
        ctx.restoreGState()

        // Whisper-soft 0.5 pt border
        let strokeRect = cardRect.insetBy(dx: 0.25, dy: 0.25)
        let strokePath = CGPath(roundedRect: strokeRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let borderColor = decoration.isUser ? ChatMarkdownPalette.userCodeCardBorder : ChatMarkdownPalette.codeCardBorder
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(0.5)
        ctx.addPath(strokePath)
        ctx.strokePath()

        guard let headerLineMaxY = geometry.headerLineMaxY else { return nil }
        return CodeHeaderOverlay(
            cardRect: cardRect,
            headerLineMaxY: headerLineMaxY,
            language: geometry.headerAttachment?.languageLabel ?? decoration.displayLanguage,
            isCopied: geometry.headerAttachment?.isCopied ?? false
        )
    }

    private func drawCodeHeaderLabels(language: String, isCopied: Bool, in headerRect: CGRect, ctx: CGContext) {
        let isDark = Self.currentIsDark
        let lang = Self.cachedHeaderLine(text: language, isMonospace: true, isDark: isDark, isCopiedColor: false)
        let copyText = isCopied ? "✓ Copied" : "Copy"
        let copy = Self.cachedHeaderLine(text: copyText, isMonospace: false, isDark: isDark, isCopiedColor: isCopied)

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let langBaselineY = headerRect.minY + floor((headerRect.height + lang.ascent - lang.descent) * 0.5)
        ctx.textPosition = CGPoint(x: headerRect.minX + 12, y: langBaselineY)
        CTLineDraw(lang.line, ctx)

        if headerRect.width > lang.width + copy.width + 36 {
            let copyBaselineY = headerRect.minY + floor((headerRect.height + copy.ascent - copy.descent) * 0.5)
            ctx.textPosition = CGPoint(x: headerRect.maxX - copy.width - 12, y: copyBaselineY)
            CTLineDraw(copy.line, ctx)
        }
        ctx.restoreGState()
    }

    private func drawBlockQuote(
        _ decoration: ChatBlockQuoteDecoration,
        seedRange: NSRange,
        storage: NSTextStorage,
        origin: CGPoint,
        ctx: CGContext
    ) {
        let fullChars = fullBlockRange(in: storage, seedRange: seedRange, key: .chatBlockQuote) { val in
            (val as? ChatBlockQuoteDecoration)?.blockID == decoration.blockID
        }
        let glyphs = glyphRange(forCharacterRange: fullChars, actualCharacterRange: nil)
        guard glyphs.length > 0, let container = textContainer(forGlyphAt: glyphs.location, effectiveRange: nil) else {
            return
        }

        var minY = CGFloat.greatestFiniteMagnitude
        var maxY: CGFloat = 0
        enumerateLineFragments(forGlyphRange: glyphs) { lineRect, usedRect, _, _, _ in
            minY = min(minY, lineRect.minY)
            maxY = max(maxY, usedRect.maxY)
        }
        guard minY < maxY else { return }

        let top = max(origin.y, origin.y + minY - 2)
        let bottom = origin.y + maxY + 3
        let height = max(14, bottom - top)
        let width = max(24, container.size.width)

        let barColor: MarkdownColor
        if let alert = decoration.alertKind {
            let pair = ChatMarkdownPalette.alertColors(for: alert)
            barColor = pair.accent
            // Only explicit GFM Alerts get a whisper-soft semantic tint;
            // ordinary blockquotes stay completely fill-free and airy.
            let washRect = CGRect(x: origin.x, y: top, width: width, height: height)
            let washPath = CGPath(roundedRect: washRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.setFillColor(pair.wash.cgColor)
            ctx.addPath(washPath)
            ctx.fillPath()
        } else {
            barColor = ChatMarkdownPalette.quoteBar
        }

        // Leading 2.5 pt rounded accent bar(s) — nested quotes render secondary bars
        let levels = min(max(1, decoration.depth), 3)
        for level in 0..<levels {
            let barX = origin.x + 1 + CGFloat(level) * 12
            let barRect = CGRect(x: barX, y: top + 2, width: 2.5, height: max(8, height - 4))
            let barPath = CGPath(roundedRect: barRect, cornerWidth: 1.25, cornerHeight: 1.25, transform: nil)
            ctx.setFillColor(barColor.cgColor)
            ctx.addPath(barPath)
            ctx.fillPath()
        }
    }

    private func drawThematicBreak(range: NSRange, origin: CGPoint, ctx: CGContext) {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0, let container = textContainer(forGlyphAt: glyphs.location, effectiveRange: nil) else {
            return
        }
        let lineRect = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let y = floor(origin.y + lineRect.midY) + 0.5
        ctx.setFillColor(ChatMarkdownPalette.hairline.cgColor)
        ctx.fill(CGRect(x: origin.x, y: y, width: max(20, container.size.width), height: 1))
    }

    private func drawHeadingRule(range: NSRange, origin: CGPoint, ctx: CGContext) {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0, let container = textContainer(forGlyphAt: glyphs.location, effectiveRange: nil) else {
            return
        }
        let lastGlyph = NSMaxRange(glyphs) - 1
        let usedRect = lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
        let y = floor(origin.y + usedRect.maxY + 2.5) + 0.5
        ctx.setFillColor(ChatMarkdownPalette.hairline.cgColor)
        ctx.fill(CGRect(x: origin.x, y: y, width: max(20, container.size.width), height: 0.5))
    }

    /// Computes exact per-line pill rectangles for an inline-code glyph range.
    /// Derived directly from glyph locations + font ascent/descent instead of
    /// `enumerateEnclosingRects` so wrapped spans never bleed into list indents,
    /// stretch to right margins, cover non-code prose, or collide across lineSpacing.
    func inlineCodePillRects(forGlyphRange glyphs: NSRange, in container: NSTextContainer) -> [CGRect] {
        guard glyphs.length > 0, let storage = textStorage, storage.length > 0 else { return [] }
        let nsString = storage.string as NSString
        var rects: [CGRect] = []

        enumerateLineFragments(forGlyphRange: glyphs) { lineRect, usedRect, _, fragmentGlyphs, _ in
            let sub = NSIntersectionRange(fragmentGlyphs, glyphs)
            guard sub.length > 0 else { return }

            // Exclude trailing line breaks and soft-wrap spaces at line end.
            let visibleStart = sub.location
            var visibleEnd = NSMaxRange(sub)
            while visibleEnd > visibleStart {
                let gi = visibleEnd - 1
                let ci = self.characterIndexForGlyph(at: gi)
                if ci < nsString.length {
                    let u = nsString.character(at: ci)
                    if u == 0x0A || u == 0x0D {
                        visibleEnd -= 1
                        continue
                    }
                    if u == 0x20 && visibleEnd == NSMaxRange(fragmentGlyphs) && NSMaxRange(sub) < NSMaxRange(glyphs) {
                        visibleEnd -= 1
                        continue
                    }
                }
                break
            }
            guard visibleEnd > visibleStart else { return }

            var minX = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            var baselineGlyph = visibleStart
            var maxAscender: CGFloat = 0
            var maxDescender: CGFloat = 0

            for gi in visibleStart..<visibleEnd {
                let prop = self.propertyForGlyph(at: gi)
                if prop.contains(.controlCharacter) || prop.contains(.null) { continue }
                let gx = lineRect.minX + self.location(forGlyphAt: gi).x
                if gx < minX { minX = gx }
                if gx >= maxX {
                    maxX = gx
                    baselineGlyph = gi
                }
                let ci = self.characterIndexForGlyph(at: gi)
                if ci < storage.length, let f = storage.attribute(.font, at: ci, effectiveRange: nil) as? MarkdownFont {
                    maxAscender = max(maxAscender, f.ascender)
                    maxDescender = max(maxDescender, abs(f.descender))
                }
            }
            guard minX < CGFloat.greatestFiniteMagnitude else { return }

            let endX: CGFloat
            if visibleEnd < NSMaxRange(fragmentGlyphs) {
                var nextX = CGFloat.greatestFiniteMagnitude
                for gi in visibleEnd..<NSMaxRange(fragmentGlyphs) {
                    let prop = self.propertyForGlyph(at: gi)
                    if prop.contains(.controlCharacter) || prop.contains(.null) { continue }
                    let gx = lineRect.minX + self.location(forGlyphAt: gi).x
                    if gx > maxX {
                        nextX = gx
                        break
                    }
                }
                endX = nextX < CGFloat.greatestFiniteMagnitude ? min(nextX, usedRect.maxX) : usedRect.maxX
            } else {
                endX = usedRect.maxX
            }

            let clampedLeft = max(usedRect.minX, minX)
            let clampedRight = min(usedRect.maxX, max(endX, clampedLeft))
            guard clampedRight - clampedLeft > 0.5 else { return }

            let asc = maxAscender > 0 ? maxAscender : 11
            let desc = maxDescender > 0 ? maxDescender : 3
            let baselineY = lineRect.minY + self.location(forGlyphAt: baselineGlyph).y
            let topY = max(lineRect.minY, baselineY - asc - 1.0)
            let bottomY = min(lineRect.maxY, baselineY + desc + 1.25)
            guard bottomY - topY > 4 else { return }

            rects.append(CGRect(
                x: clampedLeft - 2.25,
                y: topY,
                width: (clampedRight - clampedLeft) + 4.5,
                height: bottomY - topY
            ))
        }
        return rects
    }
}

// MARK: - Pure-Swift Fast Semantic Syntax Highlighter

nonisolated enum ChatSyntaxHighlighter {
    private enum Dialect {
        case swift, python, js, go, rust, cLike, shell, json, yaml, sql, html, diff, generic

        init(language: String?) {
            switch (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "swift": self = .swift
            case "py", "python", "python3": self = .python
            case "js", "jsx", "javascript", "ts", "tsx", "typescript", "mjs", "cjs": self = .js
            case "go", "golang": self = .go
            case "rs", "rust": self = .rust
            case "c", "h", "cpp", "cc", "cxx", "hpp", "objc", "obj-c", "m", "mm", "java", "kt", "kotlin", "cs", "csharp":
                self = .cLike
            case "sh", "bash", "zsh", "shell", "fish", "console", "terminal":
                self = .shell
            case "json", "jsonc", "json5": self = .json
            case "yaml", "yml", "toml", "ini": self = .yaml
            case "sql", "sqlite", "postgres", "postgresql", "mysql": self = .sql
            case "html", "xml", "svg", "xhtml": self = .html
            case "diff", "patch": self = .diff
            default: self = .generic
            }
        }

        var supportsHashComment: Bool {
            switch self {
            case .python, .shell, .yaml, .generic: true
            default: false
            }
        }

        var supportsSlashComment: Bool {
            switch self {
            case .swift, .js, .go, .rust, .cLike, .json, .generic: true
            default: false
            }
        }

        var supportsDashComment: Bool { self == .sql }

        var keywords: Set<String> {
            switch self {
            case .swift:
                return ["actor", "as", "async", "await", "break", "case", "catch", "class", "continue",
                        "default", "defer", "do", "else", "enum", "extension", "fallthrough", "false",
                        "fileprivate", "final", "for", "func", "guard", "if", "import", "in", "init",
                        "inout", "internal", "is", "lazy", "let", "mutating", "nil", "nonisolated",
                        "open", "override", "private", "protocol", "public", "repeat", "rethrows",
                        "return", "self", "Self", "some", "static", "struct", "subscript", "super",
                        "switch", "throw", "throws", "true", "try", "typealias", "var", "weak", "where", "while"]
            case .python:
                return ["and", "as", "assert", "async", "await", "break", "class", "continue", "def",
                        "del", "elif", "else", "except", "False", "finally", "for", "from", "global",
                        "if", "import", "in", "is", "lambda", "match", "None", "nonlocal", "not", "or",
                        "pass", "raise", "return", "self", "True", "try", "while", "with", "yield"]
            case .js:
                return ["as", "async", "await", "break", "case", "catch", "class", "const", "continue",
                        "debugger", "default", "delete", "do", "else", "enum", "export", "extends",
                        "false", "finally", "for", "from", "function", "if", "implements", "import",
                        "in", "instanceof", "interface", "let", "new", "null", "of", "private",
                        "protected", "public", "readonly", "return", "static", "super", "switch",
                        "this", "throw", "true", "try", "type", "typeof", "undefined", "var", "void",
                        "while", "yield"]
            case .go:
                return ["break", "case", "chan", "const", "continue", "default", "defer", "else",
                        "fallthrough", "false", "for", "func", "go", "goto", "if", "import", "interface",
                        "map", "nil", "package", "range", "return", "select", "struct", "switch", "true",
                        "type", "var"]
            case .rust:
                return ["as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
                        "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop",
                        "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static",
                        "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while"]
            case .cLike:
                return ["auto", "bool", "break", "case", "catch", "char", "class", "const", "continue",
                        "default", "do", "double", "else", "enum", "extern", "false", "final", "float",
                        "for", "if", "import", "int", "interface", "long", "namespace", "new", "nil",
                        "null", "nullptr", "override", "private", "protected", "public", "return",
                        "short", "signed", "sizeof", "static", "struct", "switch", "template", "this",
                        "throw", "true", "try", "typedef", "typename", "unsigned", "using", "virtual",
                        "void", "volatile", "while"]
            case .shell:
                return ["case", "do", "done", "echo", "elif", "else", "esac", "export", "fi", "for",
                        "function", "if", "in", "local", "readonly", "return", "set", "then", "true",
                        "false", "unset", "until", "while", "cd", "git", "curl", "python3", "swift",
                        "xcodebuild", "npm", "uv", "brew", "ssh", "rsync"]
            case .json:
                return ["true", "false", "null"]
            case .yaml:
                return ["true", "false", "null", "yes", "no", "on", "off"]
            case .sql:
                return ["SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
                        "CREATE", "TABLE", "INDEX", "DROP", "ALTER", "JOIN", "LEFT", "RIGHT", "INNER",
                        "OUTER", "ON", "GROUP", "BY", "ORDER", "ASC", "DESC", "LIMIT", "OFFSET", "AND",
                        "OR", "NOT", "IN", "IS", "NULL", "AS", "DISTINCT", "HAVING", "UNION", "CASE",
                        "WHEN", "THEN", "ELSE", "END", "PRIMARY", "KEY", "FOREIGN", "REFERENCES", "BEGIN",
                        "COMMIT", "ROLLBACK", "TRANSACTION", "WITH"]
            case .html, .diff:
                return []
            case .generic:
                return ["func", "fn", "def", "class", "struct", "enum", "let", "var", "const", "if",
                        "else", "for", "while", "return", "import", "from", "try", "catch", "throw",
                        "async", "await", "true", "false", "null", "nil", "None", "public", "private",
                        "static", "final", "switch", "case", "break", "continue"]
            }
        }
    }

    /// Highlights `range` inside `text` in-place using only `.foregroundColor`
    /// (and `.backgroundColor` for diff +/- lines). Never mutates characters.
    @MainActor
    static func highlight(
        _ text: NSMutableAttributedString,
        in range: NSRange,
        language: String?
    ) {
        guard range.length > 0, range.length <= 24_000, NSMaxRange(range) <= text.length else { return }
        let dialect = Dialect(language: language)
        let ns = text.string as NSString
        let slice = ns.substring(with: range)
        let utf16 = Array(slice.utf16)
        let n = utf16.count
        guard n > 0 else { return }

        if dialect == .diff {
            highlightDiff(text, baseOffset: range.location, utf16: utf16)
            return
        }

        if dialect == .html {
            highlightHTML(text, baseOffset: range.location, utf16: utf16)
            return
        }

        let keywords = dialect.keywords
        var i = 0
        while i < n {
            let c = utf16[i]

            // 1. Line / block comments
            if dialect.supportsSlashComment, c == 0x2F, i + 1 < n { // '/'
                if utf16[i + 1] == 0x2F { // '//'
                    let start = i
                    i += 2
                    while i < n && utf16[i] != 0x0A { i += 1 }
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxComment,
                                      range: NSRange(location: range.location + start, length: i - start))
                    continue
                } else if utf16[i + 1] == 0x2A { // '/*'
                    let start = i
                    i += 2
                    while i + 1 < n && !(utf16[i] == 0x2A && utf16[i + 1] == 0x2F) { i += 1 }
                    i = min(n, i + 2)
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxComment,
                                      range: NSRange(location: range.location + start, length: i - start))
                    continue
                }
            }
            if dialect.supportsHashComment, c == 0x23 { // '#'
                let start = i
                while i < n && utf16[i] != 0x0A { i += 1 }
                text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxComment,
                                  range: NSRange(location: range.location + start, length: i - start))
                continue
            }
            if dialect.supportsDashComment, c == 0x2D, i + 1 < n, utf16[i + 1] == 0x2D { // '--'
                let start = i
                while i < n && utf16[i] != 0x0A { i += 1 }
                text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxComment,
                                  range: NSRange(location: range.location + start, length: i - start))
                continue
            }

            // 2. Strings ("...", '...', `...`)
            if c == 0x22 || c == 0x27 || (c == 0x60 && (dialect == .js || dialect == .go || dialect == .shell)) {
                let quote = c
                let start = i
                let triple = (quote == 0x22 || quote == 0x27) && i + 2 < n && utf16[i + 1] == quote && utf16[i + 2] == quote
                i += triple ? 3 : 1
                while i < n {
                    if utf16[i] == 0x5C, i + 1 < n { // '\'
                        i += 2
                        continue
                    }
                    if triple {
                        if i + 2 < n && utf16[i] == quote && utf16[i + 1] == quote && utf16[i + 2] == quote {
                            i += 3
                            break
                        }
                    } else {
                        if utf16[i] == quote {
                            i += 1
                            break
                        }
                        if utf16[i] == 0x0A && quote != 0x60 {
                            break
                        }
                    }
                    i += 1
                }
                // JSON key check: `"key":`
                var color = ChatMarkdownPalette.syntaxString
                if dialect == .json && quote == 0x22 {
                    var look = i
                    while look < n && (utf16[look] == 0x20 || utf16[look] == 0x09) { look += 1 }
                    if look < n && utf16[look] == 0x3A { // ':'
                        color = ChatMarkdownPalette.syntaxProperty
                    }
                }
                text.addAttribute(.foregroundColor, value: color,
                                  range: NSRange(location: range.location + start, length: i - start))
                continue
            }

            // 3. Attributes / directives (@foo, #if) or Shell $VAR
            if (c == 0x40 || (c == 0x23 && (dialect == .swift || dialect == .cLike)) || (c == 0x24 && dialect == .shell)),
               i + 1 < n, isIdentStart(utf16[i + 1]) {
                let start = i
                i += 2
                while i < n && isIdentContinue(utf16[i]) { i += 1 }
                let color = (c == 0x24) ? ChatMarkdownPalette.syntaxProperty : ChatMarkdownPalette.syntaxAttribute
                text.addAttribute(.foregroundColor, value: color,
                                  range: NSRange(location: range.location + start, length: i - start))
                continue
            }

            // 4. Shell flags (--flag / -f)
            if dialect == .shell, c == 0x2D, (i == 0 || isWhitespace(utf16[i - 1])),
               i + 1 < n, (utf16[i + 1] == 0x2D || isIdentStart(utf16[i + 1])) {
                let start = i
                i += 1
                while i < n && (isIdentContinue(utf16[i]) || utf16[i] == 0x2D) { i += 1 }
                text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxAttribute,
                                  range: NSRange(location: range.location + start, length: i - start))
                continue
            }

            // 5. Numbers
            if isDigit(c), (i == 0 || !isIdentContinue(utf16[i - 1])) {
                let start = i
                i += 1
                while i < n && (isIdentContinue(utf16[i]) || utf16[i] == 0x2E) { i += 1 }
                text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxNumber,
                                  range: NSRange(location: range.location + start, length: i - start))
                continue
            }

            // 6. Identifiers, keywords, YAML/TOML keys, types, functions
            if isIdentStart(c) {
                let start = i
                i += 1
                while i < n && isIdentContinue(utf16[i]) { i += 1 }
                let word = String(utf16CodeUnits: Array(utf16[start..<i]), count: i - start)
                let keyCheck = dialect == .sql ? word.uppercased() : word

                if dialect == .yaml {
                    var look = i
                    while look < n && (utf16[look] == 0x20 || utf16[look] == 0x09) { look += 1 }
                    if look < n && (utf16[look] == 0x3A || utf16[look] == 0x3D) { // ':' or '='
                        text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxProperty,
                                          range: NSRange(location: range.location + start, length: i - start))
                        continue
                    }
                }

                if keywords.contains(keyCheck) {
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxKeyword,
                                      range: NSRange(location: range.location + start, length: i - start))
                } else if isUpperASCII(utf16[start]) && word.count >= 2 && word.contains(where: { $0.isLowercase }) {
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxType,
                                      range: NSRange(location: range.location + start, length: i - start))
                } else if i < n && utf16[i] == 0x28 { // '('
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxFunction,
                                      range: NSRange(location: range.location + start, length: i - start))
                }
                continue
            }

            i += 1
        }
    }

    @MainActor
    private static func highlightDiff(_ text: NSMutableAttributedString, baseOffset: Int, utf16: [UInt16]) {
        let n = utf16.count
        var lineStart = 0
        while lineStart < n {
            var lineEnd = lineStart
            while lineEnd < n && utf16[lineEnd] != 0x0A { lineEnd += 1 }
            let lineLen = lineEnd - lineStart
            if lineLen > 0 {
                let first = utf16[lineStart]
                let lineRange = NSRange(location: baseOffset + lineStart, length: lineLen)
                if first == 0x2B && !(lineLen >= 3 && utf16[lineStart + 1] == 0x2B && utf16[lineStart + 2] == 0x2B) { // '+'
                    text.addAttributes([
                        .foregroundColor: ChatMarkdownPalette.syntaxDiffInsertedFg,
                        .backgroundColor: ChatMarkdownPalette.syntaxDiffInsertedBg,
                    ], range: lineRange)
                } else if first == 0x2D && !(lineLen >= 3 && utf16[lineStart + 1] == 0x2D && utf16[lineStart + 2] == 0x2D) { // '-'
                    text.addAttributes([
                        .foregroundColor: ChatMarkdownPalette.syntaxDiffDeletedFg,
                        .backgroundColor: ChatMarkdownPalette.syntaxDiffDeletedBg,
                    ], range: lineRange)
                } else if first == 0x40 && lineLen >= 2 && utf16[lineStart + 1] == 0x40 { // '@@'
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxAttribute, range: lineRange)
                }
            }
            lineStart = lineEnd + 1
        }
    }

    @MainActor
    private static func highlightHTML(_ text: NSMutableAttributedString, baseOffset: Int, utf16: [UInt16]) {
        let n = utf16.count
        var i = 0
        while i < n {
            if utf16[i] == 0x3C { // '<'
                if i + 3 < n && utf16[i + 1] == 0x21 && utf16[i + 2] == 0x2D && utf16[i + 3] == 0x2D {
                    let start = i
                    i += 4
                    while i + 2 < n && !(utf16[i] == 0x2D && utf16[i + 1] == 0x2D && utf16[i + 2] == 0x3E) { i += 1 }
                    i = min(n, i + 3)
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxComment,
                                      range: NSRange(location: baseOffset + start, length: i - start))
                    continue
                }
                i += 1
                if i < n && utf16[i] == 0x2F { i += 1 }
                let tagStart = i
                while i < n && (isIdentContinue(utf16[i]) || utf16[i] == 0x2D) { i += 1 }
                if i > tagStart {
                    text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxKeyword,
                                      range: NSRange(location: baseOffset + tagStart, length: i - tagStart))
                }
                while i < n && utf16[i] != 0x3E {
                    if utf16[i] == 0x22 || utf16[i] == 0x27 {
                        let q = utf16[i]
                        let s = i
                        i += 1
                        while i < n && utf16[i] != q { i += 1 }
                        if i < n { i += 1 }
                        text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxString,
                                          range: NSRange(location: baseOffset + s, length: i - s))
                    } else if isIdentStart(utf16[i]) {
                        let a = i
                        while i < n && (isIdentContinue(utf16[i]) || utf16[i] == 0x2D) { i += 1 }
                        text.addAttribute(.foregroundColor, value: ChatMarkdownPalette.syntaxAttribute,
                                          range: NSRange(location: baseOffset + a, length: i - a))
                    } else {
                        i += 1
                    }
                }
            }
            i += 1
        }
    }

    private static func isIdentStart(_ c: UInt16) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
    }

    private static func isIdentContinue(_ c: UInt16) -> Bool {
        isIdentStart(c) || isDigit(c)
    }

    private static func isDigit(_ c: UInt16) -> Bool {
        c >= 0x30 && c <= 0x39
    }

    private static func isUpperASCII(_ c: UInt16) -> Bool {
        c >= 0x41 && c <= 0x5A
    }

    private static func isWhitespace(_ c: UInt16) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D
    }
}

// MARK: - Shared Block & Inline Decoration Pass

/// Applies rich visual attributes (inline code pills, syntax-highlighted code
/// cards with zero-copy language headers, blockquote bars / GFM alerts,
/// thematic breaks, and H1 hairlines) to a rescaled `NSMutableAttributedString`.
///
/// Split into two phases so table rewrites (`MacMarkdownTable` /
/// `MobileMarkdownTable`) still receive exact unshifted UTF-16 ranges from
/// `source`:
/// 1. `applyInPlaceStyles`: zero character-length changes (attributes only).
/// 2. `insertCodeCardHeaders`: runs after table rewriting and inserts zero-copy
///    `ChatCodeHeaderAttachment` lines in reverse order.
@MainActor
enum ChatMarkdownDecorator {
    private struct CodeBlockSpan {
        let blockID: Int
        let language: String?
        var range: NSRange
    }

    private struct QuoteSpan {
        let blockID: Int
        var depth: Int
        var range: NSRange
    }

    private struct ListRunSpan {
        let range: NSRange
        let intent: PresentationIntent
        let listItemID: Int
        let blockQuoteDepth: Int
    }

    private struct ListIndentGroupKey: Hashable {
        let listID: Int
        let baseIndentBits: UInt
    }

    /// Phase 1: attribute-only pass that never changes `mutable.length`.
    static func applyInPlaceStyles(
        to mutable: NSMutableAttributedString,
        source: AttributedString,
        bodyFont: MarkdownFont,
        isUser: Bool
    ) {
        let fullLength = mutable.length
        guard fullLength > 0 else { return }

        var codeBlocks: [CodeBlockSpan] = []
        var quoteBlocks: [QuoteSpan] = []
        var listMetrics = ChatMarkdown.ListMetrics()
        var listRuns: [ListRunSpan] = []

        for run in source.runs {
            let nsRange = NSRange(run.range, in: source)
            guard nsRange.length > 0, NSMaxRange(nsRange) <= fullLength else { continue }

            if let mathPayload = run.chatMathExpression {
                mutable.addAttribute(.chatMathExpression, value: mathPayload, range: nsRange)
            }

            var isCodeBlock = false
            var isTableCell = false
            var codeBlockID: Int?
            var codeLanguage: String?
            var outermostQuoteID: Int?
            var quoteDepth = 0
            var isH1 = false
            var isThematicBreak = false
            var hasList = false
            var innermostListItemID = 0

            if let intent = run.presentationIntent {
                for comp in intent.components {
                    switch comp.kind {
                    case .codeBlock(let lang):
                        isCodeBlock = true
                        codeBlockID = comp.identity
                        codeLanguage = lang
                    case .tableCell:
                        isTableCell = true
                    case .blockQuote:
                        quoteDepth += 1
                        outermostQuoteID = comp.identity
                    case .header(let level) where level == 1:
                        isH1 = true
                    case .thematicBreak:
                        isThematicBreak = true
                    case .unorderedList, .orderedList:
                        hasList = true
                    case .listItem:
                        if innermostListItemID == 0 { innermostListItemID = comp.identity }
                    default:
                        break
                    }
                }
                if !isCodeBlock && !isTableCell && hasList {
                    listMetrics.record(intent, range: run.range)
                    listRuns.append(ListRunSpan(
                        range: nsRange,
                        intent: intent,
                        listItemID: innermostListItemID,
                        blockQuoteDepth: quoteDepth
                    ))
                }
            }

            if isCodeBlock, let blockID = codeBlockID {
                if let last = codeBlocks.last, last.blockID == blockID {
                    codeBlocks[codeBlocks.count - 1].range = NSUnionRange(last.range, nsRange)
                } else {
                    codeBlocks.append(CodeBlockSpan(blockID: blockID, language: codeLanguage, range: nsRange))
                }
            } else if !isTableCell, let qID = outermostQuoteID, quoteDepth > 0 {
                // Keep code blocks and tables inside blockquotes on their own clean
                // card/grid surface instead of colliding with quote bar chrome.
                if let last = quoteBlocks.last, last.blockID == qID {
                    quoteBlocks[quoteBlocks.count - 1].range = NSUnionRange(last.range, nsRange)
                    quoteBlocks[quoteBlocks.count - 1].depth = max(last.depth, quoteDepth)
                } else {
                    quoteBlocks.append(QuoteSpan(blockID: qID, depth: quoteDepth, range: nsRange))
                }
            }

            if isH1 {
                mutable.addAttribute(.chatHeadingRule, value: true, range: nsRange)
                mutable.addAttribute(.kern, value: -0.35, range: nsRange)
                #if os(iOS)
                let h1Style = (mutable.attribute(.paragraphStyle, at: nsRange.location, effectiveRange: nil) as? NSParagraphStyle)?
                    .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                h1Style.paragraphSpacing = max(h1Style.paragraphSpacing, 7)
                mutable.addAttribute(.paragraphStyle, value: h1Style, range: nsRange)
                #endif
            }

            if isThematicBreak {
                let ruleStyle = NSMutableParagraphStyle()
                ruleStyle.paragraphSpacingBefore = 6
                ruleStyle.paragraphSpacing = 10
                ruleStyle.maximumLineHeight = 10
                mutable.addAttributes([
                    .chatThematicBreak: true,
                    .foregroundColor: MarkdownColor.clear,
                    .paragraphStyle: ruleStyle,
                ], range: nsRange)
            }

            if !isCodeBlock, run.inlinePresentationIntent?.contains(.code) == true {
                mutable.addAttribute(.chatInlineCode, value: true, range: nsRange)
            }
        }

        let nsString = mutable.string as NSString

        // 0. Rescale list marker indents & tab stops to the actual display `bodyFont`
        // (and guard against any rendered marker prefix wider than its column).
        if !listRuns.isEmpty {
            rescaleListParagraphs(
                in: mutable,
                source: source,
                nsString: nsString,
                listMetrics: listMetrics,
                listRuns: listRuns,
                bodyFont: bodyFont
            )
        }

        // 1. Style blockquotes & GFM alerts (preserving list/heading indentation inside quotes).
        for quote in quoteBlocks where NSMaxRange(quote.range) <= mutable.length {
            let range = trimmedLeadingNewlines(quote.range, in: nsString)
            guard range.length > 0 else { continue }
            let firstLineRange = nsString.lineRange(for: NSRange(location: range.location, length: 0))
            let firstLine = nsString.substring(with: firstLineRange)
            let alert = ChatAlertKind.parse(from: firstLine)
            let decoration = ChatBlockQuoteDecoration(
                blockID: quote.blockID,
                depth: quote.depth,
                alertKind: alert?.kind,
                isUser: isUser
            )
            mutable.addAttribute(.chatBlockQuote, value: decoration, range: range)

            let minIndent = CGFloat(min(max(1, quote.depth), 3)) * 14
            var pos = range.location
            let end = NSMaxRange(range)
            while pos < end {
                let paraRange = NSIntersectionRange(nsString.paragraphRange(for: NSRange(location: pos, length: 0)), range)
                guard paraRange.length > 0 else { break }
                let existing = mutable.attribute(.paragraphStyle, at: paraRange.location, effectiveRange: nil) as? NSParagraphStyle
                let style = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                if style.firstLineHeadIndent < minIndent { style.firstLineHeadIndent = minIndent }
                if style.headIndent < minIndent { style.headIndent = minIndent }
                style.tailIndent = -8
                #if os(macOS)
                style.lineSpacing = max(style.lineSpacing, 4)
                style.paragraphSpacing = max(style.paragraphSpacing, NSMaxRange(paraRange) >= end ? 12 : 6)
                #else
                style.lineSpacing = max(style.lineSpacing, 2.5)
                style.paragraphSpacing = max(style.paragraphSpacing, NSMaxRange(paraRange) >= end ? 10 : 5)
                #endif
                mutable.addAttribute(.paragraphStyle, value: style, range: paraRange)
                pos = NSMaxRange(paraRange)
            }

            if let alert {
                let colors = ChatMarkdownPalette.alertColors(for: alert.kind)
                let markerRange = NSRange(location: range.location, length: min(alert.markerLength, range.length))
                mutable.addAttributes([
                    .foregroundColor: colors.accent,
                    .font: MarkdownFont.systemFont(ofSize: bodyFont.pointSize, weight: .semibold),
                ], range: markerRange)
            }
        }

        // 2. Style code blocks + syntax highlight (no insertions yet).
        let codeFont = MarkdownFont.monospacedSystemFont(ofSize: bodyFont.pointSize * 0.88, weight: .regular)
        for block in codeBlocks where NSMaxRange(block.range) <= mutable.length {
            let range = trimmedLeadingAndTrailingNewlines(block.range, in: nsString)
            guard range.length > 0 else { continue }

            // Skip blocks already replaced by a diagram/media attachment.
            var hasAttachment = false
            mutable.enumerateAttribute(.attachment, in: range, options: []) { val, _, stop in
                if val != nil {
                    hasAttachment = true
                    stop.pointee = true
                }
            }
            if hasAttachment { continue }

            let decoration = ChatCodeBlockDecoration(
                blockID: block.blockID,
                language: block.language,
                isUser: isUser
            )
            mutable.addAttribute(.chatCodeBlock, value: decoration, range: range)
            mutable.addAttribute(.font, value: codeFont, range: range)
            mutable.addAttribute(.kern, value: -0.15, range: range)

            let bodyStyle = NSMutableParagraphStyle()
            bodyStyle.firstLineHeadIndent = 12
            bodyStyle.headIndent = 12
            bodyStyle.tailIndent = -12
            bodyStyle.lineSpacing = 3
            bodyStyle.paragraphSpacing = 0
            mutable.addAttribute(.paragraphStyle, value: bodyStyle, range: range)

            let lastLineRange = nsString.paragraphRange(for: NSRange(location: NSMaxRange(range) - 1, length: 0))
            let tailStyle = (bodyStyle.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            tailStyle.paragraphSpacing = 14
            mutable.addAttribute(.paragraphStyle, value: tailStyle, range: NSIntersectionRange(lastLineRange, range))

            if !isUser {
                ChatSyntaxHighlighter.highlight(mutable, in: range, language: block.language)
            }
        }

        // 3. CRITICAL: Strip bridged Foundation presentation-intent attributes and
        // run `fixAttributes(in:)`. On macOS AppKit TextKit 1, retaining
        // `NSInlinePresentationIntent` (.code) causes `fixFontAttributeInRange:`
        // to skip system cascade fallback on `.AppleSystemUIFontMonospaced`,
        // turning CJK, emoji, em-dashes, and Unicode symbols into invisible null
        // glyphs (`cgGlyph == 0`). `MacMarkdownTable` / `MobileMarkdownTable`
        // read intents from `source: AttributedString`, so stripping from `mutable`
        // is completely lossless and preserves exact UTF-16 ranges.
        let full = NSRange(location: 0, length: mutable.length)
        mutable.removeAttribute(NSAttributedString.Key("NSInlinePresentationIntent"), range: full)
        mutable.removeAttribute(NSAttributedString.Key("NSPresentationIntent"), range: full)
        mutable.removeAttribute(NSAttributedString.Key("NSMarkdownSourcePosition"), range: full)
        mutable.fixAttributes(in: full)
    }

    /// Recomputes list `firstLineHeadIndent`, `headIndent`, and `tabStops` for
    /// the actual rendered `bodyFont`, ensuring 2+/3+ digit ordinals, task
    /// markers, and zoomed/Dynamic Type text never overshoot the sole left tab
    /// stop and wrap onto a blank line in TextKit 1.
    private static func rescaleListParagraphs(
        in mutable: NSMutableAttributedString,
        source: AttributedString,
        nsString: NSString,
        listMetrics: ChatMarkdown.ListMetrics,
        listRuns: [ListRunSpan],
        bodyFont: MarkdownFont
    ) {
        struct PendingParagraph {
            let range: NSRange
            let groupKey: ListIndentGroupKey
            let baseIndent: CGFloat
            let isContinuation: Bool
        }

        let minGap = ChatMarkdown.listMarkerGap(for: bodyFont.pointSize)
        var seenParagraphStarts = Set<Int>()
        var pending: [PendingParagraph] = []
        var contentIndentByGroup: [ListIndentGroupKey: CGFloat] = [:]

        for run in listRuns {
            var pos = run.range.location
            let end = NSMaxRange(run.range)
            while pos < end {
                let paraRange = nsString.paragraphRange(for: NSRange(location: pos, length: 0))
                guard paraRange.length > 0 else { break }
                if seenParagraphStarts.insert(paraRange.location).inserted {
                    let extraIndent = CGFloat(run.blockQuoteDepth) * 14
                    if let resolved = listMetrics.indents(
                        for: run.intent,
                        extraIndent: extraIndent,
                        bodyFont: bodyFont
                    ) {
                        let firstItemLocation: Int? = listMetrics.firstRangeByListItemID[run.listItemID].map {
                            NSRange($0, in: source).location
                        }
                        let isContinuation = firstItemLocation.map { paraRange.location > $0 } ?? false
                        let groupKey = ListIndentGroupKey(
                            listID: resolved.ownListID,
                            baseIndentBits: resolved.baseIndent.bitPattern
                        )
                        var requiredContentIndent = resolved.contentIndent

                        // Safety floor against the actual rendered prefix before `\t`.
                        if !isContinuation {
                            let tabRange = nsString.range(of: "\t", options: [], range: paraRange)
                            if tabRange.location != NSNotFound, tabRange.location > paraRange.location {
                                let prefixRange = NSRange(
                                    location: paraRange.location,
                                    length: tabRange.location - paraRange.location
                                )
                                let prefixAttr = mutable.attributedSubstring(from: prefixRange)
                                let prefixLine = CTLineCreateWithAttributedString(prefixAttr)
                                let actualWidth = CGFloat(CTLineGetTypographicBounds(prefixLine, nil, nil, nil))
                                requiredContentIndent = max(
                                    requiredContentIndent,
                                    resolved.baseIndent + ceil(actualWidth + minGap)
                                )
                            }
                        }

                        contentIndentByGroup[groupKey] = max(
                            contentIndentByGroup[groupKey] ?? 0,
                            requiredContentIndent
                        )
                        pending.append(PendingParagraph(
                            range: paraRange,
                            groupKey: groupKey,
                            baseIndent: resolved.baseIndent,
                            isContinuation: isContinuation
                        ))
                    }
                }
                pos = NSMaxRange(paraRange)
            }
        }

        for item in pending {
            guard let contentIndent = contentIndentByGroup[item.groupKey] else { continue }
            let existing = mutable.attribute(.paragraphStyle, at: item.range.location, effectiveRange: nil) as? NSParagraphStyle
            let style = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent = item.isContinuation ? contentIndent : item.baseIndent
            style.headIndent = contentIndent
            style.tabStops = [NSTextTab(textAlignment: .left, location: contentIndent)]
            mutable.addAttribute(.paragraphStyle, value: style, range: item.range)
        }
    }

    /// Phase 2: runs after table rewriting so UTF-16 ranges stay valid, then
    /// inserts zero-copy `ChatCodeHeaderAttachment` strips in reverse order.
    static func insertCodeCardHeaders(into mutable: NSMutableAttributedString) {
        let full = NSRange(location: 0, length: mutable.length)
        guard full.length > 0 else { return }
        let nsString = mutable.string as NSString

        var blocks: [(range: NSRange, decoration: ChatCodeBlockDecoration)] = []
        mutable.enumerateAttribute(.chatCodeBlock, in: full, options: []) { value, range, _ in
            guard let dec = value as? ChatCodeBlockDecoration, !dec.isHeader else { return }
            if let last = blocks.last, last.decoration.blockID == dec.blockID {
                blocks[blocks.count - 1].range = NSUnionRange(last.range, range)
            } else {
                blocks.append((range, dec))
            }
        }
        guard !blocks.isEmpty else { return }

        for block in blocks.reversed() {
            let isFinalBlock = NSMaxRange(block.range) >= mutable.length
            let rawCode = nsString.substring(with: block.range)

            // If this code card is the very last block in the message, append a
            // tiny zero-copy footer spacer so the bottom rounded card border
            // keeps matching breathing room without padding past `usedRect`.
            if isFinalBlock {
                let footerStyle = NSMutableParagraphStyle()
                footerStyle.minimumLineHeight = ChatCodeFooterAttachment.footerHeight
                footerStyle.maximumLineHeight = ChatCodeFooterAttachment.footerHeight
                footerStyle.paragraphSpacing = 0
                let footerDec = ChatCodeBlockDecoration(
                    blockID: block.decoration.blockID,
                    language: block.decoration.language,
                    isUser: block.decoration.isUser,
                    isHeader: false
                )
                let footer = NSMutableAttributedString(string: "\n")
                footer.append(NSAttributedString(attachment: ChatCodeFooterAttachment()))
                footer.addAttributes([
                    .chatCodeBlock: footerDec,
                    .paragraphStyle: footerStyle,
                    .font: MarkdownFont.systemFont(ofSize: 4),
                ], range: NSRange(location: 0, length: footer.length))
                mutable.insert(footer, at: NSMaxRange(block.range))
            }

            let headerAtt = ChatCodeHeaderAttachment(
                languageLabel: block.decoration.displayLanguage,
                rawCode: rawCode,
                isUser: block.decoration.isUser
            )
            let headerDec = ChatCodeBlockDecoration(
                blockID: block.decoration.blockID,
                language: block.decoration.language,
                isUser: block.decoration.isUser,
                isHeader: true
            )
            let headerStyle = NSMutableParagraphStyle()
            headerStyle.firstLineHeadIndent = 0
            headerStyle.headIndent = 0
            headerStyle.paragraphSpacingBefore = block.range.location == 0 ? 0 : 6
            headerStyle.paragraphSpacing = 6

            let header = NSMutableAttributedString(attachment: headerAtt)
            header.append(NSAttributedString(string: "\n"))
            header.addAttributes([
                .chatCodeBlock: headerDec,
                .paragraphStyle: headerStyle,
                .font: MarkdownFont.systemFont(ofSize: 10),
            ], range: NSRange(location: 0, length: header.length))
            mutable.insert(header, at: block.range.location)
        }
    }

    private static func trimmedLeadingNewlines(_ range: NSRange, in string: NSString) -> NSRange {
        var r = range
        while r.length > 0, string.character(at: r.location) == 0x0A {
            r.location += 1
            r.length -= 1
        }
        return r
    }

    private static func trimmedLeadingAndTrailingNewlines(_ range: NSRange, in string: NSString) -> NSRange {
        var r = trimmedLeadingNewlines(range, in: string)
        while r.length > 0, string.character(at: NSMaxRange(r) - 1) == 0x0A {
            r.length -= 1
        }
        return r
    }
}
