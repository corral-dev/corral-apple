import Foundation

/// Normalizes CJK-adjacent emphasis and strikethrough delimiters so Foundation's
/// `AttributedString(markdown:)` (CommonMark / cmark-gfm) parses spans like
/// `靠**缩进（4 个空格）**划分代码` or `这是**「重点」**内容` instead of leaving
/// literal `*` / `~` markers.
///
/// CommonMark §6.2 rejects a delimiter run as left-flanking when followed by
/// Unicode punctuation/symbol and preceded by a non-whitespace, non-punctuation
/// character, and rejects right-flanking symmetrically. Because CJK prose omits
/// spaces around punctuation (`（）「」《》“”` and ASCII `%`, `)`, `+`, `` ` ``),
/// valid emphasis spans frequently fail flanking checks.
///
/// We track open `*` / `~` delimiter runs per paragraph (skipping fenced code
/// blocks, inline code spans, backslash escapes, link destinations, and HTML/
/// autolinks) and insert a rare Unicode `Zs` space sentinel (guaranteed absent
/// from `source`) strictly outside any CJK-blocked opening or closing delimiter
/// before parsing, then strip every occurrence of that sentinel from the parsed
/// `AttributedString`. Pure-ASCII CommonMark/GFM inputs bypass this pass untouched.
nonisolated enum MarkdownCJKNormalizer: Sendable {
    private static let sentinelCandidates: [Character] = [
        "\u{205F}", // MEDIUM MATHEMATICAL SPACE (Zs)
        "\u{200A}", // HAIR SPACE (Zs)
        "\u{2009}", // THIN SPACE (Zs)
        "\u{2008}", // PUNCTUATION SPACE (Zs)
        "\u{2007}", // FIGURE SPACE (Zs)
        "\u{2006}", // SIX-PER-EM SPACE (Zs)
        "\u{2005}", // FOUR-PER-EM SPACE (Zs)
        "\u{2004}", // THREE-PER-EM SPACE (Zs)
        "\u{2002}", // EN SPACE (Zs)
        "\u{2003}", // EM SPACE (Zs)
        "\u{1680}", // OGHAM SPACE MARK (Zs)
    ]

    private struct OpenDelimiter {
        let char: UnicodeScalar
        var count: Int
    }

    static func parse(
        _ source: String,
        options: AttributedString.MarkdownParsingOptions
    ) -> AttributedString {
        let math = MarkdownMathScanner.extract(from: source)
        let (withBreaks, breakSentinel) = preprocessLineBreaks(math.text)
        let (normalized, sentinel) = preprocess(withBreaks, excluding: breakSentinel)
        guard var parsed = try? AttributedString(markdown: normalized, options: options) else {
            return AttributedString(source)
        }
        if let sentinel {
            strip(sentinel, from: &parsed)
        }
        if let breakSentinel {
            replace(breakSentinel, with: "\n", in: &parsed)
        }
        if !math.tokens.isEmpty {
            MarkdownMathScanner.restore(math.tokens, in: &parsed)
        }
        return parsed
    }

    /// Replaces inline HTML `<br>` / `<br/>` / `<br />` tags (case-insensitive)
    /// outside fenced code blocks, inline code spans, backslash escapes, and link
    /// destinations with an unused `Zs` space sentinel so Foundation's GFM table
    /// parser keeps multi-line cells intact; `replace(_:with:in:)` restores `\n`
    /// afterward while preserving each cell's `presentationIntent`.
    static func preprocessLineBreaks(_ source: String) -> (text: String, sentinel: Character?) {
        guard source.contains("<") else {
            return (source, nil)
        }
        guard let sentinel = sentinelCandidates.first(where: { !source.contains($0) }),
              let sentinelScalar = sentinel.unicodeScalars.first else {
            return (source, nil)
        }

        var outputLines: [String] = []
        var openFenceChar: Character?
        var openFenceCount = 0
        var replacedAny = false

        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if let fence = parseFenceLine(line) {
                if openFenceChar == nil {
                    if !(fence.char == "`" && fence.rest.contains("`")) {
                        openFenceChar = fence.char
                        openFenceCount = fence.count
                    }
                } else if fence.char == openFenceChar,
                          fence.count >= openFenceCount,
                          fence.rest.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                    openFenceChar = nil
                    openFenceCount = 0
                }
                outputLines.append(line)
                continue
            }
            if openFenceChar != nil || !line.contains("<") {
                outputLines.append(line)
                continue
            }
            let (rewritten, changed) = preprocessLineBreaksInLine(line, sentinel: sentinelScalar)
            if changed { replacedAny = true }
            outputLines.append(rewritten)
        }

        guard replacedAny else {
            return (source, nil)
        }
        return (outputLines.joined(separator: "\n"), sentinel)
    }

    static func preprocess(_ source: String, excluding excludedSentinel: Character? = nil) -> (text: String, sentinel: Character?) {
        guard source.contains("*") || source.contains("~") else {
            return (source, nil)
        }
        guard source.unicodeScalars.contains(where: { isCJK($0) || isCJKPunctuation($0) }) else {
            return (source, nil)
        }
        guard let sentinel = sentinelCandidates.first(where: { $0 != excludedSentinel && !source.contains($0) }),
              let sentinelScalar = sentinel.unicodeScalars.first else {
            return (source, nil)
        }

        var outputLines: [String] = []
        var openFenceChar: Character?
        var openFenceCount = 0
        var openStack: [OpenDelimiter] = []
        var insertedAny = false

        for rawLine in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if let fence = parseFenceLine(line) {
                if openFenceChar == nil {
                    if !(fence.char == "`" && fence.rest.contains("`")) {
                        openFenceChar = fence.char
                        openFenceCount = fence.count
                        openStack.removeAll(keepingCapacity: true)
                    }
                } else if fence.char == openFenceChar,
                          fence.count >= openFenceCount,
                          fence.rest.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                    openFenceChar = nil
                    openFenceCount = 0
                }
                outputLines.append(line)
                continue
            }
            if openFenceChar != nil {
                outputLines.append(line)
                continue
            }
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                openStack.removeAll(keepingCapacity: true)
                outputLines.append(line)
                continue
            }
            let (rewritten, changed) = preprocessLine(
                line,
                sentinel: sentinelScalar,
                openStack: &openStack
            )
            if changed { insertedAny = true }
            outputLines.append(rewritten)
        }

        guard insertedAny else {
            return (source, nil)
        }
        return (outputLines.joined(separator: "\n"), sentinel)
    }

    static func strip(_ sentinel: Character, from attributed: inout AttributedString) {
        var idx = attributed.endIndex
        while idx > attributed.startIndex {
            let prev = attributed.index(beforeCharacter: idx)
            if attributed.characters[prev] == sentinel {
                attributed.removeSubrange(prev..<idx)
            }
            idx = prev
        }
    }

    static func replace(
        _ sentinel: Character,
        with replacement: String,
        in attributed: inout AttributedString
    ) {
        var idx = attributed.endIndex
        while idx > attributed.startIndex {
            let prev = attributed.index(beforeCharacter: idx)
            if attributed.characters[prev] == sentinel {
                attributed.characters.replaceSubrange(prev..<idx, with: replacement)
            }
            idx = prev
        }
    }

    private static func preprocessLineBreaksInLine(
        _ line: String,
        sentinel: UnicodeScalar
    ) -> (String, Bool) {
        let scalars = Array(line.unicodeScalars)
        let count = scalars.count
        var out: [UnicodeScalar] = []
        out.reserveCapacity(count)
        var changed = false
        var i = 0

        while i < count {
            let s = scalars[i]

            // Backslash escape of ASCII punctuation (including `\<br>`): keep verbatim.
            if s == "\\", i + 1 < count, isASCIIPunctuation(scalars[i + 1]) {
                out.append(s)
                out.append(scalars[i + 1])
                i += 2
                continue
            }

            // Inline code span: keep contents inside matching backtick runs untouched.
            if s == "`" {
                var runEnd = i
                while runEnd < count, scalars[runEnd] == "`" { runEnd += 1 }
                let tickCount = runEnd - i
                if let closeEnd = findMatchingBackticks(in: scalars, from: runEnd, count: tickCount) {
                    out.append(contentsOf: scalars[i..<closeEnd])
                    i = closeEnd
                    continue
                }
                out.append(contentsOf: scalars[i..<runEnd])
                i = runEnd
                continue
            }

            // Link destination `](...)`: keep URLs untouched.
            if s == "]", i + 1 < count, scalars[i + 1] == "(" {
                if let closeParen = findLinkDestinationEnd(in: scalars, openParen: i + 1) {
                    out.append(contentsOf: scalars[i...closeParen])
                    i = closeParen + 1
                    continue
                }
            }

            // Inline HTML `<br>`, `<br/>`, `<br />` (case-insensitive).
            if s == "<", let closeAngle = matchHTMLBreakTagEnd(in: scalars, from: i) {
                trimTrailingHorizontalSpacesForBreak(&out)
                out.append(sentinel)
                changed = true
                i = closeAngle + 1
                while i < count, scalars[i] == " " || scalars[i] == "\t" {
                    i += 1
                }
                continue
            }

            // Other autolink / raw HTML tag `<...>`: copy verbatim.
            if s == "<", let closeAngle = findAngleTagOrAutolinkEnd(in: scalars, from: i) {
                out.append(contentsOf: scalars[i...closeAngle])
                i = closeAngle + 1
                continue
            }

            out.append(s)
            i += 1
        }

        guard changed else { return (line, false) }
        var view = String.UnicodeScalarView()
        view.reserveCapacity(out.count)
        view.append(contentsOf: out)
        return (String(view), true)
    }

    private static func matchHTMLBreakTagEnd(
        in scalars: [UnicodeScalar],
        from start: Int
    ) -> Int? {
        let n = scalars.count
        guard start + 3 < n, scalars[start] == "<" else { return nil }
        let b = scalars[start + 1]
        let r = scalars[start + 2]
        guard (b == "b" || b == "B"), (r == "r" || r == "R") else { return nil }
        var j = start + 3
        while j < n, scalars[j] == " " || scalars[j] == "\t" { j += 1 }
        if j < n, scalars[j] == "/" {
            j += 1
            while j < n, scalars[j] == " " || scalars[j] == "\t" { j += 1 }
        }
        guard j < n, scalars[j] == ">" else { return nil }
        return j
    }

    /// Trims ASCII spaces/tabs immediately preceding `<br>` unless they separate a
    /// Markdown block/table marker (`|`, `-`, `+`, `*`, `>`, `#`, `.`) from content.
    private static func trimTrailingHorizontalSpacesForBreak(_ out: inout [UnicodeScalar]) {
        var trimIdx = out.count
        while trimIdx > 0, out[trimIdx - 1] == " " || out[trimIdx - 1] == "\t" {
            trimIdx -= 1
        }
        guard trimIdx < out.count, trimIdx > 0 else { return }
        let preceding = out[trimIdx - 1]
        switch preceding {
        case "|", "-", "+", "*", ">", "#", ".":
            return
        default:
            out.removeSubrange(trimIdx..<out.count)
        }
    }

    private static func preprocessLine(
        _ line: String,
        sentinel: UnicodeScalar,
        openStack: inout [OpenDelimiter]
    ) -> (String, Bool) {
        guard line.contains("*") || line.contains("~") else {
            return (line, false)
        }

        let scalars = Array(line.unicodeScalars)
        let count = scalars.count
        var out = String.UnicodeScalarView()
        out.reserveCapacity(count + 8)
        var changed = false
        var i = 0

        while i < count {
            let s = scalars[i]

            // Backslash escape of ASCII punctuation: copy both scalars verbatim.
            if s == "\\", i + 1 < count, isASCIIPunctuation(scalars[i + 1]) {
                out.append(s)
                out.append(scalars[i + 1])
                i += 2
                continue
            }

            // Inline code span: skip contents inside matching backtick runs.
            if s == "`" {
                var runEnd = i
                while runEnd < count, scalars[runEnd] == "`" { runEnd += 1 }
                let tickCount = runEnd - i
                if let closeEnd = findMatchingBackticks(in: scalars, from: runEnd, count: tickCount) {
                    out.append(contentsOf: scalars[i..<closeEnd])
                    i = closeEnd
                    continue
                }
                out.append(contentsOf: scalars[i..<runEnd])
                i = runEnd
                continue
            }

            // Link destination `](...)`: skip URL/title so link targets are never altered.
            if s == "]", i + 1 < count, scalars[i + 1] == "(" {
                if let closeParen = findLinkDestinationEnd(in: scalars, openParen: i + 1) {
                    out.append(contentsOf: scalars[i...closeParen])
                    i = closeParen + 1
                    continue
                }
            }

            // Autolink or raw HTML tag `<...>`: skip so URLs/attributes stay untouched.
            if s == "<", let closeAngle = findAngleTagOrAutolinkEnd(in: scalars, from: i) {
                out.append(contentsOf: scalars[i...closeAngle])
                i = closeAngle + 1
                continue
            }

            // Emphasis (`*`) or strikethrough (`~`) delimiter run.
            if s == "*" || s == "~" {
                var runEnd = i
                while runEnd < count, scalars[runEnd] == s { runEnd += 1 }
                let runLen = runEnd - i

                // GFM strikethrough only uses 1 or 2 tildes.
                if s == "~", runLen > 2 {
                    out.append(contentsOf: scalars[i..<runEnd])
                    i = runEnd
                    continue
                }

                let before: UnicodeScalar? = i > 0 ? scalars[i - 1] : nil
                let after: UnicodeScalar? = runEnd < count ? scalars[runEnd] : nil

                let beforeIsWS = before.map(isCommonMarkWhitespace) ?? true
                let afterIsWS = after.map(isCommonMarkWhitespace) ?? true
                let beforeIsPunct = before.map(isCommonMarkPunctuation) ?? false
                let afterIsPunct = after.map(isCommonMarkPunctuation) ?? false

                let cmLeft = !afterIsWS && (!afterIsPunct || beforeIsWS || beforeIsPunct)
                let cmRight = !beforeIsWS && (!beforeIsPunct || afterIsWS || afterIsPunct)

                let blockedLeft: Bool = {
                    guard let b = before, let a = after else { return false }
                    return !afterIsWS && afterIsPunct && !beforeIsWS && !beforeIsPunct
                        && (isCJK(b) || isCJKPunctuation(a))
                }()

                let blockedRight: Bool = {
                    guard let b = before, let a = after else { return false }
                    return !beforeIsWS && beforeIsPunct && !afterIsWS && !afterIsPunct
                        && (isCJK(a) || isCJKPunctuation(b))
                }()

                let canOpen = cmLeft || blockedLeft
                let canClose = cmRight || blockedRight

                var remaining = runLen
                var closedWithBlockedRight = false

                // Try closing matching open delimiters first (innermost first).
                if canClose {
                    while remaining > 0, let matchIdx = matchingOpenerIndex(
                        in: openStack,
                        char: s,
                        closingCount: remaining
                    ) {
                        let openCount = openStack[matchIdx].count
                        let consumed = min(openCount, remaining)
                        if openCount == consumed {
                            openStack.remove(at: matchIdx)
                        } else {
                            openStack[matchIdx].count -= consumed
                        }
                        remaining -= consumed
                        if blockedRight {
                            closedWithBlockedRight = true
                        }
                    }
                }

                var openedWithBlockedLeft = false
                if remaining > 0, canOpen {
                    openStack.append(OpenDelimiter(char: s, count: remaining))
                    if blockedLeft {
                        openedWithBlockedLeft = true
                    }
                }

                if openedWithBlockedLeft {
                    out.append(sentinel)
                    changed = true
                }
                out.append(contentsOf: scalars[i..<runEnd])
                if closedWithBlockedRight {
                    out.append(sentinel)
                    changed = true
                }
                i = runEnd
                continue
            }

            out.append(s)
            i += 1
        }

        return changed ? (String(out), true) : (line, false)
    }

    private static func matchingOpenerIndex(
        in stack: [OpenDelimiter],
        char: UnicodeScalar,
        closingCount: Int
    ) -> Int? {
        // For `~`, GFM requires exact count match (1 matches 1, 2 matches 2).
        if char == "~" {
            return stack.lastIndex(where: { $0.char == char && $0.count == closingCount })
        }
        // Prefer exact length match first, otherwise any open `*` run.
        if let exact = stack.lastIndex(where: { $0.char == char && $0.count == closingCount }) {
            return exact
        }
        return stack.lastIndex(where: { $0.char == char })
    }

    private static func parseFenceLine(_ line: String) -> (char: Character, count: Int, rest: Substring)? {
        var idx = line.startIndex
        var spaces = 0
        while idx < line.endIndex, line[idx] == " ", spaces < 3 {
            idx = line.index(after: idx)
            spaces += 1
        }
        guard idx < line.endIndex else { return nil }
        let first = line[idx]
        guard first == "`" || first == "~" else { return nil }
        var end = idx
        var count = 0
        while end < line.endIndex, line[end] == first {
            end = line.index(after: end)
            count += 1
        }
        guard count >= 3 else { return nil }
        return (first, count, line[end...])
    }

    private static func findMatchingBackticks(
        in scalars: [UnicodeScalar],
        from start: Int,
        count targetCount: Int
    ) -> Int? {
        var j = start
        let n = scalars.count
        while j < n {
            if scalars[j] == "`" {
                var end = j
                while end < n, scalars[end] == "`" { end += 1 }
                if end - j == targetCount {
                    return end
                }
                j = end
            } else {
                j += 1
            }
        }
        return nil
    }

    private static func findLinkDestinationEnd(
        in scalars: [UnicodeScalar],
        openParen: Int
    ) -> Int? {
        var depth = 0
        var j = openParen
        let n = scalars.count
        while j < n {
            let s = scalars[j]
            if s == "\\", j + 1 < n {
                j += 2
                continue
            }
            if s == "(" {
                depth += 1
            } else if s == ")" {
                depth -= 1
                if depth == 0 {
                    return j
                }
            }
            j += 1
        }
        return nil
    }

    private static func findAngleTagOrAutolinkEnd(
        in scalars: [UnicodeScalar],
        from start: Int
    ) -> Int? {
        let n = scalars.count
        guard start + 2 < n else { return nil }
        let next = scalars[start + 1]
        let isTagLike = (next >= "A" && next <= "Z")
            || (next >= "a" && next <= "z")
            || next == "/" || next == "!" || next == "?"
        guard isTagLike else { return nil }
        var j = start + 2
        while j < n {
            let s = scalars[j]
            if s == ">" {
                return j
            }
            if s == "<" {
                return nil
            }
            j += 1
        }
        return nil
    }

    private static func isASCIIPunctuation(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        return (v >= 0x21 && v <= 0x2F)
            || (v >= 0x3A && v <= 0x40)
            || (v >= 0x5B && v <= 0x60)
            || (v >= 0x7B && v <= 0x7E)
    }

    private static func isCommonMarkWhitespace(_ s: UnicodeScalar) -> Bool {
        s == " " || s == "\t" || s == "\n" || s == "\r" || s == "\u{000C}"
            || s.properties.generalCategory == .spaceSeparator
    }

    private static func isCommonMarkPunctuation(_ s: UnicodeScalar) -> Bool {
        switch s.properties.generalCategory {
        case .connectorPunctuation,
             .dashPunctuation,
             .openPunctuation,
             .closePunctuation,
             .initialPunctuation,
             .finalPunctuation,
             .otherPunctuation,
             .mathSymbol,
             .currencySymbol,
             .modifierSymbol,
             .otherSymbol:
            return true
        default:
            return false
        }
    }

    private static func isCJK(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x4E00...0x9FFF,     // CJK Unified Ideographs
             0x3400...0x4DBF,     // CJK Extension A
             0x20000...0x323AF,   // CJK Extensions B-I
             0xF900...0xFAFF,     // CJK Compatibility Ideographs
             0x2F800...0x2FA1F,   // CJK Compatibility Supplement
             0x3040...0x30FF,     // Hiragana & Katakana
             0x31F0...0x31FF,     // Katakana Phonetic Extensions
             0xFF66...0xFF9F,     // Halfwidth Katakana
             0xAC00...0xD7AF,     // Hangul Syllables
             0x1100...0x11FF,     // Hangul Jamo
             0x3130...0x318F,     // Hangul Compatibility Jamo
             0x3100...0x312F:     // Bopomofo
            return true
        default:
            return false
        }
    }

    private static func isCJKPunctuation(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x3001...0x303F,     // CJK Symbols and Punctuation (excluding U+3000 ideographic space)
             0xFF01...0xFF0F,     // Fullwidth ! " # $ % & ' ( ) * + , - . /
             0xFF1A...0xFF20,     // Fullwidth : ; < = > ? @
             0xFF3B...0xFF40,     // Fullwidth [ \ ] ^ _ `
             0xFF5B...0xFF65,     // Fullwidth { | } ~ and halfwidth CJK punct
             0x2014,              // — em dash
             0x2018, 0x2019,      // ‘ ’
             0x201C, 0x201D,      // “ ”
             0x2022,              // •
             0x2026,              // …
             0x00B7:              // ·
            return true
        default:
            return false
        }
    }
}
