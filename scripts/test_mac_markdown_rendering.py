#!/usr/bin/env python3
"""Mac TextKit 1 Chat Markdown rendering invariant regression suite.

Verifies the production `ChatMarkdown` + `ChatMarkdownVisuals` + `MacMarkdownTable`
+ `MacPathLinks` pipeline across torture cases (and optionally full CommonMark/GFM
conformance JSON files via `--conformance <path> ...`):
- Zero invisible/dropped glyphs (CJK, emoji, symbols inside inline code & code blocks)
- Zero list bullets swallowed into preceding tables or inheriting inline-code styling
- Exact per-line inline-code pill geometry (no headIndent bleed, no right-margin
  stretch, no non-code text overlap, no vertical collision across lineSpacing)
- Bold+italic, bold+code, heading inline code, multi-paragraph list items,
  and non-overlapping blockquote + code block decorations
- Real CoreGraphics Light + Dark draw pass with zero exceptions
"""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    "Shared/UI/Design/InterfaceScale.swift",
    "Shared/UI/Design/Space.swift",
    "Shared/UI/Platform/PlatformSupport.swift",
    "Shared/UI/Platform/MacSessionContextMenu.swift",
    "Shared/Core/Conversation/ChatDiagramBlock.swift",
    "Shared/Core/Conversation/MarkdownCJKNormalizer.swift",
    "Shared/Core/Conversation/MarkdownMathScanner.swift",
    "Shared/UI/Chat/ChatMarkdown.swift",
    "Shared/UI/Chat/ChatMarkdownVisuals.swift",
    "Shared/UI/Chat/ChatMathRenderer.swift",
    "Shared/UI/Chat/MacMarkdownTable.swift",
    "Shared/UI/Chat/MacPathLinks.swift",
    "Shared/UI/Chat/MacConversationTextDocument.swift",
]

DRIVER = r'''
import AppKit
import Foundation

struct ConformanceExample: Decodable {
    let markdown: String
    let section: String
    let example: Int
}

@main
struct MacMarkdownRenderingProbe {
    static let tortureCases: [(String, String, Bool)] = [
        ("cjk-punctuation-emphasis-regression", """
        靠**缩进（4 个空格）**划分代码。这是**「重点」**内容、**《规范》**、**100%**、**C++**、**`Workflow`**、**✨亮点✨**、*斜体（注）*、***斜粗（注）*** 与 ~~删除（注）~~文字。
        """, false),
        ("cjk-emoji-inline-code-and-bold", """
        3. 我刚抓了你桌面上正在跑的真 `/Applications/Corral.app` 截图确认：**左侧 Pinned 第一条 `✨ 构建 Corral 工作流能力` 的 `Corral` 左边已经实时亮出了工作流小图标**。底栏看到 **`Workflow` 按钮**，再点 **`Back to Chat`**。

        点开 `✨ 构建 Corral 工作流能力` 底栏的 **`Workflow`** 试试看。
        """, false),
        ("nested-bullets-wrapped-inline-code", """
        - `PocketDesktopTest/check_ui.sh` (18/18 通过)
          - `PocketDesktopTest/very_long_path_name_for_wrapping_check/check_ui.sh` (18/18)
          - `iPhone Duo` 模拟器里的 `构建与验收脚本` 验证
            - 第三层 `deep_nested_token_that_wraps_across_two_lines_cleanly` 测试
        """, false),
        ("table-followed-by-list-and-wrapped-code-cells", """
        | 端 | 状态与实证 |
        |---|---|
        | **Mac** | **已修并安装验证**：Release `1.0.5 (199)` 安装到 `/Applications/Corral.app`（`codesign --verify --deep --strict` 通过，`client_diag` 返回 `ready local data=True fresh`）。 |
        | **iPhone** | 通过 `Shared/` 与 `ios-deliver`（`job_id 6200acf17ea994559c63156d`）直装到 `the paired iPhone`（`installation: verified`）。 |
        | **TUI (`cli/`)** | Python `rich` + `markdown-it-py`，本次无需改动。 |

        - **剩余验收边界**：真机 `the paired iPhone` 上启动实测。
        """, false),
        ("welcome-doc-full-constructs", """
        # NeatMark

        ## Why native (`TextKit` + *CoreText*)

        - **First draft.** Put the idea on the page.
        - **A second language.** 用自己的语言写清楚。
        - [x] Native rendering with exact copy preservation
        - [ ] Click any `Copy` button

        Write `inline code`, **strong**, *italic*, ***bold italic***, **`bold code`**, ~~struck text~~, and [links](https://example.com).

        ```swift
        // ✨ 中文注释 + Emoji 语法高亮
        struct Document {
            var title: String = "你好世界"
            var count: Int = 42
        }
        ```

        > [!TIP]
        > Click into any code card header to copy raw code cleanly.

        > A writing tool should disappear while you work.
        >
        > - Quoted list item one with `code`
        > - Quoted list item two
        >
        > ```swift
        > let insideQuote = 1
        > ```

        | `Capability` | Native Engine | Web Shell |
        | :--- | :---: | ---: |
        | Text engine | AppKit TextKit 1 | DOM + layout |
        | Typography | SF Pro + PingFang | Bundled fonts |

        1. First item with continuation paragraph.

           Continuation paragraph without a second ordinal.

           ```diff
           @@ -1,2 +1,2 @@
           -oldLine("移除")
           +newLine("新增 ✨")
           ```

        2. Second ordered item.

        ---

        > [!WARNING]
        > All 5 GFM alert kinds stay crisp.
        """, false),
        ("user-bubble-code-and-cjk", """
        帮我看下 `✨ 构建脚本`：

        ```sh
        ls -la /Applications/Corral.app
        ```
        """, true),
        ("standalone-code-card-boundaries", """
        ```python
        # 顶部与底部代码块边界测试
        def greet(name: str) -> str:
            return f"你好, {name}!"
        ```
        """, false),
    ]

    static func main() throws {
        var cases = tortureCases
        var args = Array(CommandLine.arguments.dropFirst())
        while let flag = args.first {
            args.removeFirst()
            if flag == "--conformance", let path = args.first {
                args.removeFirst()
                let examples = try JSONDecoder().decode(
                    [ConformanceExample].self,
                    from: Data(contentsOf: URL(fileURLWithPath: path))
                )
                let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                for ex in examples {
                    cases.append(("\(stem)#\(ex.example)[\(ex.section)]", ex.markdown, false))
                }
            }
        }

        var failures: [String] = []
        let widths: [CGFloat] = [240, 460]
        let font = NSFont.systemFont(ofSize: 15)

        for (label, md, isUser) in cases {
            let trimmed = md.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.utf8.count <= ChatMarkdown.maxInlineMarkdownUTF8Count else { continue }

            let attr = ChatMarkdown.attributed(md)
            let mutable = convert(attr, font: font, isUser: isUser)
            let ns = mutable.string as NSString

            // 1. Structural & attribute checks
            mutable.enumerateAttributes(in: NSRange(location: 0, length: mutable.length), options: []) { attrs, range, _ in
                let sub = ns.substring(with: range)
                if let ps = attrs[.paragraphStyle] as? NSParagraphStyle, !ps.textBlocks.isEmpty {
                    if sub.contains("•\t") || sub.contains("◦\t") || sub.contains("▪\t") || sub.contains("☐\t") || sub.contains("☑\t") {
                        failures.append("\(label): bullet swallowed into table cell: \(sub.debugDescription)")
                    }
                }
                if (attrs[.chatInlineCode] as? Bool) == true {
                    if sub.hasPrefix("•\t") || sub.hasPrefix("◦\t") || sub.hasPrefix("▪\t") || sub.hasPrefix("☐\t") || sub.hasPrefix("☑\t") {
                        failures.append("\(label): bullet marked as inline code: \(sub.debugDescription)")
                    }
                }
                if attrs[.chatBlockQuote] != nil && attrs[.chatCodeBlock] != nil {
                    failures.append("\(label): blockquote and codeBlock overlapped")
                }
            }

            // 2. Bold + italic preservation
            for run in attr.runs {
                if let inline = run.inlinePresentationIntent,
                   inline.contains(.stronglyEmphasized),
                   inline.contains(.emphasized) {
                    let sliceText = String(attr[run.range].characters)
                    let hasASCII = sliceText.unicodeScalars.contains { ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") }
                    let r = NSRange(run.range, in: attr)
                    if hasASCII, NSMaxRange(r) <= mutable.length,
                       let f = mutable.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont,
                       !f.fontDescriptor.symbolicTraits.contains(.italic) {
                        failures.append("\(label): bold+italic lost italic on \(String(attr[run.range].characters).debugDescription)")
                    }
                }
            }

            // 2b. CJK punctuation emphasis must never leave raw ** or ~~ markers
            if label == "cjk-punctuation-emphasis-regression" {
                let plain = String(attr.characters)
                if plain.contains("**") || plain.contains("~~") || plain.contains("\u{205F}") {
                    failures.append("\(label): raw emphasis marker or sentinel leaked: \(plain)")
                }
                let needle = ns.range(of: "缩进（4 个空格）")
                if needle.location == NSNotFound {
                    failures.append("\(label): missing rendered text 缩进（4 个空格）")
                } else if let f = mutable.attribute(.font, at: needle.location, effectiveRange: nil) as? NSFont {
                    let traits = f.fontDescriptor.symbolicTraits
                    let name = f.fontName.lowercased()
                    if !traits.contains(.bold) && !name.contains("semibold") && !name.contains("bold") && !name.contains("medium") {
                        failures.append("\(label): 缩进（4 个空格） lost bold/semibold font (\(f.fontName))")
                    }
                }
            }

            // 3. Layout, glyph fallback, pill geometry & CGContext draw
            let engine = MacSingleTextEngine()
            engine.setText(mutable, font: font)
            for width in widths {
                let sz = engine.size(forProposalWidth: width, font: font, hugWidth: isUser)
                if sz.height.isNaN || sz.height.isInfinite || sz.height <= 0 {
                    failures.append("\(label)@\(Int(width)): invalid height \(sz.height)")
                }
                guard let layout = engine.layout as? ChatMarkdownLayoutManager else { continue }
                let storage = engine.storage
                let textNS = storage.string as NSString

                // 3a. No dropped visible glyphs (ignoring valid PingFang —— ligature second half)
                let glyphCount = layout.numberOfGlyphs
                for gi in 0..<glyphCount {
                    guard layout.cgGlyph(at: gi) == 0 else { continue }
                    let prop = layout.propertyForGlyph(at: gi)
                    if prop.contains(.controlCharacter) { continue }
                    let ci = layout.characterIndexForGlyph(at: gi)
                    guard ci < textNS.length else { continue }
                    let u = textNS.character(at: ci)
                    if u == 0x0A || u == 0x0D || u == 0x09 || u == 0x20 || u == 0x00A0
                        || u == 0xFFFC || u == 0x2E3B || u == 0xFE0F || u == 0xFE0E
                        || u == 0x200D || u == 0x200B || (u >= 0xDC00 && u <= 0xDFFF) {
                        continue
                    }
                    // PingFang merges consecutive U+2014 "——" into a single 2-em ligature glyph.
                    if u == 0x2014 && ci > 0 && textNS.character(at: ci - 1) == 0x2014 { continue }
                    failures.append("\(label)@\(Int(width)): dropped glyph U+\(String(format: "%04X", u)) at \(ci)")
                    break
                }

                // 3b. Pill geometry invariants
                storage.enumerateAttribute(.chatInlineCode, in: NSRange(location: 0, length: storage.length), options: []) { val, range, _ in
                    guard (val as? Bool) == true, range.length > 0 else { return }
                    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    let pills = layout.inlineCodePillRects(forGlyphRange: glyphs, in: engine.container)
                    for idx in 1..<pills.count where pills[idx].minY < pills[idx - 1].maxY - 0.1 {
                        failures.append("\(label)@\(Int(width)): inline pill vertical collision")
                    }
                    var lineIdx = 0
                    layout.enumerateLineFragments(forGlyphRange: glyphs) { lr, ur, _, fg, _ in
                        let sub = NSIntersectionRange(fg, glyphs)
                        guard sub.length > 0, lineIdx < pills.count else { return }
                        let pill = pills[lineIdx]
                        lineIdx += 1
                        if pill.maxX > ur.maxX + 6 {
                            failures.append("\(label)@\(Int(width)): inline pill stretched past usedRect.maxX")
                        }
                        let ch = layout.characterIndexForGlyph(at: sub.location)
                        if ch < storage.length,
                           let ps = storage.attribute(.paragraphStyle, at: ch, effectiveRange: nil) as? NSParagraphStyle,
                           ps.textBlocks.isEmpty, ps.headIndent > 4 {
                            let para = textNS.paragraphRange(for: NSRange(location: ch, length: 0))
                            if ch > para.location && pill.minX < ps.headIndent - 3.5 {
                                failures.append("\(label)@\(Int(width)): inline pill bled into headIndent")
                            }
                        }
                        let firstGlyphX = lr.minX + layout.location(forGlyphAt: sub.location).x
                        if pill.minX < firstGlyphX - 6 {
                            failures.append("\(label)@\(Int(width)): inline pill covered preceding non-code text")
                        }
                    }
                }
            }

            // 3c. Exercise real Light + Dark CGContext draw on torture cases
            if !label.contains("#") {
                for dark in [false, true] {
                    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
                    let sz = engine.size(forProposalWidth: 460, font: font, hugWidth: isUser)
                    let w = max(64, Int(ceil(sz.width)) + 16)
                    let h = max(32, min(4000, Int(ceil(sz.height)) + 16))
                    guard let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
                    let flipped = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = flipped
                    ctx.cgContext.translateBy(x: 0, y: CGFloat(h))
                    ctx.cgContext.scaleBy(x: 1, y: -1)
                    appearance.performAsCurrentDrawingAppearance {
                        let gr = engine.layout.glyphRange(for: engine.container)
                        engine.layout.drawBackground(forGlyphRange: gr, at: NSPoint(x: 8, y: 8))
                        engine.layout.drawGlyphs(forGlyphRange: gr, at: NSPoint(x: 8, y: 8))
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }

        // 3d. Code-block selection highlight & diff background pixel checks (Light + Dark)
        verifyCodeBlockSelectionPixels(failures: &failures)

        if !failures.isEmpty {
            fputs("FAILED \(failures.count) assertions across \(cases.count) cases:\n", stderr)
            for f in failures.prefix(20) { fputs("  - \(f)\n", stderr) }
            exit(1)
        }
        print("PASS: \(cases.count) Markdown rendering cases verified (0 dropped glyphs, 0 pill defects, 0 boundary defects).")
    }

    static func convert(_ attributed: AttributedString, font: NSFont, isUser: Bool) -> NSMutableAttributedString {
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        let full = NSRange(location: 0, length: mutable.length)
        guard full.length > 0 else { return mutable }
        let reference = ChatMarkdown.referenceBodyPointSize
        mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            if let existing = attrs[.font] as? NSFont {
                let size = font.pointSize * (existing.pointSize / max(reference, 1))
                let resolved = NSFont(descriptor: existing.fontDescriptor, size: size) ?? font
                mutable.addAttribute(.font, value: resolved, range: range)
            } else {
                mutable.addAttribute(.font, value: font, range: range)
            }
            if attrs[.foregroundColor] == nil {
                mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            }
        }
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: isUser)
        MacMarkdownTable.apply(to: mutable, source: attributed, bodyFont: font)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)
        MacPathLinks.apply(to: mutable, workingDirectory: nil)
        return mutable
    }

    static func verifyCodeBlockSelectionPixels(failures: inout [String]) {
        let font = NSFont.systemFont(ofSize: 15)
        let diffSource = """
        Intro line

        ```swift
        let alphaToken = 12345
        let betaToken = 67890
        ```

        ```diff
        +added diff line
        -removed diff line
        ```
        """
        for (isUser, dark) in [(false, false), (false, true), (true, false), (true, true)] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 480),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            defer { window.close() }

            let doc = MacConversationTextDocument()
            let owner = NSObject()
            let style = MacConversationTextDocument.Style(
                font: font, foreground: .labelColor, userForeground: .white
            )
            doc.update(identity: ObjectIdentifier(owner), sources: [
                .init(id: 1, text: diffSource, isUser: isUser),
            ], style: style) { src in
                convert(ChatMarkdown.attributed(src.text), font: style.font, isUser: src.isUser)
            }
            guard let sz = doc.size(for: 1, proposalWidth: 440, font: font, hugWidth: isUser),
                  let tv = doc.textView(for: 1) as? MacDirectMessageTextView,
                  let storage = doc.storage(for: 1),
                  let layout = doc.layout(for: 1),
                  let container = doc.container(for: 1) else {
                failures.append("code-selection: missing text stack")
                continue
            }
            let mount = MacMessageTextMount(frame: NSRect(x: 0, y: 0, width: max(120, sz.width), height: sz.height))
            window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 480))
            window.contentView?.addSubview(mount)
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.isVerticallyResizable = false
            tv.isHorizontallyResizable = false
            mount.attach(tv)
            mount.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: container)

            func samplePixel(_ charRange: NSRange, selectRange: NSRange) -> (CGFloat, CGFloat, CGFloat)? {
                tv.setSelectedRange(selectRange)
                guard let rep = tv.bitmapImageRepForCachingDisplay(in: tv.bounds) else { return nil }
                appearance.performAsCurrentDrawingAppearance {
                    tv.cacheDisplay(in: tv.bounds, to: rep)
                }
                let gr = layout.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
                let rect = layout.boundingRect(forGlyphRange: gr, in: container)
                let sx = CGFloat(rep.pixelsWide) / max(tv.bounds.width, 1)
                let sy = CGFloat(rep.pixelsHigh) / max(tv.bounds.height, 1)
                let px = Int(rect.minX * sx + 2 * sx)
                let py = Int(rect.minY * sy + 1 * sy)
                guard px >= 0, py >= 0, px < rep.pixelsWide, py < rep.pixelsHigh,
                      let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return nil }
                return (color.redComponent, color.greenComponent, color.blueComponent)
            }

            let ns = storage.string as NSString
            let codeNeedle = ns.range(of: "alphaToken = 12345")
            let diffNeedle = ns.range(of: "+added diff line")
            let label = "user=\(isUser),dark=\(dark)"
            if let unsel = samplePixel(codeNeedle, selectRange: NSRange(location: 0, length: 0)),
               let sel = samplePixel(codeNeedle, selectRange: codeNeedle) {
                let delta = max(abs(unsel.0 - sel.0), abs(unsel.1 - sel.1), abs(unsel.2 - sel.2))
                if delta < 0.03 {
                    failures.append("code-selection(\(label)): selection highlight invisible over codeCardBackground (delta=\(delta))")
                }
            } else {
                failures.append("code-selection(\(label)): failed bitmap pixel readback")
            }

            if !isUser,
               let unselCode = samplePixel(codeNeedle, selectRange: NSRange(location: 0, length: 0)),
               let unselDiff = samplePixel(diffNeedle, selectRange: NSRange(location: 0, length: 0)) {
                let diffTint = max(abs(unselCode.0 - unselDiff.0), abs(unselCode.1 - unselDiff.1), abs(unselCode.2 - unselDiff.2))
                if diffTint < 0.015 {
                    failures.append("code-selection(\(label)): diff line background wash erased by codeCardBackground (delta=\(diffTint))")
                }
            }

            // Copy across full message strips zero-copy headers & footers cleanly.
            let plain = MacDirectMessageTextView.plainStringReplacingAttachments(
                in: storage, range: NSRange(location: 0, length: storage.length)
            )
            if plain == nil || plain?.contains("Copy") == true || !(plain?.contains("alphaToken") == true) {
                failures.append("code-selection(\(label)): copy leaked chrome or lost code: \(plain ?? "nil")")
            }
        }
    }
}
'''

with tempfile.TemporaryDirectory(prefix="corral-mac-md-render-") as directory:
    driver = Path(directory) / "Probe.swift"
    driver.write_text(DRIVER, encoding="utf-8")
    executable = str(Path(directory) / "probe")
    subprocess.run(
        [
            "swiftc", "-O", "-swift-version", "6", "-default-isolation", "MainActor",
            "-parse-as-library", "-DCORRAL_REAL_MARKDOWN",
            *[str(ROOT / path) for path in SOURCES],
            str(driver), "-o", executable,
        ],
        check=True,
    )
    extra_args = list(sys.argv[1:])
    if "--conformance" not in extra_args:
        fixtures_dir = ROOT / "Tests/Fixtures/MarkdownConformance"
        for name in ("commonmark-0.31.2.json", "gfm-0.29-gfm.json"):
            candidate = fixtures_dir / name
            if candidate.exists():
                extra_args.extend(["--conformance", str(candidate)])
    subprocess.run([executable, *extra_args], check=True)
