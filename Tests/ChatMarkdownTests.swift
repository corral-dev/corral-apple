#if os(iOS)
import XCTest
import UIKit
@testable import Corral

@MainActor
final class ChatMarkdownTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ChatMarkdown.clearCacheForTests()
    }

    func testInlineMarkdownKeepsEmphasis() {
        let attributed = ChatMarkdown.attributed("hello **world**")
        let text = String(attributed.characters)
        XCTAssertTrue(text.contains("world"))
        XCTAssertFalse(text.contains("**"))
        XCTAssertTrue(
            nsString(attributed).hasSemiboldOrBoldFont(containing: "world"),
            "short messages should still render strong emphasis"
        )
    }

    func testBubbleTextDropsLeadingAndTrailingBlanks() {
        let structured = String(ChatMarkdown.attributed("\n\n  ### Title\n\n- one\n- two\n\n\n  ").characters)
        XCTAssertEqual(structured.first, "T")
        XCTAssertEqual(structured.last, "o")

        let plain = String(ChatMarkdown.attributed("  hello\n\nworld \n\n").characters)
        XCTAssertEqual(plain.first, "h")
        XCTAssertEqual(plain.last, "d")
        XCTAssertTrue(plain.contains("\n"), "inner line breaks stay")

        let long = String(repeating: "a", count: ChatMarkdown.maxInlineMarkdownUTF8Count + 1)
        XCTAssertEqual(String(ChatMarkdown.attributed("\n " + long + " \n").characters), long)
    }

    func testHeadingsListsAndTablesBecomeVisibleStructure() {
        let source = """
        ### 效果
        - 打开旧会话时：先显示上次看过的尾巴
        - 换网重连：不再整段冷启动拉历史

        | 端 | 版本 | 状态 |
        |---|---|---|
        | 开发机 | 0.24.177 | 已发布 |
        | the paired iPhone | 1.0.44 (45) | 已装 |
        """
        let attributed = ChatMarkdown.attributed(source)
        let text = String(attributed.characters)

        XCTAssertFalse(text.contains("###"), "heading markers must be consumed")
        XCTAssertFalse(text.contains("|---|"), "table rule markers must be consumed")
        XCTAssertTrue(text.contains("效果"))
        XCTAssertTrue(text.contains("•"), "unordered lists need visible bullets")
        XCTAssertTrue(text.contains("打开旧会话时"))
        XCTAssertTrue(text.contains("换网重连"))
        XCTAssertFalse(text.contains(" | "), "table cells must not become pipe-separated prose")
        let tables = MarkdownTableProjection.layouts(in: attributed)
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables.first?.alignments.count, 3)
        XCTAssertEqual(tables.first?.cells.count, 9)
        XCTAssertTrue(text.contains("开发机"))
        XCTAssertTrue(text.contains("0.24.177"))
        XCTAssertTrue(text.contains("the paired iPhone"))

        // Blocks must not collapse into one run-on line.
        let lines = text.split(whereSeparator: \.isNewline)
        XCTAssertGreaterThanOrEqual(
            lines.count,
            5,
            "headings, bullets, and table rows need line breaks: \(text)"
        )
    }

    func testMobileTableFallsBackToRowList() {
        let source = """
        | 名称 | 状态 | 备注 |
        |:---|:---:|:---|
        | Auth | 已完成 | 支持 JWT 与 OAuth2 |
        | Payment | 进行中 | 正在对接 Stripe |
        | | | |
        """
        let attributed = ChatMarkdown.attributed(source)
        let font = UIFont.systemFont(ofSize: 17)
        let text = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
        MobileMarkdownTable.apply(to: text, source: attributed, bodyFont: font, foreground: .label)
        let rendered = text.string
        XCTAssertTrue(rendered.contains("• Auth"), rendered)
        XCTAssertTrue(rendered.contains("  状态: 已完成"), rendered)
        XCTAssertTrue(rendered.contains("  备注: 支持 JWT 与 OAuth2"), rendered)
        XCTAssertTrue(rendered.contains("• Payment"), rendered)
        XCTAssertFalse(rendered.contains("|"), "table pipes must be gone: \(rendered)")
        XCTAssertFalse(rendered.contains("Auth  已完成"), "cells must become labeled lines: \(rendered)")
        XCTAssertEqual(rendered.components(separatedBy: "•").count - 1, 2, "empty rows are dropped: \(rendered)")
        XCTAssertEqual(rendered.components(separatedBy: "备注:").count - 1, 2, "empty cells are omitted: \(rendered)")
        var attachments = 0
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if value != nil { attachments += 1 }
        }
        XCTAssertEqual(attachments, 0, "the fallback is plain list text")
    }

    func testMarkdownImageKeepsItsReferenceRun() {
        let source = """
        before

        ![图片渲染检查](apple/Assets/Image.png)

        after
        """
        let attributed = ChatMarkdown.attributed(source)
        let images = attributed.runs.compactMap { run -> (URL, String)? in
            guard let url = run.imageURL else { return nil }
            return (url, String(attributed[run.range].characters))
        }
        XCTAssertEqual(images.count, 1, String(attributed.characters))
        XCTAssertEqual(images.first?.0.absoluteString, "apple/Assets/Image.png")
        XCTAssertEqual(images.first?.1.trimmingCharacters(in: .whitespacesAndNewlines), "图片渲染检查")
    }

    func testImageSeparatorsDoNotCreateExtraReferences() {
        let samples: [(String, Int)] = [
            ((1...5).map { "**Candidate \($0)**\n\n![Image \($0)](/tmp/candidate-\($0).png)\n\nAfter." }.joined(separator: "\n\n"), 5),
            ("Before\n\n![One](/tmp/repeated.png)\n\n![Two](/tmp/repeated.png)\n\nAfter", 2),
            ("Before\n\n![ ](/tmp/spaces.png)\n\nAfter", 1),
        ]
        for (source, expected) in samples {
            let text = ChatMarkdown.attributed(source)
            let images = text.runs.filter { $0.imageURL != nil }
            XCTAssertEqual(images.count, expected)
            XCTAssertTrue(images.allSatisfy { !String(text[$0.range].characters).contains("\n") })
        }
    }

    func testSingleColumnTableBecomesBulletList() {
        let source = """
        | 名称 |
        |---|
        | Auth |
        | Payment |
        """
        let attributed = ChatMarkdown.attributed(source)
        let font = UIFont.systemFont(ofSize: 17)
        let text = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
        MobileMarkdownTable.apply(to: text, source: attributed, bodyFont: font, foreground: .label)
        XCTAssertTrue(text.string.contains("• Auth"), text.string)
        XCTAssertTrue(text.string.contains("• Payment"), text.string)
        XCTAssertFalse(text.string.contains("|"), text.string)
    }

    func testOversizedTextSkipsMarkdownParser() {
        let oversized = String(repeating: "a", count: ChatMarkdown.maxInlineMarkdownUTF8Count + 1)
        let attributed = ChatMarkdown.attributed("**\(oversized)**")
        // Plain fallback keeps the literal asterisks instead of applying strong emphasis.
        XCTAssertTrue(String(attributed.characters).hasPrefix("**"))
        XCTAssertFalse(nsString(attributed).hasSemiboldOrBoldFont(containing: "aa"))
    }

    func testLongChineseMarkdownReplyAboveLegacy16KBCapRendersNormally() {
        let filler = String(
            repeating: "这一段用于模拟较长的中文技术设计与实现方案说明，包含架构分层与边界条件。\n\n",
            count: 260
        )
        let source = """
        \(filler)
        ## 四、分阶段实现计划

        | 阶段 | 交付内容 | 验收标准 |
        |---|---|---|
        | **Phase 1：建仓** | 核心契约与解析器 | 全部单元测试通过 |

        ```swift
        struct AgentConfig {}
        ```
        """
        XCTAssertGreaterThan(source.utf8.count, 24_000)
        let attributed = ChatMarkdown.attributed(source)
        let rendered = String(attributed.characters)
        XCTAssertFalse(rendered.contains("## "), "heading marker must be consumed")
        XCTAssertFalse(rendered.contains("|---|"), "table separator must be consumed")
        XCTAssertFalse(rendered.contains("```"), "code fence must be consumed")
        XCTAssertFalse(rendered.contains("**"), "bold marker must be consumed")
        XCTAssertTrue(nsString(attributed).hasSemiboldOrBoldFont(containing: "Phase 1"))
        XCTAssertGreaterThanOrEqual(MarkdownTableProjection.layouts(in: attributed).count, 1)
    }

    func testCacheReturnsSameContent() {
        let source = "link to `code` and **bold**"
        let first = ChatMarkdown.attributed(source)
        let second = ChatMarkdown.attributed(source)
        XCTAssertEqual(String(first.characters), String(second.characters))
    }

    func testStreamingMarkdownBypassesCacheAndStabilizesUnclosedFence() {
        let partial = "Demo:\n\n```python\nprint(1)"
        let stabilized = ChatMarkdown.stabilizeStreamingMarkdown(partial)
        XCTAssertTrue(stabilized.hasSuffix("\n```"), stabilized)
        XCTAssertEqual(ChatMarkdown.stabilizeStreamingMarkdown("```swift\nlet x = 1\n```\nDone."), "```swift\nlet x = 1\n```\nDone.")
        XCTAssertEqual(ChatMarkdown.stabilizeStreamingMarkdown("Inline ```code``` text"), "Inline ```code``` text")

        let rendered = ChatMarkdown.attributed(partial, cache: false, streaming: true)
        let text = String(rendered.characters)
        XCTAssertTrue(text.contains("print(1)"), text)
        XCTAssertFalse(text.contains("```"), "unclosed fence should be stabilized as a code block: \(text)")
    }

    func testNestedListsTaskCheckboxesAndThematicBreaks() {
        let source = """
        Intro

        ---

        - top
          - child
            - grandchild
        - [ ] todo item
        - [x] done item
        """
        let attributed = ChatMarkdown.attributed(source)
        let text = String(attributed.characters)
        XCTAssertTrue(text.contains("•\ttop"), text)
        XCTAssertTrue(text.contains("◦\tchild"), text)
        XCTAssertTrue(text.contains("▪\tgrandchild"), text)
        XCTAssertTrue(text.contains("☐\ttodo item"), text)
        XCTAssertTrue(text.contains("☑\tdone item"), text)
        XCTAssertFalse(text.contains("[ ] todo"), text)
        XCTAssertFalse(text.contains("[x] done"), text)

        let font = UIFont.systemFont(ofSize: 17)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        mutable.addAttribute(.font, value: font, range: NSRange(location: 0, length: mutable.length))
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: false)

        var sawRule = false
        mutable.enumerateAttribute(.chatThematicBreak, in: NSRange(location: 0, length: mutable.length)) { val, _, _ in
            if (val as? Bool) == true { sawRule = true }
        }
        XCTAssertTrue(sawRule, "thematic break should carry custom drawing attribute")
    }

    func testCodeCardHeaderSyntaxHighlightInlinePillsAndGFMAlert() {
        let source = """
        # Main Title

        Use `let x = 1` here.

        > [!WARNING]
        > Watch out for nil.

        ```swift
        // greeting
        func hello() -> String {
            return "hi"
        }
        ```
        """
        let attributed = ChatMarkdown.attributed(source)
        let font = UIFont.systemFont(ofSize: 17)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        mutable.addAttribute(.font, value: font, range: NSRange(location: 0, length: mutable.length))
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: false)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)

        let full = NSRange(location: 0, length: mutable.length)
        var sawInlineCode = false
        var sawHeadingRule = false
        var sawAlert: ChatAlertKind?
        var headerAttachment: ChatCodeHeaderAttachment?
        var sawSyntaxColor = false

        mutable.enumerateAttributes(in: full) { attrs, _, _ in
            if (attrs[.chatInlineCode] as? Bool) == true { sawInlineCode = true }
            if (attrs[.chatHeadingRule] as? Bool) == true { sawHeadingRule = true }
            if let q = attrs[.chatBlockQuote] as? ChatBlockQuoteDecoration, let kind = q.alertKind {
                sawAlert = kind
            }
            if let att = attrs[.attachment] as? ChatCodeHeaderAttachment {
                headerAttachment = att
            }
            if attrs[.chatCodeBlock] != nil, let color = attrs[.foregroundColor] as? UIColor,
               color == ChatMarkdownPalette.syntaxKeyword || color == ChatMarkdownPalette.syntaxComment {
                sawSyntaxColor = true
            }
        }

        XCTAssertTrue(sawInlineCode, "inline code must be tagged for styling")
        XCTAssertTrue(sawHeadingRule, "H1 must carry bottom hairline attribute")
        XCTAssertEqual(sawAlert, .warning, "GFM alert marker should classify warning")
        XCTAssertEqual(headerAttachment?.languageLabel, "swift")
        XCTAssertTrue(headerAttachment?.rawCode.contains("func hello()") == true)
        XCTAssertTrue(sawSyntaxColor, "Swift code block should receive syntax token colors")

        // Copying across the whole message strips the zero-copy header attachment cleanly.
        let plain = ChatDiagramAttachment.plainText(mutable, range: full)
        XCTAssertNotNil(plain)
        XCTAssertFalse(plain?.contains("swift\n") == true, "copy must never include header chrome: \(plain ?? "")")
        XCTAssertTrue(plain?.contains("func hello()") == true, "copy must preserve actual code")
    }

    func testTableFollowedByListAndInlineCodePrefixDoNotCorruptBoundaries() {
        let source = """
        | 端 | 状态 |
        |---|---|
        | **Mac** | 已验证 `1.0.5 (199)` 与 `ready local data=True fresh` |
        | **TUI (`cli/`)** | 无需改动。 |

        - **剩余验收边界**：真机 `the paired iPhone` 实测。
        - `PocketDesktopTest/check_ui.sh` (18/18)
          - `PocketDesktopTest/very_long_path_name_for_wrapping_check/check_ui.sh` (18/18)
        """
        let attributed = ChatMarkdown.attributed(source)
        let tables = MarkdownTableProjection.layouts(in: attributed)
        XCTAssertEqual(tables.count, 1)
        let fullStr = String(attributed.characters) as NSString
        if let lastCell = tables.first?.cells.last {
            let cellText = fullStr.substring(with: lastCell.range)
            XCTAssertFalse(cellText.contains("•"), "list bullet after table must never be swallowed into table cell: \(cellText)")
        }

        let font = UIFont.systemFont(ofSize: 15)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        mutable.addAttribute(.font, value: font, range: NSRange(location: 0, length: mutable.length))
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: false)

        let ns = mutable.string as NSString
        mutable.enumerateAttribute(.chatInlineCode, in: NSRange(location: 0, length: mutable.length)) { val, range, _ in
            guard (val as? Bool) == true else { return }
            let sub = ns.substring(with: range)
            XCTAssertFalse(sub.hasPrefix("•\t") || sub.hasPrefix("◦\t") || sub.hasPrefix("▪\t"),
                           "list bullet must never inherit .chatInlineCode: \(sub)")
        }

        // Verify wrapped inline code pill geometry never bleeds into headIndent or collides vertically.
        let storage = NSTextStorage(attributedString: mutable)
        let layout = ChatMarkdownLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 220, height: 10_000))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        storage.enumerateAttribute(.chatInlineCode, in: NSRange(location: 0, length: storage.length)) { val, range, _ in
            guard (val as? Bool) == true else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let pills = layout.inlineCodePillRects(forGlyphRange: glyphs, in: container)
            XCTAssertFalse(pills.isEmpty)
            for idx in 1..<pills.count {
                XCTAssertGreaterThanOrEqual(pills[idx].minY, pills[idx - 1].maxY - 0.1,
                                            "wrapped inline code pills must not overlap vertically")
            }
        }
    }

    func testCJKInInlineCodeBoldItalicMultiParagraphListsAndQuotedCodeBlocks() {
        let source = """
        ## Heading with `code` and *italic*

        点开 `✨ 构建 Corral 工作流能力` 和 ***bold italic*** 与 **`bold code`**。

        1. First paragraph.

           Continuation paragraph without second ordinal.

        > Quoted intro
        >
        > ```swift
        > // ✨ 中文注释
        > let x = 1
        > ```
        """
        let attributed = ChatMarkdown.attributed(source)
        let renderedText = String(attributed.characters)
        // Only one "1.\t" ordinal for the multi-paragraph list item.
        XCTAssertEqual(renderedText.components(separatedBy: "1.\t").count - 1, 1, renderedText)

        let font = UIFont.systemFont(ofSize: 15)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: false)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)

        let full = NSRange(location: 0, length: mutable.length)
        let ns = mutable.string as NSString

        // Bridged NSInlinePresentationIntent must be stripped so system font fallback renders CJK/Emoji.
        var foundIntent = false
        mutable.enumerateAttribute(NSAttributedString.Key("NSInlinePresentationIntent"), in: full) { val, _, _ in
            if val != nil { foundIntent = true }
        }
        XCTAssertFalse(foundIntent, "NSInlinePresentationIntent must be stripped after decoration")

        // Quoted code block must not overlap .chatBlockQuote with .chatCodeBlock.
        mutable.enumerateAttributes(in: full) { attrs, range, _ in
            XCTAssertFalse(attrs[.chatBlockQuote] != nil && attrs[.chatCodeBlock] != nil,
                           "blockquote and code block decorations must not overlap at \(ns.substring(with: range))")
        }

        // Bold + italic preserves italic trait.
        let biRange = ns.range(of: "bold italic")
        XCTAssertNotEqual(biRange.location, NSNotFound)
        if let biFont = mutable.attribute(.font, at: biRange.location, effectiveRange: nil) as? UIFont {
            XCTAssertTrue(biFont.fontDescriptor.symbolicTraits.contains(.traitItalic), "bold italic must retain italic")
        }
    }

    func testCodeFooterSpacerIsNonInteractiveAndDiffBackgroundRendersOverCard() {
        let footer: Any = ChatCodeFooterAttachment()
        XCTAssertTrue(footer is any ChatSourceAttachment)
        XCTAssertFalse(footer is any ChatTextAttachmentOpening,
                       "trailing footer spacer must never intercept tap/drag gestures")

        let source = """
        ```diff
        context line
        +added line
        ```
        """
        let attributed = ChatMarkdown.attributed(source)
        let font = UIFont.systemFont(ofSize: 15)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: false)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)

        let storage = NSTextStorage(attributedString: mutable)
        let layout = ChatMarkdownLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 320, height: 1000))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        let ns = storage.string as NSString
        let contextRange = ns.range(of: "context line")
        let diffRange = ns.range(of: "+added line")
        XCTAssertNotEqual(contextRange.location, NSNotFound)
        XCTAssertNotEqual(diffRange.location, NSNotFound)
        let contextGlyphs = layout.glyphRange(forCharacterRange: contextRange, actualCharacterRange: nil)
        let diffGlyphs = layout.glyphRange(forCharacterRange: diffRange, actualCharacterRange: nil)
        let contextRect = layout.boundingRect(forGlyphRange: contextGlyphs, in: container)
        let diffRect = layout.boundingRect(forGlyphRange: diffGlyphs, in: container)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: max(80, ceil(diffRect.maxY + 24))))
        let image = renderer.image { ctx in
            UIGraphicsPushContext(ctx.cgContext)
            let allGlyphs = layout.glyphRange(for: container)
            layout.drawBackground(forGlyphRange: allGlyphs, at: .zero)
            UIGraphicsPopContext()
        }
        guard let cgImage = image.cgImage,
              let data = cgImage.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else {
            XCTFail("failed to read rendered bitmap")
            return
        }
        let sx = CGFloat(cgImage.width) / image.size.width
        let sy = CGFloat(cgImage.height) / image.size.height
        let px = min(cgImage.width - 1, max(0, Int((diffRect.minX + 2) * sx)))
        let py = min(cgImage.height - 1, max(0, Int(diffRect.midY * sy)))
        let cardY = min(cgImage.height - 1, max(0, Int(contextRect.midY * sy)))
        let diffOffset = py * cgImage.bytesPerRow + px * 4
        let cardOffset = cardY * cgImage.bytesPerRow + px * 4
        let greenDelta = abs(Int(bytes[diffOffset + 1]) - Int(bytes[cardOffset + 1]))
        let redDelta = abs(Int(bytes[diffOffset]) - Int(bytes[cardOffset]))
        XCTAssertGreaterThan(max(greenDelta, redDelta), 2,
                             "diff background tint must remain visible above codeCardBackground")
    }

    func testClientMemoryPressureCoalescesSystemWarningBursts() {
        ClientMemoryPressure.resetSystemPressureCooldownForTests()
        var purges = 0
        let token = ClientMemoryPressure.addHandler { purges += 1 }
        defer { ClientMemoryPressure.removeHandler(token) }

        let t0 = ContinuousClock.now
        XCTAssertTrue(ClientMemoryPressure.handleSystemPressure(isCritical: false, now: t0))
        XCTAssertFalse(ClientMemoryPressure.handleSystemPressure(isCritical: false, now: t0 + .seconds(2)))
        XCTAssertTrue(ClientMemoryPressure.handleSystemPressure(isCritical: true, now: t0 + .seconds(3)))
        XCTAssertEqual(purges, 2)

        ClientMemoryPressure.purge()
        XCTAssertEqual(purges, 3, "explicit purge must remain unthrottled")
    }

    func testCJKPunctuationEmphasisStrongStrikethroughAndCode() {
        let samples: [(String, String, String)] = [
            ("靠**缩进（4 个空格）**划分代码", "靠缩进（4 个空格）划分代码", "缩进（4 个空格）"),
            ("这是**「重点」**内容", "这是「重点」内容", "「重点」"),
            ("使用**《规范》**来检查", "使用《规范》来检查", "《规范》"),
            ("用**100%**性能与**C++**语言", "用100%性能与C++语言", "100%"),
            ("点开**`Workflow`**试试看", "点开Workflow试试看", "Workflow"),
            ("这是**✨重点✨**吗", "这是✨重点✨吗", "✨重点✨"),
            ("这是***斜粗（说明）***文字", "这是斜粗（说明）文字", "斜粗（说明）"),
        ]
        for (source, expectedText, boldNeedle) in samples {
            let attributed = ChatMarkdown.attributed(source)
            let rendered = String(attributed.characters)
            XCTAssertEqual(rendered, expectedText, source)
            XCTAssertFalse(rendered.contains("**"), source)
            XCTAssertFalse(rendered.contains("\u{205F}"), source)
            XCTAssertTrue(
                nsString(attributed).hasSemiboldOrBoldFont(containing: boldNeedle),
                "expected bold/semibold on \(boldNeedle) in \(source)"
            )
        }

        let strike = ChatMarkdown.attributed("这是~~删除（说明）~~文字")
        XCTAssertEqual(String(strike.characters), "这是删除（说明）文字")
        XCTAssertFalse(String(strike.characters).contains("~~"))
        XCTAssertTrue(strike.runs.contains { $0.inlinePresentationIntent?.contains(.strikethrough) == true })
    }

    func testLatexMathRendersSwiftMathAttachmentsAndPreservesCopy() {
        let source = #"""
        - **BF16**：$70\text{亿} \times 2\text{ B} \approx 14\text{ GB}$
        - **QLoRA 4-bit**：再除以 4 $\approx 3.5\text{ GB}$(实际约 4.5–5 GB)

        $$
        E = mc^2
        $$
        """#
        let attributed = ChatMarkdown.attributed(source)
        let font = UIFont.systemFont(ofSize: 16)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        mutable.addAttribute(.font, value: font, range: NSRange(location: 0, length: mutable.length))
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: false)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)
        ChatMarkdownDecorator.replaceMathExpressions(in: mutable, bodyFont: font, foreground: .label)

        var mathAttachments: [ChatMathAttachment] = []
        mutable.enumerateAttribute(.attachment, in: NSRange(location: 0, length: mutable.length)) { val, _, _ in
            if let att = val as? ChatMathAttachment {
                mathAttachments.append(att)
            }
        }
        XCTAssertEqual(mathAttachments.count, 3, "expected 2 inline + 1 display SwiftMath attachments")
        for att in mathAttachments {
            XCTAssertNotNil(att.image)
            XCTAssertGreaterThan(att.bounds.width, 4)
            XCTAssertGreaterThan(att.bounds.height, 4)
        }
        XCTAssertEqual(mathAttachments[0].original, #"$70\text{亿} \times 2\text{ B} \approx 14\text{ GB}$"#)
        XCTAssertEqual(mathAttachments[1].original, #"$\approx 3.5\text{ GB}$"#)
        XCTAssertEqual(mathAttachments[2].original, "$$E = mc^2$$")
    }

    func testOrderedListMultiDigitAndZoomedMarkersStayOnOneLine() {
        let source = """
        10 种风格清单：

        1. **暖电钢和弦** (Rhodes Bloom · Neo-Soul / Lo-Fi Jazz)
        2. **古筝清露** (Koto Dew · 日系禅意)
        3. **拇指琴星火** (Kalimba Spark · 原声民谣)
        4. **合成波微光** (Synthwave Pulse · 80s 模拟复古)
        5. **巴萨吉他轻拨** (Bossa Pluck · Bossa Nova 爵士)
        6. **玻璃钢片琴** (Glass Celesta · 现代室内乐)
        7. **像素星币** (Chiptune Spark · 柔和 16-bit 游戏音)
        8. **手碟余韵** (Handpan Zen · 世界音乐手碟)
        9. **弦乐跳音** (Pizzicato Hop · 室内乐拨弦)
        10. **未来微钟** (Future Bell · 现代极简 FM 电子)

            续行段落必须与正文左对齐。

            - 子项一
            - [x] 子项任务

        > 10. 引用内双位数项

        100. 三位数起点项
        101. 三位数第二项
        """
        let attributed = ChatMarkdown.attributed(source)
        let reference = ChatMarkdown.referenceBodyPointSize

        for pointSize in [12.0, 14.0, 17.0, 24.0, 28.0] as [CGFloat] {
            let bodyFont = UIFont.systemFont(ofSize: pointSize)
            let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
            let full = NSRange(location: 0, length: mutable.length)
            mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
                if let existing = attrs[.font] as? UIFont {
                    let resized = UIFont(
                        descriptor: existing.fontDescriptor,
                        size: bodyFont.pointSize * (existing.pointSize / max(reference, 1))
                    )
                    mutable.addAttribute(.font, value: resized, range: range)
                } else {
                    mutable.addAttribute(.font, value: bodyFont, range: range)
                }
            }
            ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: bodyFont, isUser: false)

            for width in [260.0, 680.0] as [CGFloat] {
                let storage = NSTextStorage(attributedString: mutable)
                let layout = ChatMarkdownLayoutManager()
                let container = NSTextContainer(size: CGSize(width: width, height: 10_000))
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
                storage.addLayoutManager(layout)
                layout.ensureLayout(for: container)

                let ns = storage.string as NSString
                let glyphs = layout.glyphRange(for: container)
                var g = glyphs.location
                var bodyXByMarker: [String: CGFloat] = [:]
                var continuationX: CGFloat?
                var nestedMarkerX: CGFloat?
                var quotedItem10Found = false
                var item100Found = false

                while g < NSMaxRange(glyphs) {
                    var eff = NSRange()
                    _ = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: &eff)
                    let cr = layout.characterRange(forGlyphRange: eff, actualGlyphRange: nil)
                    let lineText = ns.substring(with: cr)
                    let trimmed = lineText.trimmingCharacters(in: .whitespacesAndNewlines)

                    XCTAssertNotEqual(
                        lineText, "\t",
                        "stray tab-only line at pt=\(pointSize) width=\(width)"
                    )
                    XCTAssertFalse(
                        trimmed == "1." || trimmed == "9." || trimmed == "10." || trimmed == "100." || trimmed == "101.",
                        "marker wrapped onto its own line (\(trimmed)) at pt=\(pointSize) width=\(width)"
                    )

                    let lineStartX = layout.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: container).minX
                    if let tabIdx = lineText.firstIndex(of: "\t") {
                        let marker = String(lineText[..<tabIdx])
                        let bodyStartOffset = lineText[..<tabIdx].utf16.count + 1
                        XCTAssertLessThan(
                            bodyStartOffset, cr.length,
                            "marker \(marker) missing body text on same line at pt=\(pointSize) width=\(width)"
                        )
                        let bodyGlyph = layout.glyphIndexForCharacter(at: cr.location + bodyStartOffset)
                        let bodyX = layout.boundingRect(forGlyphRange: NSRange(location: bodyGlyph, length: 1), in: container).minX
                        if marker == "1." || marker == "9." || (marker == "10." && lineText.contains("未来微钟")) {
                            bodyXByMarker[marker] = bodyX
                        }
                        if marker == "10." && lineText.contains("引用") {
                            quotedItem10Found = true
                            XCTAssertEqual(lineStartX, 14, accuracy: 1.0, "quoted list marker should respect quote rail")
                            XCTAssertGreaterThan(bodyX, lineStartX + 18, "quoted item 10 body must stay right of marker")
                        }
                        if marker == "◦" && lineText.contains("子项一") {
                            nestedMarkerX = lineStartX
                        }
                        if marker == "100." && lineText.contains("三位数") {
                            item100Found = true
                        }
                    } else if lineText.contains("续行段落") {
                        continuationX = lineStartX
                    }

                    g = NSMaxRange(eff)
                }

                guard let x1 = bodyXByMarker["1."],
                      let x9 = bodyXByMarker["9."],
                      let x10 = bodyXByMarker["10."] else {
                    XCTFail("missing rendered lines for 1./9./10. at pt=\(pointSize) width=\(width)")
                    continue
                }
                XCTAssertEqual(x1, x9, accuracy: 1.0, "items 1 and 9 must align at pt=\(pointSize)")
                XCTAssertEqual(x9, x10, accuracy: 1.0, "item 10 must align with items 1..9 at pt=\(pointSize)")
                if let contX = continuationX {
                    XCTAssertEqual(contX, x10, accuracy: 1.0, "continuation paragraph must align with item 10 body")
                } else {
                    XCTFail("missing continuation paragraph at pt=\(pointSize)")
                }
                if let childX = nestedMarkerX {
                    XCTAssertEqual(childX, x10, accuracy: 1.0, "nested list marker must align under item 10 body")
                } else {
                    XCTFail("missing nested list item at pt=\(pointSize)")
                }
                XCTAssertTrue(quotedItem10Found, "quoted 10. item must stay on one line at pt=\(pointSize)")
                XCTAssertTrue(item100Found, "3-digit 100. item must stay on one line at pt=\(pointSize)")
            }
        }
    }

    func testHTMLBreakTagsBecomeNewlinesInTablesAndProseButStayLiteralInCode() {
        let source = """
        | 阶段 | 改动项 | 成本与风险 |
        |---|---|---|
        | **P0** | 1. 替代 `sunset+25m` 硬编码<br>2. 引入 `RH` 吸湿增长<br/>3. 接入 `sctx.bortle` <BR /> 4. 云量分层 | 零费用 |

        正文第一行<br>正文第二行，代码里的 `<br>` 与转义 \\<br> 保持原样。

        ```html
        <div><br></div>
        ```
        """
        let attributed = ChatMarkdown.attributed(source)
        let plain = String(attributed.characters)

        XCTAssertTrue(plain.contains("硬编码\n2. 引入 RH 吸湿增长\n3. 接入 sctx.bortle\n4. 云量分层"), plain)
        XCTAssertTrue(plain.contains("正文第一行\n正文第二行"), plain)
        XCTAssertTrue(plain.contains("代码里的 <br>"), "inline code <br> must stay literal: \(plain)")
        XCTAssertTrue(plain.contains("转义 <br>"), "escaped \\<br> must stay literal: \(plain)")
        XCTAssertTrue(plain.contains("<div><br></div>"), "fenced code <br> must stay literal: \(plain)")

        let tables = MarkdownTableProjection.layouts(in: attributed)
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables.first?.cells.count, 6, "multi-line <br> cell must stay one table cell")

        // Mobile table fallback preserves line breaks and indents continuation lines.
        let font = UIFont.systemFont(ofSize: 17)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        mutable.addAttribute(.font, value: font, range: NSRange(location: 0, length: mutable.length))
        MobileMarkdownTable.apply(to: mutable, source: attributed, bodyFont: font, foreground: .label)
        let rendered = mutable.string
        XCTAssertFalse(rendered.contains("硬编码<br>"), rendered)
        XCTAssertTrue(rendered.contains("  改动项: 1. 替代 sunset+25m 硬编码\n2. 引入 RH 吸湿增长\n3. 接入 sctx.bortle\n4. 云量分层"), rendered)

        let contRange = (rendered as NSString).range(of: "2. 引入 RH 吸湿增长")
        XCTAssertNotEqual(contRange.location, NSNotFound)
        let contStyle = mutable.attribute(.paragraphStyle, at: contRange.location, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(contStyle?.firstLineHeadIndent ?? 0, font.pointSize * 1.1, accuracy: 0.5)
    }

    private func nsString(_ attributed: AttributedString) -> NSAttributedString {
        NSAttributedString(attributed)
    }
}

private extension NSAttributedString {
    func hasSemiboldOrBoldFont(containing needle: String) -> Bool {
        let full = NSRange(location: 0, length: length)
        guard full.length > 0 else { return false }
        var found = false
        enumerateAttributes(in: full, options: []) { attrs, range, stop in
            let slice = (string as NSString).substring(with: range)
            guard slice.contains(needle) else { return }
            guard let font = attrs[.font] as? UIFont else { return }
            let name = font.fontName.lowercased()
            if font.fontDescriptor.symbolicTraits.contains(.traitBold)
                || name.contains("semibold")
                || name.contains("bold")
                || name.contains("medium")
            {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}
#endif
