import CryptoKit
import Foundation
import XCTest
@testable import Corral

/// Ported from NeatMark (`markdown-kit-swift`) conformance & torture suites,
/// plus CJK punctuation emphasis regression coverage for Corral's shared
/// Markdown pipeline (`MarkdownCJKNormalizer`, `MarkdownDocument`, `NotificationPreview`).
final class MarkdownConformanceAndTortureTests: XCTestCase {
    // MARK: - CJK + Punctuation Emphasis / Strong / Strikethrough Regressions

    func testScreenshotRegressionCJKParenthesizedBold() {
        let source = "靠**缩进（4 个空格）**划分代码"
        let parsed = parseFull(source)
        XCTAssertEqual(String(parsed.characters), "靠缩进（4 个空格）划分代码")
        XCTAssertFalse(String(parsed.characters).contains("**"))
        XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "缩进（4 个空格）", in: parsed))
        XCTAssertFalse(hasInlineIntent(.stronglyEmphasized, on: "靠", in: parsed))
        XCTAssertFalse(hasInlineIntent(.stronglyEmphasized, on: "划分代码", in: parsed))

        let doc = MarkdownDocument.parse(source)
        XCTAssertEqual(doc.blocks.count, 1)
        if case .paragraph(_, let text) = doc.blocks.first {
            XCTAssertEqual(String(text.characters), "靠缩进（4 个空格）划分代码")
            XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "缩进（4 个空格）", in: text))
        } else {
            XCTFail("Expected paragraph block, got \(doc.blocks)")
        }

        XCTAssertEqual(NotificationPreview.body(source, fallback: ""), "靠缩进（4 个空格）划分代码")
    }

    func testCJKPunctuationEmphasisStrongStrikethroughMatrix() {
        struct Case {
            let source: String
            let expectedPlain: String
            let styledNeedle: String
            let intent: InlinePresentationIntent
        }

        let cases: [Case] = [
            // Fullwidth & CJK punctuation at both or either side
            Case(source: "靠**缩进（4 个空格）**划分代码", expectedPlain: "靠缩进（4 个空格）划分代码", styledNeedle: "缩进（4 个空格）", intent: .stronglyEmphasized),
            Case(source: "这是**「重点」**内容", expectedPlain: "这是「重点」内容", styledNeedle: "「重点」", intent: .stronglyEmphasized),
            Case(source: "使用**《规范》**来检查", expectedPlain: "使用《规范》来检查", styledNeedle: "《规范》", intent: .stronglyEmphasized),
            Case(source: "前缀**“引用”**后缀", expectedPlain: "前缀“引用”后缀", styledNeedle: "“引用”", intent: .stronglyEmphasized),
            Case(source: "前缀**【标签】**后缀", expectedPlain: "前缀【标签】后缀", styledNeedle: "【标签】", intent: .stronglyEmphasized),
            Case(source: "**（开头括号）**后续文字", expectedPlain: "（开头括号）后续文字", styledNeedle: "（开头括号）", intent: .stronglyEmphasized),
            Case(source: "前置文字**（结尾括号）**", expectedPlain: "前置文字（结尾括号）", styledNeedle: "（结尾括号）", intent: .stronglyEmphasized),
            // ASCII punctuation & symbols next to CJK
            Case(source: "用**100%**性能", expectedPlain: "用100%性能", styledNeedle: "100%", intent: .stronglyEmphasized),
            Case(source: "支持**C++**语言", expectedPlain: "支持C++语言", styledNeedle: "C++", intent: .stronglyEmphasized),
            Case(source: "在**foo(bar)**后面", expectedPlain: "在foo(bar)后面", styledNeedle: "foo(bar)", intent: .stronglyEmphasized),
            Case(source: "A**（中文）**B", expectedPlain: "A（中文）B", styledNeedle: "（中文）", intent: .stronglyEmphasized),
            // Inline code inside bold without spaces
            Case(source: "点开**`Workflow`**试试看", expectedPlain: "点开Workflow试试看", styledNeedle: "Workflow", intent: [.stronglyEmphasized, .code]),
            // Emoji (Unicode So symbol) adjacent to CJK
            Case(source: "这是**✨重点**吗", expectedPlain: "这是✨重点吗", styledNeedle: "✨重点", intent: .stronglyEmphasized),
            Case(source: "这是**重点✨**吗", expectedPlain: "这是重点✨吗", styledNeedle: "重点✨", intent: .stronglyEmphasized),
            // Italic, bold+italic, strikethrough
            Case(source: "这是*斜体（说明）*文字", expectedPlain: "这是斜体（说明）文字", styledNeedle: "斜体（说明）", intent: .emphasized),
            Case(source: "这是***斜粗（说明）***文字", expectedPlain: "这是斜粗（说明）文字", styledNeedle: "斜粗（说明）", intent: [.stronglyEmphasized, .emphasized]),
            Case(source: "这是~~删除（说明）~~文字", expectedPlain: "这是删除（说明）文字", styledNeedle: "删除（说明）", intent: .strikethrough),
            Case(source: "这是~~「旧方案」~~新方案", expectedPlain: "这是「旧方案」新方案", styledNeedle: "「旧方案」", intent: .strikethrough),
            // Japanese & Korean
            Case(source: "これは**「テスト」**です", expectedPlain: "これは「テスト」です", styledNeedle: "「テスト」", intent: .stronglyEmphasized),
            Case(source: "이것은**(중요)**내용입니다", expectedPlain: "이것은(중요)내용입니다", styledNeedle: "(중요)", intent: .stronglyEmphasized),
        ]

        for item in cases {
            let parsed = parseFull(item.source)
            let plain = String(parsed.characters)
            XCTAssertEqual(plain, item.expectedPlain, "source: \(item.source)")
            XCTAssertTrue(
                hasInlineIntent(item.intent, on: item.styledNeedle, in: parsed),
                "expected \(item.intent) on \(item.styledNeedle) in \(item.source)"
            )
            XCTAssertFalse(plain.contains("\u{205F}"), "sentinel leaked in \(item.source)")
        }
    }

    func testCJKMultipleSpansAndBlocks() {
        let source = """
        ### 靠**缩进（4 个空格）**划分代码

        - 这是**（重点）**和**「次重点」**结束
        - 点开**`Workflow`**后看到**100%**进度

        | 规则 | 说明 |
        |---|---|
        | 缩进 | 靠**缩进（4 个空格）**划分代码 |
        """
        let doc = MarkdownDocument.parse(source)
        XCTAssertEqual(doc.blocks.count, 3)

        if case .heading(_, let level, let text) = doc.blocks[0] {
            XCTAssertEqual(level, 3)
            XCTAssertEqual(String(text.characters), "靠缩进（4 个空格）划分代码")
            XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "缩进（4 个空格）", in: text))
        } else {
            XCTFail("Expected heading block")
        }

        if case .list(_, let items) = doc.blocks[1] {
            XCTAssertEqual(items.count, 2)
            XCTAssertEqual(String(items[0].text.characters), "这是（重点）和「次重点」结束")
            XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "（重点）", in: items[0].text))
            XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "「次重点」", in: items[0].text))
            XCTAssertEqual(String(items[1].text.characters), "点开Workflow后看到100%进度")
            XCTAssertTrue(hasInlineIntent([.stronglyEmphasized, .code], on: "Workflow", in: items[1].text))
            XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "100%", in: items[1].text))
        } else {
            XCTFail("Expected list block")
        }

        if case .table(_, _, _, let rows) = doc.blocks[2] {
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(String(rows[0][1].characters), "靠缩进（4 个空格）划分代码")
            XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "缩进（4 个空格）", in: rows[0][1]))
        } else {
            XCTFail("Expected table block")
        }
    }

    func testCJKNormalizerPreservesCodeEscapesURLsAndPureASCII() {
        // Pure ASCII must bypass normalization completely (CommonMark §6.2 strict compliance).
        let ascii = "foo**(bar)**baz"
        let (preprocessedASCII, sentinelASCII) = MarkdownCJKNormalizer.preprocess(ascii)
        XCTAssertEqual(preprocessedASCII, ascii)
        XCTAssertNil(sentinelASCII)
        XCTAssertEqual(String(parseFull(ascii).characters), "foo**(bar)**baz")

        // Escaped asterisks stay literal.
        let escaped = #"靠\*\*缩进（4 个空格）\*\*划分代码"#
        let parsedEscaped = parseFull(escaped)
        XCTAssertEqual(String(parsedEscaped.characters), "靠**缩进（4 个空格）**划分代码")
        XCTAssertFalse(hasInlineIntent(.stronglyEmphasized, on: "缩进", in: parsedEscaped))

        // Inline code stays untouched.
        let inlineCode = "示例 `靠**缩进（4 个空格）**划分代码` 结束"
        let parsedInlineCode = parseFull(inlineCode)
        XCTAssertEqual(String(parsedInlineCode.characters), "示例 靠**缩进（4 个空格）**划分代码 结束")
        XCTAssertTrue(hasInlineIntent(.code, on: "靠**缩进（4 个空格）**划分代码", in: parsedInlineCode))

        // Fenced code blocks stay untouched.
        let fenced = """
        ```markdown
        靠**缩进（4 个空格）**划分代码
        ```
        """
        let doc = MarkdownDocument.parse(fenced)
        if case .codeBlock(_, _, let code, _) = doc.blocks.first {
            XCTAssertTrue(code.contains("靠**缩进（4 个空格）**划分代码"), code)
            XCTAssertFalse(code.contains("\u{205F}"))
        } else {
            XCTFail("Expected codeBlock")
        }

        // Link URLs stay untouched while link text is normalized.
        let link = "[靠**缩进（4 个空格）**划分代码](https://example.com/a**(b)**c)"
        let parsedLink = parseFull(link)
        XCTAssertEqual(String(parsedLink.characters), "靠缩进（4 个空格）划分代码")
        let links = parsedLink.runs.compactMap(\.link)
        XCTAssertEqual(links.first?.absoluteString, "https://example.com/a**(b)**c")

        // Unmatched delimiters stay literal with zero sentinel leak.
        let unmatched = "价格5*（含税）和（注）*文本"
        let parsedUnmatched = parseFull(unmatched)
        XCTAssertFalse(String(parsedUnmatched.characters).contains("\u{205F}"))

        // Existing U+205F in source is preserved (normalizer picks fallback sentinel).
        let with205F = "含\u{205F}靠**缩进（4 个空格）**划分代码"
        let parsed205F = parseFull(with205F)
        XCTAssertEqual(String(parsed205F.characters), "含\u{205F}靠缩进（4 个空格）划分代码")
        XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "缩进（4 个空格）", in: parsed205F))
    }

    // MARK: - LaTeX Math Scanner & Preprocessor Regressions (NeatMark-parity)

    func testScreenshotRegressionLatexInlineMath() {
        let source = #"""
        思考题批改：完全正确
        你的估算非常准：
        - **BF16**：$70\text{亿} \times 2\text{ B} \approx 14\text{ GB}$
        - **QLoRA 4-bit**：再除以 4 $\approx 3.5\text{ GB}$(加上量化缩放常数和保留 16-bit 的词表层，实际加载后约 **4.5–5 GB**)
        """#
        let parsed = parseFull(source)
        let mathPayloads = parsed.runs.compactMap(\.chatMathExpression)
        XCTAssertEqual(mathPayloads.count, 2)
        XCTAssertEqual(mathPayloads[0], ChatMathPayload(latex: #"70\text{亿} \times 2\text{ B} \approx 14\text{ GB}"#, isDisplay: false))
        XCTAssertEqual(mathPayloads[1], ChatMathPayload(latex: #"\approx 3.5\text{ GB}"#, isDisplay: false))
        XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "BF16", in: parsed))
        XCTAssertTrue(hasInlineIntent(.stronglyEmphasized, on: "QLoRA 4-bit", in: parsed))
    }

    func testLatexMathDisplayDelimitersCurrencyAndCodeProtection() {
        let display = #"""
        公式如下：

        $$
        E = mc^2 \label{eq:einstein}
        $$

        行内 \(a^2 + b^2 = c^2\) 与 \[\sum_{i=1}^n x_i\] 也要支持。
        """#
        let parsed = parseFull(display)
        let payloads = parsed.runs.compactMap(\.chatMathExpression)
        XCTAssertEqual(payloads.count, 3)
        XCTAssertTrue(payloads[0].isDisplay)
        XCTAssertEqual(payloads[0].latex, #"E = mc^2 \label{eq:einstein}"#)
        XCTAssertFalse(payloads[1].isDisplay)
        XCTAssertEqual(payloads[1].latex, "a^2 + b^2 = c^2")
        XCTAssertTrue(payloads[2].isDisplay)
        XCTAssertEqual(payloads[2].latex, #"\sum_{i=1}^n x_i"#)

        // Preprocessor normalizes align/label/spacing/inline nolimits cleanly.
        let normalizedAlign = ChatLatexPreprocessor.normalize(
            #"\begin{align} x &= 1 \, + \, 2 \tag{A} \label{eq:1} \end{align}"#,
            isDisplay: true
        )
        XCTAssertTrue(normalizedAlign.contains(#"\begin{aligned}"#))
        XCTAssertFalse(normalizedAlign.contains(#"\tag"#))
        XCTAssertFalse(normalizedAlign.contains(#"\label"#))
        XCTAssertFalse(normalizedAlign.contains(#"\,"#))

        let normalizedInlineSum = ChatLatexPreprocessor.normalize(#"\sum_{i=1}^n i"#, isDisplay: false)
        XCTAssertTrue(normalizedInlineSum.contains(#"\sum\nolimits_"#))

        // Currency and code spans must never be parsed as math.
        let nonMath = #"Costs $5 and $10 today; range $5-$10; escaped \$5; inline code `$a+b$`."#
        let parsedNonMath = parseFull(nonMath)
        XCTAssertTrue(parsedNonMath.runs.compactMap(\.chatMathExpression).isEmpty)
    }

    // MARK: - NeatMark Conformance Fixtures (CommonMark 0.31.2 + GFM 0.29)

    private struct ConformanceManifest: Decodable {
        struct Entry: Decodable {
            let path: String
            let sha256: String
            let exampleCount: Int
        }
        let fixtures: [Entry]
    }

    private struct ConformanceExample: Decodable {
        let markdown: String
        let section: String
        let example: Int
    }

    func testVendoredNeatMarkConformanceFixturesMatchManifest() throws {
        let dir = try fixturesDirectory()
        let manifestData = try Data(contentsOf: dir.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(ConformanceManifest.self, from: manifestData)
        XCTAssertEqual(manifest.fixtures.count, 2)

        for entry in manifest.fixtures {
            let fileURL = dir.appendingPathComponent(entry.path)
            let data = try Data(contentsOf: fileURL)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(digest, entry.sha256, "SHA-256 mismatch for \(entry.path)")
            let examples = try JSONDecoder().decode([ConformanceExample].self, from: data)
            XCTAssertEqual(examples.count, entry.exampleCount, "example count mismatch for \(entry.path)")
        }
    }

    func testEveryPublishedCommonMarkAndGFMExampleParsesCleanly() throws {
        let dir = try fixturesDirectory()
        var totalExamples = 0
        for file in ["commonmark-0.31.2.json", "gfm-0.29-gfm.json"] {
            let data = try Data(contentsOf: dir.appendingPathComponent(file))
            let examples = try JSONDecoder().decode([ConformanceExample].self, from: data)
            for ex in examples {
                totalExamples += 1
                let parsed = parseFull(ex.markdown)
                let doc = MarkdownDocument.parse(ex.markdown)
                XCTAssertFalse(doc.truncatedToSource, "\(file)#\(ex.example)")
                // Sentinel must never leak into parsed output.
                if !ex.markdown.contains("\u{205F}") {
                    XCTAssertFalse(String(parsed.characters).contains("\u{205F}"), "\(file)#\(ex.example)")
                }
                // Confirm non-empty Markdown parses without crashing or leaking sentinels.
                _ = doc.blocks.count
            }
        }
        XCTAssertGreaterThanOrEqual(totalExamples, 1300)
    }

    // MARK: - Ported NeatMark Torture Corpus

    func testNeatMarkTortureAtomsAndUnicodePayloads() {
        for atom in NeatMarkTortureCorpus.atoms {
            let doc = MarkdownDocument.parse(atom.source)
            XCTAssertFalse(doc.truncatedToSource, "atom \(atom.name) unexpectedly truncated")
            if atom.name != "table-empty", !atom.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                XCTAssertFalse(doc.blocks.isEmpty, "atom \(atom.name) produced zero blocks")
            }
            let preview = NotificationPreview.body(atom.source, fallback: "fallback")
            XCTAssertFalse(preview.isEmpty, "atom \(atom.name) produced empty preview")
        }

        let unicodeDocs = NeatMarkTortureCorpus.unicodeDocuments()
        XCTAssertGreaterThanOrEqual(unicodeDocs.count, 270)
        for item in unicodeDocs {
            let doc = MarkdownDocument.parse(item.source)
            XCTAssertFalse(doc.truncatedToSource, item.name)
            XCTAssertFalse(doc.blocks.isEmpty, "unicode doc \(item.name) produced zero blocks")
        }
    }

    func testNeatMarkComposedPunctuationAndPathologicalDocuments() {
        for item in NeatMarkTortureCorpus.composedDocuments(count: 160) {
            let doc = MarkdownDocument.parse(item.source)
            XCTAssertFalse(doc.truncatedToSource, item.name)
        }
        for item in NeatMarkTortureCorpus.punctuationDocuments(count: 120) {
            let doc = MarkdownDocument.parse(item.source)
            XCTAssertFalse(doc.truncatedToSource, item.name)
        }
        for item in NeatMarkTortureCorpus.pathologicalDocuments() {
            let doc = MarkdownDocument.parse(item.source)
            XCTAssertFalse(doc.truncatedToSource, item.name)
        }
    }

    // MARK: - Helpers

    private func parseFull(_ source: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible
        options.appliesSourcePositionAttributes = true
        return MarkdownCJKNormalizer.parse(source, options: options)
    }

    private func hasInlineIntent(
        _ expected: InlinePresentationIntent,
        on needle: String,
        in attributed: AttributedString
    ) -> Bool {
        var matching = ""
        for run in attributed.runs {
            if let intent = run.inlinePresentationIntent, intent.isSuperset(of: expected) {
                matching += String(attributed[run.range].characters)
                if matching.contains(needle) { return true }
            } else {
                matching = ""
            }
        }
        return false
    }

    private func fixturesDirectory() throws -> URL {
        if let bundled = Bundle(for: Self.self).url(forResource: "MarkdownConformance", withExtension: nil) {
            return bundled
        }
        let fromSource = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/MarkdownConformance", isDirectory: true)
        guard FileManager.default.fileExists(atPath: fromSource.path) else {
            throw XCTSkip("MarkdownConformance fixtures not found at \(fromSource.path)")
        }
        return fromSource
    }
}

// MARK: - Ported NeatMark Deterministic Torture Corpus

private enum NeatMarkTortureCorpus {
    struct Document: Sendable {
        let name: String
        let source: String
    }

    struct SplitMix64 {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ upper: Int) -> Int { upper > 0 ? Int(next() % UInt64(upper)) : 0 }
        mutating func percent(_ chance: Int) -> Bool { int(100) < chance }
        mutating func pick<T>(_ values: [T]) -> T { values[int(values.count)] }
    }

    enum Terminator: String, CaseIterable {
        case lf, crlf, cr
        var text: String {
            switch self {
            case .lf: "\n"
            case .crlf: "\r\n"
            case .cr: "\r"
            }
        }
        func applied(to text: String) -> String {
            let normalized = text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            return self == .lf ? normalized : normalized.replacingOccurrences(of: "\n", with: self.text)
        }
    }

    static let atoms: [Document] = [
        Document(name: "atx", source: "# H1\n## H2\n### H3\n#### H4\n##### H5\n###### H6\n"),
        Document(name: "atx-not-heading", source: "####### seven\n#nospace\n#\n"),
        Document(name: "setext", source: "Setext one\n==========\n\nSetext two\n----------\n"),
        Document(name: "setext-edge", source: "Foo\n---\nbar\n\n---\nFoo\n---\nBar\n---\nBaz\n"),
        Document(name: "heading-inline", source: "## **bold** `code` [link](u) <mark>hi</mark>\n"),
        Document(name: "quote", source: "> one\n> two\n\n> three\n"),
        Document(name: "quote-nested", source: "> > deep\n> > > deeper\n> shallow\n"),
        Document(name: "quote-lazy", source: "> lazy\ncontinuation line\n> back\n"),
        Document(name: "quote-heading-list", source: "> # Head\n>\n> - a\n> - b\n>\n> ```\n> code\n> ```\n"),
        Document(name: "alert-all", source: "> [!NOTE]\n> a\n\n> [!TIP]\n> b\n\n> [!IMPORTANT]\n> c\n\n> [!WARNING]\n> d\n\n> [!CAUTION]\n> e\n"),
        Document(name: "list-bullets", source: "- a\n- b\n- c\n"),
        Document(name: "list-mixed-markers", source: "* star\n+ plus\n- minus\n"),
        Document(name: "list-ordered", source: "1. one\n2. two\n3. three\n\n9. nine\n10. ten\n"),
        Document(name: "list-ordered-paren", source: "1) one\n2) two\n"),
        Document(name: "list-loose", source: "- a\n\n- b\n\n  second paragraph\n\n- c\n"),
        Document(name: "list-nested", source: "- level 1\n  - level 2\n    - level 3\n      - level 4\n        - level 5\n"),
        Document(name: "list-task", source: "- [ ] todo\n- [x] done\n- [X] also done\n- [] not a task\n"),
        Document(name: "list-with-fence", source: "- item\n\n  ```swift\n  let x = 1\n  ```\n\n- next\n"),
        Document(name: "list-with-table", source: "- item\n\n  | a | b |\n  | --- | --- |\n  | 1 | 2 |\n"),
        Document(name: "list-deep-mixed", source: "1. one\n   - bullet\n     1. nested ordered\n        > quote\n"),
        Document(name: "fence-backtick", source: "```swift\nlet x = 1\nprint(x)\n```\n"),
        Document(name: "fence-tilde", source: "~~~python\ndef f():\n    return 1\n~~~\n"),
        Document(name: "fence-longer", source: "````markdown\n```\ninner\n```\n````\n"),
        Document(name: "fence-unclosed", source: "```\nno end\n\nstill code\n"),
        Document(name: "code-indented", source: "    line one\n    line two\n\n    line three\n"),
        Document(name: "fence-with-markdown", source: "```\n# not a heading\n- not a list\n**not bold**\n| not | table |\n```\n"),
        Document(name: "table-basic", source: "| a | b |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |\n"),
        Document(name: "table-align", source: "| left | center | right | none |\n| :--- | :---: | ---: | --- |\n| a | b | c | d |\n"),
        Document(name: "table-escaped-pipe", source: "| a \\| b | c |\n| --- | --- |\n| `x \\| y` | z |\n"),
        Document(name: "table-code-pipe", source: "| a | b |\n| --- | --- |\n| `x | y` | z |\n"),
        Document(name: "table-ragged", source: "| a | b | c |\n| --- | --- |\n| 1 |\n| 2 | 3 | 4 | 5 |\n"),
        Document(name: "table-empty", source: "| | |\n| --- | --- |\n| | |\n"),
        Document(name: "table-single-column", source: "| a |\n| --- |\n| 1 |\n"),
        Document(name: "table-inline", source: "| **bold** | *em* | `code` | [l](u) |\n| --- | --- | --- | --- |\n| ~~s~~ | <mark>m</mark> | $x$ | ![i](p) |\n"),
        Document(name: "table-interrupt", source: "paragraph before\n| a | b |\n| --- | --- |\n| 1 | 2 |\n"),
        Document(name: "thematic", source: "---\n\n***\n\n___\n\n- - -\n"),
        Document(name: "html-div", source: "<div class=\"note\">\nraw **bold** text\n</div>\n"),
        Document(name: "math-block", source: "$$\nE = mc^2\n$$\n"),
        Document(name: "front-matter-yaml", source: "---\ntitle: Doc\ntags: [a, b]\n---\n\n# Body\n\nText.\n"),
        Document(name: "emphasis-star", source: "*em* **strong** ***both***\n"),
        Document(name: "emphasis-underscore", source: "_em_ __strong__ ___both___\n"),
        Document(name: "emphasis-nested", source: "**strong *inner* strong**\n"),
        Document(name: "emphasis-intraword", source: "a*b*c a_b_c foo**bar**baz\n"),
        Document(name: "emphasis-mismatch", source: "*a **b* c** d\n"),
        Document(name: "emphasis-cjk-punct", source: "靠**缩进（4 个空格）**划分代码，再用**「括号」**和**100%**验证。\n"),
        Document(name: "strike", source: "~~gone~~ and ~single~ and ~~~triple~~~\n"),
        Document(name: "code-span", source: "`a` ``b`c`` ```d``e``` ` unclosed\n"),
        Document(name: "links", source: "[text](https://example.com) [t](u \"title\") [t](<u v> 'single') [t](u (paren))\n"),
        Document(name: "link-nested", source: "[**bold** and `code`](https://example.com)\n"),
        Document(name: "autolink", source: "<https://example.com/a?b=c> <mail@example.com>\n"),
        Document(name: "image-inline", source: "before ![alt text](img.png \"t\") after\n"),
        Document(name: "image-standalone", source: "![alt text](img.png)\n"),
        Document(name: "escapes", source: "\\*not em\\* \\\\ \\` \\[ \\# \\& \\< \\a\n"),
        Document(name: "entities", source: "&amp; &#35; &#x1F600; &copy; &notanentity;\n"),
        Document(name: "hard-breaks", source: "line one  \nline two\\\nline three\n"),
        Document(name: "bom-start", source: "\u{FEFF}# Head\n\nbody\n"),
        Document(name: "nul-and-controls", source: "a\u{0}b\u{1}c\u{7}d\u{1B}e\tf\n"),
    ]

    static let unicodePayloads: [(name: String, text: String)] = [
        ("cjk", "中文测试，全角标点。漢字かなハングル、한국어"),
        ("emoji", "😀🚀👨‍👩‍👧‍👦🇨🇳🏳️‍🌈"),
        ("combining", "e\u{301}a\u{308}u\u{30A}n\u{303}"),
        ("rtl", "مرحبا بالعالم עברית שלום"),
        ("astral", "𐍈𐌰𐌹𐌻𐌰 𓂀 𠜎 𐐷"),
        ("math-symbols", "∑∫√∞≠≤𝒜𝓁𝓅𝒽𝒶"),
        ("invisible", "a\u{200D}b\u{FE0F}c\u{2060}d"),
        ("wide-space", "a\u{00A0}b\u{2007}c\u{3000}d"),
        ("cjk-punctuation", "「引用」『書名』—…•、。！？：；（）【】"),
    ]

    static func unicodeDocuments() -> [Document] {
        var docs: [Document] = []
        for payload in unicodePayloads {
            let text = payload.text
            let contexts: [(String, String)] = [
                ("paragraph", text + "\n\nsecond line " + text + "\n"),
                ("heading", "# " + text + "\n\n" + text + "\n"),
                ("list", "- " + text + "\n  - " + text + "\n"),
                ("task", "- [ ] " + text + "\n- [x] " + text + "\n"),
                ("quote", "> " + text + "\n> " + text + "\n"),
                ("table", "| " + text + " | b |\n| --- | --- |\n| " + text + " | " + text + " |\n"),
                ("code", "```\n" + text + "\n" + text + "\n```\n"),
                ("inline", "a " + text + " b **" + text + "** `" + text + "` [" + text + "](u)\n"),
                ("cjk-tight-bold", "前**" + text + "**后\n"),
                ("image-alt", "![" + text + "](" + text + ".png)\n"),
            ]
            for (ctx, source) in contexts {
                for term in Terminator.allCases {
                    docs.append(Document(name: "unicode-\(payload.name)-\(ctx)-\(term.rawValue)", source: term.applied(to: source)))
                }
            }
        }
        return docs
    }

    static func composedDocuments(seed: UInt64 = 0x4E65_6174_4D61_726B, count: Int) -> [Document] {
        var rng = SplitMix64(seed: seed)
        var docs: [Document] = []
        for index in 0..<count {
            let fragmentCount = 2 + rng.int(3)
            var parts: [String] = []
            for _ in 0..<fragmentCount {
                var fragment = rng.pick(atoms).source
                switch rng.int(5) {
                case 0: fragment = fragment.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
                case 1: fragment = "- " + fragment.replacingOccurrences(of: "\n", with: "\n  ")
                case 2: fragment = "````\n\(fragment)\n````\n"
                default: break
                }
                parts.append(fragment)
            }
            let source = parts.joined(separator: rng.pick(["\n", "\n\n", ""]))
            let term = rng.pick(Terminator.allCases)
            docs.append(Document(name: "composed-\(index)", source: term.applied(to: source)))
        }
        return docs
    }

    static func punctuationDocuments(seed: UInt64 = 0x5055_4E43_5455_4154, count: Int) -> [Document] {
        let tokens = [
            "#", "## ", "- ", "* ", "+ ", "1. ", "> ", "```", "~~~", "|", " | ",
            "---", "***", "___", "[", "]", "![", "(", ")", "`", "``", "**", "*", "_", "__",
            "~~", "（", "）", "「", "」", "\\", "\n", "\n\n", " ", "  ", "\t", "%", "=", ":", "!"
        ]
        var rng = SplitMix64(seed: seed)
        var docs: [Document] = []
        for index in 0..<count {
            let tokenCount = 8 + rng.int(64)
            var source = ""
            for _ in 0..<tokenCount {
                source += rng.percent(25) ? rng.pick(["word", "中文", "缩进", "😀", "a", "0"]) : rng.pick(tokens)
            }
            docs.append(Document(name: "punctuation-\(index)", source: source))
        }
        return docs
    }

    static func pathologicalDocuments() -> [Document] {
        [
            Document(name: "deep-quote-500", source: String(repeating: "> ", count: 500) + "x\n"),
            Document(name: "deep-brackets-1000", source: String(repeating: "[", count: 1000) + "x" + String(repeating: "]", count: 1000) + "\n"),
            Document(name: "repeated-cjk-bold-200", source: String(repeating: "靠**缩进（4 个空格）**", count: 200) + "完\n"),
            Document(name: "unmatched-stars-500", source: String(repeating: "中*（", count: 500) + "\n"),
        ]
    }
}
