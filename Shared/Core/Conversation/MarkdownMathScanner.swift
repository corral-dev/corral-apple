import Foundation

/// Metadata carried on `AttributedString` runs representing extracted LaTeX math
/// expressions (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`).
nonisolated struct ChatMathPayload: Hashable, Sendable, Codable {
    let latex: String
    let isDisplay: Bool

    var rawSource: String {
        isDisplay ? "$$\(latex)$$" : "$\(latex)$"
    }
}

nonisolated enum ChatMathAttribute: AttributedStringKey {
    typealias Value = ChatMathPayload
    static let name = "corral.chatMathExpression"
}

extension AttributeScopes {
    nonisolated struct CorralMarkdownAttributes: AttributeScope {
        let chatMathExpression: ChatMathAttribute
    }

    nonisolated var corralMarkdown: CorralMarkdownAttributes.Type { CorralMarkdownAttributes.self }
}

extension AttributeDynamicLookup {
    nonisolated subscript<T: AttributedStringKey>(
        dynamicMember keyPath: KeyPath<AttributeScopes.CorralMarkdownAttributes, T>
    ) -> T {
        self[T.self]
    }
}

/// Normalizes LaTeX expressions for `SwiftMath`'s `MTMathListBuilder` (ported from NeatMark).
nonisolated enum ChatLatexPreprocessor: Sendable {
    static func normalize(_ raw: String, isDisplay: Bool) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // Rewrite `align` / `align*` / `equation` / `equation*` into `aligned` (or unwrap equation).
        s = s.replacingOccurrences(of: "\\begin{align*}", with: "\\begin{aligned}")
        s = s.replacingOccurrences(of: "\\end{align*}", with: "\\end{aligned}")
        s = s.replacingOccurrences(of: "\\begin{align}", with: "\\begin{aligned}")
        s = s.replacingOccurrences(of: "\\end{align}", with: "\\end{aligned}")
        s = s.replacingOccurrences(of: "\\begin{equation*}", with: "")
        s = s.replacingOccurrences(of: "\\end{equation*}", with: "")
        s = s.replacingOccurrences(of: "\\begin{equation}", with: "")
        s = s.replacingOccurrences(of: "\\end{equation}", with: "")

        // Strip `\tag*{...}`, `\tag{...}`, `\label{...}`, `\nonumber`, `\notag`.
        s = stripCommand("tag*", in: s)
        s = stripCommand("tag", in: s)
        s = stripCommand("label", in: s)
        s = s.replacingOccurrences(of: "\\nonumber", with: "")
        s = s.replacingOccurrences(of: "\\notag", with: "")

        // SwiftMath does not implement fine-spacing macros `\,` `\:` `\;` `\!`.
        for macro in ["\\,", "\\:", "\\;", "\\!"] {
            s = s.replacingOccurrences(of: macro, with: " ")
        }

        // For inline expressions containing big operators, prefer `\nolimits` so line height stays compact.
        if !isDisplay {
            for op in ["\\sum", "\\prod", "\\int"] {
                let target = op + "_"
                if s.contains(target), !s.contains(op + "\\nolimits") {
                    s = s.replacingOccurrences(of: target, with: op + "\\nolimits_")
                }
            }
        }

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripCommand(_ command: String, in text: String) -> String {
        let needle = "\\" + command + "{"
        var result = text
        while let range = result.range(of: needle) {
            var idx = range.upperBound
            var depth = 1
            while idx < result.endIndex, depth > 0 {
                let ch = result[idx]
                if ch == "{" { depth += 1 }
                else if ch == "}" { depth -= 1 }
                idx = result.index(after: idx)
            }
            result.removeSubrange(range.lowerBound..<idx)
        }
        return result
    }
}

/// Extracts LaTeX math spans (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`) prior to
/// Foundation's `AttributedString(markdown:)` so CommonMark never mangles backslashes,
/// braces, underscores, or asterisks inside formulas, then restores them as typed
/// `.chatMathExpression` runs after parsing.
nonisolated enum MarkdownMathScanner: Sendable {
    struct Extracted: Sendable {
        let text: String
        let tokens: [(placeholder: String, payload: ChatMathPayload)]
    }

    private static let openSentinel = "\u{E010}CMATH"
    private static let closeSentinel = "\u{E011}"

    static func extract(from source: String) -> Extracted {
        guard source.contains("$") || source.contains("\\(") || source.contains("\\[") else {
            return Extracted(text: source, tokens: [])
        }
        // Avoid collision if PUA sentinels somehow already appear in source.
        guard !source.contains(openSentinel), !source.contains(closeSentinel) else {
            return Extracted(text: source, tokens: [])
        }

        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var outLines: [String] = []
        outLines.reserveCapacity(lines.count)
        var tokens: [(placeholder: String, payload: ChatMathPayload)] = []

        func makeToken(_ latex: String, isDisplay: Bool) -> String {
            let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
            let placeholder = "\(openSentinel)\(tokens.count)\(closeSentinel)"
            tokens.append((placeholder, ChatMathPayload(latex: trimmed, isDisplay: isDisplay)))
            return placeholder
        }

        var openFenceChar: Character?
        var openFenceCount = 0
        var lineIdx = 0

        while lineIdx < lines.count {
            let line = lines[lineIdx]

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
                outLines.append(line)
                lineIdx += 1
                continue
            }

            if openFenceChar != nil {
                outLines.append(line)
                lineIdx += 1
                continue
            }

            // Multi-line display math block: `$$` or `\[` on its own line.
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine == "$$" || trimmedLine == "\\[" {
                let closer = trimmedLine == "$$" ? "$$" : "\\]"
                var endIdx = lineIdx + 1
                var foundClose = false
                while endIdx < lines.count {
                    if lines[endIdx].trimmingCharacters(in: .whitespaces) == closer {
                        foundClose = true
                        break
                    }
                    endIdx += 1
                }
                if foundClose, endIdx > lineIdx + 1 {
                    let body = lines[(lineIdx + 1)..<endIdx].joined(separator: "\n")
                    let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedBody.isEmpty {
                        outLines.append(makeToken(trimmedBody, isDisplay: true))
                        lineIdx = endIdx + 1
                        continue
                    }
                }
            }

            // Single-line display math block: `$$...$$` or `\[...\]` occupying the whole line.
            if trimmedLine.hasPrefix("$$"), trimmedLine.hasSuffix("$$"), trimmedLine.count > 4 {
                let inner = String(trimmedLine.dropFirst(2).dropLast(2))
                    .trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty, !inner.contains("$$") {
                    outLines.append(makeToken(inner, isDisplay: true))
                    lineIdx += 1
                    continue
                }
            }
            if trimmedLine.hasPrefix("\\["), trimmedLine.hasSuffix("\\]"), trimmedLine.count > 4 {
                let inner = String(trimmedLine.dropFirst(2).dropLast(2))
                    .trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty, !inner.contains("\\]") {
                    outLines.append(makeToken(inner, isDisplay: true))
                    lineIdx += 1
                    continue
                }
            }

            outLines.append(scanInlineLine(line, makeToken: makeToken))
            lineIdx += 1
        }

        guard !tokens.isEmpty else {
            return Extracted(text: source, tokens: [])
        }
        return Extracted(text: outLines.joined(separator: "\n"), tokens: tokens)
    }

    static func restore(
        _ tokens: [(placeholder: String, payload: ChatMathPayload)],
        in attributed: inout AttributedString
    ) {
        guard !tokens.isEmpty else { return }
        for (placeholder, payload) in tokens {
            guard let range = attributed.range(of: placeholder) else { continue }
            var replacement = AttributedString(payload.rawSource)
            // Preserve surrounding attributes (paragraph/list/heading/quote/link) from the placeholder run.
            let inherited = attributed[range].runs.first?.attributes ?? AttributeContainer()
            replacement.mergeAttributes(inherited, mergePolicy: .keepCurrent)
            replacement.chatMathExpression = payload
            attributed.replaceSubrange(range, with: replacement)
        }
    }

    private static func scanInlineLine(
        _ line: String,
        makeToken: (String, Bool) -> String
    ) -> String {
        guard line.contains("$") || line.contains("\\(") || line.contains("\\[") else {
            return line
        }
        let scalars = Array(line.unicodeScalars)
        let n = scalars.count
        var out = String.UnicodeScalarView()
        out.reserveCapacity(n)
        var i = 0

        while i < n {
            let s = scalars[i]

            // Inline code span: copy verbatim.
            if s == "`" {
                var runEnd = i
                while runEnd < n, scalars[runEnd] == "`" { runEnd += 1 }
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

            // Backslash sequences: `\$` (literal escaped dollar), `\(...\)`, `\[...\]`.
            if s == "\\", i + 1 < n {
                let next = scalars[i + 1]
                if next == "$" {
                    out.append(s)
                    out.append(next)
                    i += 2
                    continue
                }
                if next == "(" || next == "[" {
                    let closeChar: UnicodeScalar = next == "(" ? ")" : "]"
                    let isDisplay = next == "["
                    if let closePos = findBackslashDelimitedEnd(in: scalars, from: i + 2, close: closeChar) {
                        let inner = String(String.UnicodeScalarView(scalars[(i + 2)..<closePos]))
                            .trimmingCharacters(in: .whitespaces)
                        if !inner.isEmpty {
                            let placeholder = makeToken(inner, isDisplay)
                            out.append(contentsOf: placeholder.unicodeScalars)
                            i = closePos + 2
                            continue
                        }
                    }
                }
                out.append(s)
                out.append(next)
                i += 2
                continue
            }

            // Inline display `$$...$$` or inline `$...$`.
            if s == "$" {
                if i + 1 < n, scalars[i + 1] == "$" {
                    if let closePos = findDoubleDollarEnd(in: scalars, from: i + 2) {
                        let inner = String(String.UnicodeScalarView(scalars[(i + 2)..<closePos]))
                            .trimmingCharacters(in: .whitespaces)
                        if !inner.isEmpty {
                            let placeholder = makeToken(inner, true)
                            out.append(contentsOf: placeholder.unicodeScalars)
                            i = closePos + 2
                            continue
                        }
                    }
                    out.append(s)
                    out.append(scalars[i + 1])
                    i += 2
                    continue
                }

                if let closePos = findInlineDollarEnd(in: scalars, open: i) {
                    let inner = String(String.UnicodeScalarView(scalars[(i + 1)..<closePos]))
                    let placeholder = makeToken(inner, false)
                    out.append(contentsOf: placeholder.unicodeScalars)
                    i = closePos + 1
                    continue
                }
            }

            out.append(s)
            i += 1
        }
        return String(out)
    }

    private static func findInlineDollarEnd(in scalars: [UnicodeScalar], open: Int) -> Int? {
        let n = scalars.count
        guard open + 2 < n else { return nil }
        // Must not be preceded by `$`.
        if open > 0, scalars[open - 1] == "$" { return nil }
        // Pandoc/Typora rule: no whitespace right after opening `$`.
        let firstInner = scalars[open + 1]
        if firstInner == " " || firstInner == "\t" || firstInner == "\r" || firstInner == "\n" {
            return nil
        }
        var j = open + 1
        var backslashes = 0
        while j < n {
            let u = scalars[j]
            // Inline math must never cross an inline code span (e.g. `$10; `$a+b$``).
            if u == "`" {
                var runEnd = j
                while runEnd < n, scalars[runEnd] == "`" { runEnd += 1 }
                if findMatchingBackticks(in: scalars, from: runEnd, count: runEnd - j) != nil {
                    return nil
                }
            }
            if u == "\\" {
                backslashes += 1
                j += 1
                continue
            }
            if u == "$", backslashes % 2 == 0 {
                // Reject `$$`.
                if j + 1 < n, scalars[j + 1] == "$" { return nil }
                // No whitespace immediately before closing `$`.
                let prev = scalars[j - 1]
                if prev == " " || prev == "\t" { return nil }
                // Closing `$` must not be immediately followed by an ASCII digit (guards `$5-$10`).
                if j + 1 < n, scalars[j + 1] >= "0" && scalars[j + 1] <= "9" { return nil }
                return j > open + 1 ? j : nil
            }
            backslashes = 0
            j += 1
        }
        return nil
    }

    private static func findDoubleDollarEnd(in scalars: [UnicodeScalar], from start: Int) -> Int? {
        let n = scalars.count
        var j = start
        var backslashes = 0
        while j + 1 < n {
            let u = scalars[j]
            if u == "\\" {
                backslashes += 1
                j += 1
                continue
            }
            if u == "$", scalars[j + 1] == "$", backslashes % 2 == 0 {
                return j > start ? j : nil
            }
            backslashes = 0
            j += 1
        }
        return nil
    }

    private static func findBackslashDelimitedEnd(
        in scalars: [UnicodeScalar],
        from start: Int,
        close: UnicodeScalar
    ) -> Int? {
        let n = scalars.count
        var j = start
        while j + 1 < n {
            if scalars[j] == "\\", scalars[j + 1] == close {
                return j > start ? j : nil
            }
            j += 1
        }
        return nil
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
                if end - j == targetCount { return end }
                j = end
            } else {
                j += 1
            }
        }
        return nil
    }
}
