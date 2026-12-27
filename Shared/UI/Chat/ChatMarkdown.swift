import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Chat-bubble markdown. Parsing runs on the caller's thread (often main during
/// SwiftUI body), so keep it bounded and cached.
///
/// Foundation's `.inlineOnly*` modes leave headings / lists / tables as literal
/// markers. `.full` strips markers but does not insert newlines or bullets, so
/// we turn presentation intents into visible structure and fonts here.
nonisolated enum ChatMarkdown: Sendable {
    /// Above this size, skip Foundation markdown and show plain text.
    /// Long CJK agent replies commonly exceed 16 KB UTF-8; 256 KB covers realistic
    /// replies while bounding multi-MB raw dumps.
    static let maxInlineMarkdownUTF8Count = ChatDiagramBlock.maxMessageUTF8Bytes

    /// Reference body size baked into cached fonts. Display layer rescales to the
    /// session text size from this baseline.
    static let referenceBodyPointSize: CGFloat = 17

    private final class CacheBox: NSObject {
        let value: AttributedString
        let diagrams: [ChatDiagramBlock]
        init(_ value: AttributedString, diagrams: [ChatDiagramBlock] = []) {
            self.value = value
            self.diagrams = diagrams
        }
    }

    // Process-wide cache for descriptor-derived fonts (italic, bold-italic,
    // rounded links). AppKit's `NSFont(descriptor:size:)` does not unique
    // derived fonts, and each distinct `NSCTFont` lazily allocates a ~368 KB
    // `_glyphAdvancementCache` in UIFoundation.
    nonisolated(unsafe) private static let derivedFontCache: NSCache<NSString, PlatformFont> = {
        let cache = NSCache<NSString, PlatformFont>()
        cache.countLimit = 256
        return cache
    }()

    // NSCache is thread-safe; mark unsafe for Swift 6 static isolation checks.
    nonisolated(unsafe) private static let cache: NSCache<NSString, CacheBox> = {
        let cache = NSCache<NSString, CacheBox>()
        cache.countLimit = 512
        // Attributed strings retain runs, fonts and colors well beyond the
        // source bytes; a byte budget bounds many short bodies as well as the
        // count limit bounds body count.
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    /// Drop parsed bodies under system memory pressure; text re-parses cheaply.
    static func purgeCache() {
        cache.removeAllObjects()
    }

    /// Bubble text without leading or trailing blanks (spaces, blank lines,
    /// and newlines the structure pass inserts); inner blank lines stay.
    static func attributed(_ source: String) -> AttributedString {
        attributed(source, cache: true, streaming: false)
    }

    static func attributed(_ source: String, cache useCache: Bool, streaming: Bool = false) -> AttributedString {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSource.utf8.count > maxInlineMarkdownUTF8Count {
            return AttributedString(trimmedSource)
        }

        if useCache, let cached = cache.object(forKey: trimmedSource as NSString) {
            return cached.value
        }

        let effective = streaming ? stabilizeStreamingMarkdown(trimmedSource) : trimmedSource
        let parsed = parse(effective)
        let result = trimmed(style(parsed))
        if useCache {
            let diagrams = ChatDiagramBlock.candidates(source: trimmedSource, parsed: parsed)
            // Four bytes per source byte is a conservative rendered-size estimate.
            cache.setObject(
                CacheBox(result, diagrams: diagrams),
                forKey: trimmedSource as NSString,
                cost: max(64, trimmedSource.utf8.count * 4)
            )
        }
        return result
    }

    /// Close any dangling triple-backtick or tilde fence at the end of a partial
    /// streaming reply so code blocks render stably without flashing as plain text.
    static func stabilizeStreamingMarkdown(_ raw: String) -> String {
        var openChar: Character?
        var openCount = 0
        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            var idx = rawLine.startIndex
            var spaces = 0
            while idx < rawLine.endIndex, rawLine[idx] == " ", spaces < 3 {
                idx = rawLine.index(after: idx)
                spaces += 1
            }
            guard idx < rawLine.endIndex else { continue }
            let first = rawLine[idx]
            guard first == "`" || first == "~" else { continue }
            var runEnd = idx
            var count = 0
            while runEnd < rawLine.endIndex, rawLine[runEnd] == first {
                runEnd = rawLine.index(after: runEnd)
                count += 1
            }
            guard count >= 3 else { continue }
            let rest = rawLine[runEnd...]
            if openChar == nil {
                if first == "`", rest.contains("`") { continue }
                openChar = first
                openCount = count
            } else if first == openChar, count >= openCount,
                      rest.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                openChar = nil
                openCount = 0
            }
        }
        guard let fenceChar = openChar else { return raw }
        return raw + "\n" + String(repeating: fenceChar, count: openCount)
    }

    static func diagrams(in source: String) -> [ChatDiagramBlock] {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedSource.utf8.count <= maxInlineMarkdownUTF8Count else { return [] }
        if let cached = cache.object(forKey: trimmedSource as NSString) {
            return cached.diagrams
        }
        if !ChatDiagramBlock.hasFenceMarker(trimmedSource) {
            guard let kind = ChatDiagramBlock.infer(trimmedSource) else { return [] }
            return [ChatDiagramBlock(kind: kind, source: trimmedSource, original: trimmedSource,
                                     codeIdentity: nil, progressive: kind == .mermaid)]
        }
        _ = attributed(trimmedSource)
        return cache.object(forKey: trimmedSource as NSString)?.diagrams ?? []
    }

    private static func trimmed(_ text: AttributedString) -> AttributedString {
        let characters = text.characters
        guard let first = characters.firstIndex(where: { !$0.isWhitespace }),
              let last = characters.lastIndex(where: { !$0.isWhitespace }) else {
            return AttributedString()
        }
        return AttributedString(text[first...last])
    }

    /// The first parse in a process pays the markdown parser and font setup (~15 ms on
    /// Apple silicon) and the first block quote another ~15 ms. Delay slightly past the
    /// initial launch frames so it does not contend on CoreText/FontParser locks during
    /// first window layout.
    static func prewarm() {
        Task.detached(priority: .background) {
            try? await Task.sleep(for: .milliseconds(600))
            _ = style(parse(prewarmSample))
        }
    }

    private static let prewarmSample = """
        # 标题 Heading
        **加粗 bold** *italic* `code` ~~strike~~ [link](/a/b.md:1) “引号”

        > quote 引用

        - item
        1. ordered

        | a | b |
        |---|---|
        | 1 | 2 |

        ```
        code block
        ```
        """

    /// Test hook: drop cached parses between cases.
    static func clearCacheForTests() {
        cache.removeAllObjects()
    }

    private static func parse(_ source: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible
        options.appliesSourcePositionAttributes = true
        return MarkdownCJKNormalizer.parse(source, options: options)
    }

    static func styledInline(
        _ parsed: AttributedString,
        scale: CGFloat = 1,
        baseWeight: PlatformFont.Weight = .regular
    ) -> AttributedString {
        var text = parsed
        // Strip per-token source positions before styling so AttributedString
        // runs coalesce and AppKit fixAttributes does not fragment CJK fallback
        // fonts into duplicate NSCTFont instances.
        text.markdownSourcePosition = nil
        let bodySize = referenceBodyPointSize * scale
        text.font = PlatformFont.systemFont(ofSize: bodySize, weight: baseWeight)
        applyInlineStyles(&text, bodySize: bodySize, strongWeight: baseWeight == .regular ? .semibold : .bold)
        return text
    }

    private static func style(_ parsed: AttributedString) -> AttributedString {
        var text = parsed
        // Diagram extraction consumes the unstyled `parsed` copy; stripping
        // `markdownSourcePosition` here coalesces runs in `ChatMarkdown.cache`
        // and prevents AppKit `fixAttributes` from allocating duplicate CJK
        // fallback `NSCTFont` instances (~368 KB glyph cache each).
        text.markdownSourcePosition = nil
        let bodySize = referenceBodyPointSize
        let bodyFont = PlatformFont.systemFont(ofSize: bodySize)
        text.font = bodyFont

        applyInlineStyles(&text, bodySize: bodySize)
        applyBlockStyles(&text, bodySize: bodySize)
        return text
    }

    private static func applyInlineStyles(
        _ text: inout AttributedString,
        bodySize: CGFloat,
        strongWeight: PlatformFont.Weight = .semibold
    ) {
        for (intent, range) in text.runs[\.inlinePresentationIntent].reversed() {
            guard let intent else { continue }
            let isStrong = intent.contains(.stronglyEmphasized)
            let isItalic = intent.contains(.emphasized)
            let isCode = intent.contains(.code)

            if isCode {
                text[range].font = PlatformFont.monospacedSystemFont(
                    ofSize: bodySize * 0.89,
                    weight: isStrong ? strongWeight : .medium
                )
            } else if isStrong && isItalic {
                text[range].font = boldItalicFont(size: bodySize, weight: strongWeight)
                    ?? PlatformFont.systemFont(ofSize: bodySize, weight: strongWeight)
            } else if isStrong {
                text[range].font = PlatformFont.systemFont(ofSize: bodySize, weight: strongWeight)
            } else if isItalic {
                if let italic = italicFont(size: bodySize) {
                    text[range].font = italic
                }
            }
            if intent.contains(.strikethrough) {
                text[range].inlinePresentationIntent = intent
                var attrs = AttributeContainer()
                #if canImport(UIKit)
                attrs.uiKit.strikethroughStyle = .single
                #else
                attrs.appKit.strikethroughStyle = .single
                #endif
                text[range].mergeAttributes(attrs)
            }
        }
        for (link, linkRange) in text.runs[\.link].reversed() where link != nil {
            let subRuns = Array(text[linkRange].runs[\.inlinePresentationIntent])
            for (inlineIntent, subRange) in subRuns.reversed() {
                let isStrong = inlineIntent?.contains(.stronglyEmphasized) == true
                let isItalic = inlineIntent?.contains(.emphasized) == true
                let isCode = inlineIntent?.contains(.code) == true
                text[subRange].font = linkFont(
                    size: bodySize,
                    isStrong: isStrong,
                    isItalic: isItalic,
                    isCode: isCode,
                    strongWeight: strongWeight
                )
            }
        }
    }

    /// Re-applies a heading or table-header font size/weight across `range`
    /// while preserving inline code (monospaced) and italic traits.
    private static func applyHeadingFont(
        to text: inout AttributedString,
        in range: Range<AttributedString.Index>,
        size: CGFloat,
        weight: PlatformFont.Weight = .semibold
    ) {
        let subRuns = Array(text[range].runs[\.inlinePresentationIntent])
        for (inlineIntent, subRange) in subRuns.reversed() {
            if inlineIntent?.contains(.code) == true {
                text[subRange].font = PlatformFont.monospacedSystemFont(ofSize: size * 0.90, weight: weight)
            } else if inlineIntent?.contains(.emphasized) == true {
                text[subRange].font = boldItalicFont(size: size, weight: weight)
                    ?? PlatformFont.systemFont(ofSize: size, weight: weight)
            } else {
                text[subRange].font = PlatformFont.systemFont(ofSize: size, weight: weight)
            }
        }
    }

    struct ListMetrics: Sendable {
        var orderedListIDs: Set<Int> = []
        var maxOrdinalByListID: [Int: Int] = [:]
        var firstRangeByListItemID: [Int: Range<AttributedString.Index>] = [:]

        mutating func record(_ intentBlock: PresentationIntent, range: Range<AttributedString.Index>) {
            var innermostListItemID: Int?
            var isCodeOrTable = false
            var pendingOrdinal: Int?
            for comp in intentBlock.components {
                switch comp.kind {
                case .listItem(let ordinal):
                    if innermostListItemID == nil { innermostListItemID = comp.identity }
                    pendingOrdinal = ordinal
                case .orderedList:
                    orderedListIDs.insert(comp.identity)
                    if let ordinal = pendingOrdinal {
                        maxOrdinalByListID[comp.identity] = max(maxOrdinalByListID[comp.identity] ?? 0, ordinal)
                    }
                    pendingOrdinal = nil
                case .unorderedList:
                    pendingOrdinal = nil
                case .codeBlock, .tableCell:
                    isCodeOrTable = true
                default:
                    break
                }
            }
            if !isCodeOrTable, let itemID = innermostListItemID, firstRangeByListItemID[itemID] == nil {
                firstRangeByListItemID[itemID] = range
            }
        }

        func indents(
            for intentBlock: PresentationIntent,
            extraIndent: CGFloat,
            bodyFont: PlatformFont
        ) -> (baseIndent: CGFloat, contentIndent: CGFloat, ownListID: Int)? {
            var listIDs: [Int] = []
            for comp in intentBlock.components {
                switch comp.kind {
                case .unorderedList, .orderedList:
                    listIDs.append(comp.identity)
                default:
                    break
                }
            }
            guard let ownListID = listIDs.first else { return nil }
            var baseIndent = extraIndent
            for enclosingID in listIDs.dropFirst() {
                baseIndent += ChatMarkdown.listMarkerColumnWidth(
                    isOrdered: orderedListIDs.contains(enclosingID),
                    maxOrdinal: maxOrdinalByListID[enclosingID] ?? 1,
                    bodyFont: bodyFont
                )
            }
            let markerColumn = ChatMarkdown.listMarkerColumnWidth(
                isOrdered: orderedListIDs.contains(ownListID),
                maxOrdinal: maxOrdinalByListID[ownListID] ?? 1,
                bodyFont: bodyFont
            )
            return (baseIndent, baseIndent + markerColumn, ownListID)
        }
    }

    /// Horizontal column width reserved for a list marker plus trailing gap at
    /// `bodyFont`. Uses digit-stable `"8"` templates for ordered lists and `"☐"`
    /// for unordered lists so `10.`+, task checkboxes, and zoomed body sizes
    /// never overshoot the single left tab stop in TextKit 1.
    static func listMarkerColumnWidth(
        isOrdered: Bool,
        maxOrdinal: Int,
        bodyFont: PlatformFont
    ) -> CGFloat {
        let pointSize = bodyFont.pointSize
        let minColumn = ceil(pointSize * 1.22)
        let gap = listMarkerGap(for: pointSize)
        let sampleWidth: CGFloat
        if isOrdered {
            let clampedOrdinal = max(1, maxOrdinal)
            let digits = max(1, String(clampedOrdinal).count)
            let template = String(repeating: "8", count: digits) + "."
            let templateWidth = typographicWidth(of: template, font: bodyFont)
            let actualWidth = typographicWidth(of: "\(clampedOrdinal).", font: bodyFont)
            sampleWidth = max(templateWidth, actualWidth)
        } else {
            sampleWidth = typographicWidth(of: "☐", font: bodyFont)
        }
        return max(minColumn, ceil(sampleWidth + gap))
    }

    static func listMarkerGap(for pointSize: CGFloat) -> CGFloat {
        max(5, ceil(pointSize * 0.36))
    }

    static func typographicWidth(of text: String, font: PlatformFont) -> CGFloat {
        let attrs = [kCTFontAttributeName: font as CTFont] as CFDictionary
        guard let cfAttr = CFAttributedStringCreate(nil, text as CFString, attrs) else {
            return CGFloat(text.count) * font.pointSize * 0.65
        }
        let line = CTLineCreateWithAttributedString(cfAttr)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private static func applyBlockStyles(_ text: inout AttributedString, bodySize: CGFloat) {
        let bodyFont = PlatformFont.systemFont(ofSize: bodySize)
        // Forward pass: identify the first run of each listItem identity and the
        // widest ordinal in each ordered list so multi-paragraph list items only
        // receive a bullet/ordinal on their opening paragraph and 2+/3+ digit
        // markers align cleanly without overflowing their tab stop.
        var listMetrics = ListMetrics()
        for (intentBlock, intentRange) in text.runs[\.presentationIntent] {
            guard let intentBlock else { continue }
            listMetrics.record(intentBlock, range: intentRange)
        }

        var previousListID = 0

        for (intentBlock, intentRange) in text.runs[\.presentationIntent].reversed() {
            guard let intentBlock else { continue }

            var headerLevel: Int?
            var isUnordered = false
            var isOrdered = false
            var listOrdinal = 0
            var listID = 0
            var listItemID = 0
            var listDepth = 0
            var isCodeBlock = false
            var blockQuoteDepth = 0
            var isThematicBreak = false
            var tableColumn: Int?
            var isTableHeader = false

            for intent in intentBlock.components {
                switch intent.kind {
                case .header(let level):
                    headerLevel = level
                case .unorderedList:
                    if listDepth == 0 {
                        isUnordered = true
                        listID = intent.identity
                    }
                    listDepth += 1
                case .orderedList:
                    if listDepth == 0 {
                        isOrdered = true
                        listID = intent.identity
                    }
                    listDepth += 1
                case .listItem(let ordinal):
                    if listItemID == 0 {
                        listOrdinal = ordinal
                        listItemID = intent.identity
                    }
                case .codeBlock:
                    isCodeBlock = true
                case .blockQuote:
                    blockQuoteDepth += 1
                case .tableHeaderRow:
                    isTableHeader = true
                case .tableCell(let columnIndex):
                    tableColumn = columnIndex
                case .thematicBreak:
                    isThematicBreak = true
                case .paragraph, .table, .tableRow:
                    break
                @unknown default:
                    break
                }
            }

            let isBlockQuote = blockQuoteDepth > 0

            if tableColumn != nil {
                if isTableHeader {
                    applyHeadingFont(to: &text, in: intentRange, size: bodySize, weight: .semibold)
                }
                // Both native table renderers consume the same cell runs.
                // Keep one paragraph per cell, never pipe-separated prose.
                if intentRange.lowerBound != text.startIndex {
                    text.insert(AttributedString("\n"), at: intentRange.lowerBound)
                }
                previousListID = 0
                continue
            }

            let needsLeadingNewline = intentRange.lowerBound != text.startIndex
            let startOffset = text.characters.distance(from: text.startIndex, to: intentRange.lowerBound)

            if isThematicBreak {
                // Visual rule and spacing are applied on MainActor in ChatMarkdownDecorator.
            } else if isCodeBlock {
                text[intentRange].font = PlatformFont.monospacedSystemFont(
                    ofSize: bodySize * 0.90,
                    weight: .regular
                )
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = 12
                style.headIndent = 12
                style.tailIndent = -12
                style.paragraphSpacing = 8
                text[intentRange].paragraphStyle = style
            } else if let level = headerLevel {
                let size: CGFloat
                switch level {
                case 1: size = bodySize * 1.35
                case 2: size = bodySize * 1.22
                default: size = bodySize * 1.1
                }
                applyHeadingFont(to: &text, in: intentRange, size: size, weight: .semibold)
                var headingAttrs = AttributeContainer()
                #if canImport(UIKit)
                headingAttrs.uiKit.foregroundColor = ChatMarkdownPalette.inkHeading
                #else
                headingAttrs.appKit.foregroundColor = ChatMarkdownPalette.inkHeading
                #endif
                text[intentRange].mergeAttributes(headingAttrs)
                #if os(macOS)
                let headingStyle = MacRhythm.heading(level: level)
                if isBlockQuote {
                    let quoteHeading = (headingStyle.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    quoteHeading.firstLineHeadIndent = CGFloat(blockQuoteDepth) * 14
                    quoteHeading.headIndent = CGFloat(blockQuoteDepth) * 14
                    text[intentRange].paragraphStyle = quoteHeading
                } else {
                    text[intentRange].paragraphStyle = headingStyle
                }
                #endif
            } else if isUnordered || isOrdered {
                let depth = max(0, listDepth - 1)
                let extraIndent: CGFloat = isBlockQuote ? CGFloat(blockQuoteDepth) * 14 : 0
                let isFirstBlockOfItem = listMetrics.firstRangeByListItemID[listItemID]?.lowerBound == intentRange.lowerBound
                let fallbackBase = extraIndent + CGFloat(depth) * listMarkerColumnWidth(
                    isOrdered: false, maxOrdinal: 1, bodyFont: bodyFont
                )
                let fallbackContent = fallbackBase + listMarkerColumnWidth(
                    isOrdered: isOrdered, maxOrdinal: max(1, listOrdinal), bodyFont: bodyFont
                )
                let resolved = listMetrics.indents(
                    for: intentBlock,
                    extraIndent: extraIndent,
                    bodyFont: bodyFont
                )
                let listStyle = listParagraphStyle(
                    continuing: previousListID == listID,
                    baseIndent: resolved?.baseIndent ?? fallbackBase,
                    contentIndent: resolved?.contentIndent ?? fallbackContent,
                    continuationParagraph: !isFirstBlockOfItem
                )
                text[intentRange].paragraphStyle = listStyle
                if isBlockQuote {
                    var attrs = AttributeContainer()
                    #if canImport(UIKit)
                    attrs.uiKit.foregroundColor = ChatMarkdownPalette.inkSecondary
                    #else
                    attrs.appKit.foregroundColor = ChatMarkdownPalette.inkSecondary
                    #endif
                    text[intentRange].mergeAttributes(attrs)
                }

                if isFirstBlockOfItem {
                    let sliceString = String(text[intentRange].characters)
                    let prefixString: String
                    var removePrefixCount = 0
                    if isUnordered && sliceString.hasPrefix("[ ] ") {
                        prefixString = "☐\t"
                        removePrefixCount = 4
                    } else if isUnordered && (sliceString.hasPrefix("[x] ") || sliceString.hasPrefix("[X] ")) {
                        prefixString = "☑\t"
                        removePrefixCount = 4
                    } else if isUnordered {
                        prefixString = switch depth {
                        case 0: "•\t"
                        case 1: "◦\t"
                        default: "▪\t"
                        }
                    } else {
                        prefixString = "\(listOrdinal).\t"
                    }

                    // Build a clean prefix AttributedString so list bullets NEVER
                    // inherit inline code, links, or a preceding table cell's
                    // presentationIntent.
                    var prefixAttr = AttributedString(prefixString)
                    prefixAttr.font = PlatformFont.systemFont(ofSize: bodySize)
                    prefixAttr.paragraphStyle = listStyle
                    prefixAttr.presentationIntent = intentBlock
                    if isBlockQuote {
                        #if canImport(UIKit)
                        prefixAttr.uiKit.foregroundColor = ChatMarkdownPalette.inkSecondary
                        #else
                        prefixAttr.appKit.foregroundColor = ChatMarkdownPalette.inkSecondary
                        #endif
                    }

                    if removePrefixCount > 0 {
                        let prefixEnd = text.characters.index(intentRange.lowerBound, offsetBy: removePrefixCount)
                        text.replaceSubrange(intentRange.lowerBound..<prefixEnd, with: prefixAttr)
                    } else {
                        text.insert(prefixAttr, at: intentRange.lowerBound)
                    }
                }
            } else if isBlockQuote {
                var attrs = AttributeContainer()
                #if canImport(UIKit)
                attrs.uiKit.foregroundColor = ChatMarkdownPalette.inkSecondary
                #else
                attrs.appKit.foregroundColor = ChatMarkdownPalette.inkSecondary
                #endif
                text[intentRange].mergeAttributes(attrs)
                let style = NSMutableParagraphStyle()
                let indent = CGFloat(blockQuoteDepth) * 14
                style.firstLineHeadIndent = indent
                style.headIndent = indent
                #if os(macOS)
                style.lineSpacing = MacRhythm.lineSpacing
                style.paragraphSpacing = MacRhythm.paragraphSpacing
                #else
                style.lineSpacing = MobileRhythm.lineSpacing
                style.paragraphSpacing = MobileRhythm.paragraphSpacing
                #endif
                text[intentRange].paragraphStyle = style
            } else {
                #if os(macOS)
                text[intentRange].paragraphStyle = MacRhythm.paragraph(
                    String(text[intentRange].characters),
                    boldLead: isBoldOnly(text[intentRange])
                )
                #else
                text[intentRange].paragraphStyle = MobileRhythm.paragraph(
                    String(text[intentRange].characters),
                    boldLead: isBoldOnly(text[intentRange])
                )
                #endif
            }

            if needsLeadingNewline {
                // Insert separator BEFORE any inserted list prefix so the previous
                // block (e.g. a table cell) never absorbs the bullet.
                let sepIndex = text.characters.index(text.startIndex, offsetBy: startOffset)
                text.insert(AttributedString("\n"), at: sepIndex)
            }
            previousListID = listID
        }
    }

    private static func listParagraphStyle(
        continuing: Bool,
        baseIndent: CGFloat,
        contentIndent: CGFloat,
        continuationParagraph: Bool = false
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = continuationParagraph ? contentIndent : baseIndent
        style.tabStops = [NSTextTab(textAlignment: .left, location: contentIndent)]
        style.headIndent = contentIndent
        #if os(macOS)
        style.lineSpacing = MacRhythm.lineSpacing
        style.paragraphSpacing = continuing ? 2 : MacRhythm.paragraphSpacing
        #else
        style.lineSpacing = MobileRhythm.lineSpacing
        style.paragraphSpacing = continuing ? 2 : MobileRhythm.paragraphSpacing
        #endif
        return style
    }

    /// A paragraph written entirely in bold, used by agents as a heading.
    private static func isBoldOnly(_ block: AttributedSubstring) -> Bool {
        var sawBold = false
        for (intent, range) in block.runs[\.inlinePresentationIntent] {
            if intent?.contains(.stronglyEmphasized) == true {
                sawBold = true
            } else if !block[range].characters.allSatisfy(\.isWhitespace) {
                return false
            }
        }
        return sawBold
    }

    #if os(macOS)
    /// Mac reading rhythm (design: Visual guidance pass). Blocks separate
    /// visibly; a heading, a bold lead-in or a line ending in a colon stays
    /// close to what it introduces; list items stay tight inside a list.
    enum MacRhythm {
        static let lineSpacing: CGFloat = 4
        static let paragraphSpacing: CGFloat = 10
        static let introSpacing: CGFloat = 5

        static func heading(level: Int) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            style.paragraphSpacingBefore = level <= 2 ? 10 : 8
            style.paragraphSpacing = introSpacing
            return style
        }

        static func paragraph(_ text: String, boldLead: Bool) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            if boldLead {
                style.paragraphSpacingBefore = 8
                style.paragraphSpacing = introSpacing
            } else {
                let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last
                style.paragraphSpacing = last == ":" || last == "：" ? introSpacing : paragraphSpacing
            }
            return style
        }
    }
    #else
    enum MobileRhythm {
        static let lineSpacing: CGFloat = 2.5
        static let paragraphSpacing: CGFloat = 8
        static let introSpacing: CGFloat = 4

        static func paragraph(_ text: String, boldLead: Bool) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            if boldLead {
                style.paragraphSpacingBefore = 6
                style.paragraphSpacing = introSpacing
            } else {
                let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last
                style.paragraphSpacing = last == ":" || last == "：" ? introSpacing : paragraphSpacing
            }
            return style
        }
    }
    #endif

    private static func italicFont(size: CGFloat) -> PlatformFont? {
        let key = "i:\(size.bitPattern)" as NSString
        if let cached = derivedFontCache.object(forKey: key) {
            return cached
        }
        let base = PlatformFont.systemFont(ofSize: size)
        var traits = base.fontDescriptor.symbolicTraits
        #if canImport(UIKit)
        traits.insert(.traitItalic)
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else {
            return nil
        }
        let resolved = PlatformFont(descriptor: descriptor, size: size)
        #else
        traits.insert(.italic)
        guard let resolved = PlatformFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) else {
            return nil
        }
        #endif
        derivedFontCache.setObject(resolved, forKey: key)
        return resolved
    }

    private static func boldItalicFont(size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont? {
        let key = "bi:\(size.bitPattern):\(weight.rawValue.bitPattern)" as NSString
        if let cached = derivedFontCache.object(forKey: key) {
            return cached
        }
        #if canImport(UIKit)
        let base = PlatformFont.systemFont(ofSize: size)
        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.traitItalic)
        traits.insert(.traitBold)
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else {
            return nil
        }
        let resolved = PlatformFont(descriptor: descriptor, size: size)
        #else
        let base = PlatformFont.systemFont(ofSize: size, weight: weight)
        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.italic)
        traits.insert(.bold)
        guard let resolved = PlatformFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) else {
            return nil
        }
        #endif
        derivedFontCache.setObject(resolved, forKey: key)
        return resolved
    }

    /// Clickable hyperlink typography: no underline; distinguished from body
    /// prose via rounded medium/semibold font (and semibold monospaced for
    /// linked inline code) across both macOS and iOS.
    static func linkFont(
        size: CGFloat,
        isStrong: Bool = false,
        isItalic: Bool = false,
        isCode: Bool = false,
        strongWeight: PlatformFont.Weight = .semibold
    ) -> PlatformFont {
        if isCode {
            return PlatformFont.monospacedSystemFont(ofSize: size * 0.89, weight: .semibold)
        }
        let weight: PlatformFont.Weight = isStrong ? strongWeight : .medium
        let key = "l:\(size.bitPattern):\(weight.rawValue.bitPattern):\(isItalic ? 1 : 0)" as NSString
        if let cached = derivedFontCache.object(forKey: key) {
            return cached
        }
        let base = PlatformFont.systemFont(ofSize: size, weight: weight)
        #if canImport(UIKit)
        var descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        if isItalic {
            var traits = descriptor.symbolicTraits
            traits.insert(.traitItalic)
            if let italicDescriptor = descriptor.withSymbolicTraits(traits) {
                descriptor = italicDescriptor
            }
        }
        let resolved = PlatformFont(descriptor: descriptor, size: size)
        #else
        var descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        if isItalic {
            var traits = descriptor.symbolicTraits
            traits.insert(.italic)
            descriptor = descriptor.withSymbolicTraits(traits)
        }
        let resolved = PlatformFont(descriptor: descriptor, size: size) ?? base
        #endif
        derivedFontCache.setObject(resolved, forKey: key)
        return resolved
    }

    /// Applies the clickable hyperlink font to an already-built attributed
    /// range (such as auto-detected local path links) while preserving its
    /// existing size, monospaced/italic traits, and strong weight.
    static func applyLinkFont(to mutable: NSMutableAttributedString, in range: NSRange) {
        guard range.length > 0 else { return }
        mutable.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
            let existing = (value as? PlatformFont) ?? PlatformFont.systemFont(ofSize: referenceBodyPointSize)
            let traits = existing.fontDescriptor.symbolicTraits
            #if canImport(UIKit)
            let isMono = traits.contains(.traitMonoSpace)
            let isBold = traits.contains(.traitBold)
            let isItalic = traits.contains(.traitItalic)
            #else
            let isMono = traits.contains(.monoSpace)
            let isBold = traits.contains(.bold)
            let isItalic = traits.contains(.italic)
            #endif
            let styled = linkFont(
                size: isMono ? existing.pointSize / 0.89 : existing.pointSize,
                isStrong: isBold,
                isItalic: isItalic,
                isCode: isMono
            )
            mutable.addAttribute(.font, value: styled, range: subRange)
        }
    }
}
