import Foundation

/// Structured Markdown document representation for full-screen file reading.
/// Reuses Foundation's `AttributedString(markdown:)` AST (`presentationIntent`)
/// without adding a second Markdown parser.
nonisolated struct MarkdownDocument: Sendable {
    static let maxParsedUTF8Bytes = 512 * 1024

    struct EmbeddedImage: Identifiable, Hashable, Sendable {
        let id: String
        let ref: String
        let alt: String
        let linkURL: URL?

        var displayName: String {
            let trimmedAlt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAlt.isEmpty { return trimmedAlt }
            let withoutFragment = ref.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ref
            let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? withoutFragment
            let decoded = withoutQuery.removingPercentEncoding ?? withoutQuery
            let last = (decoded as NSString).lastPathComponent
            return last.isEmpty ? ref : last
        }
    }

    struct ListItem: Identifiable, Sendable {
        let id: Int
        let ordered: Bool
        let ordinal: Int
        let depth: Int
        let checked: Bool?
        let text: AttributedString
        let images: [EmbeddedImage]

        init(
            id: Int,
            ordered: Bool,
            ordinal: Int,
            depth: Int,
            checked: Bool?,
            text: AttributedString,
            images: [EmbeddedImage] = []
        ) {
            self.id = id
            self.ordered = ordered
            self.ordinal = ordinal
            self.depth = depth
            self.checked = checked
            self.text = text
            self.images = images
        }
    }

    enum Block: Identifiable, Sendable {
        case heading(id: Int, level: Int, text: AttributedString)
        case paragraph(id: Int, text: AttributedString)
        case image(id: Int, image: EmbeddedImage)
        case list(id: Int, items: [ListItem])
        case codeBlock(id: Int, language: String?, code: String, diagram: ChatDiagramBlock?)
        case blockQuote(id: Int, text: AttributedString, images: [EmbeddedImage] = [])
        case table(
            id: Int,
            alignments: [PresentationIntent.TableColumn.Alignment],
            headers: [AttributedString],
            rows: [[AttributedString]]
        )
        case thematicBreak(id: Int)

        var id: Int {
            switch self {
            case .heading(let id, _, _): id
            case .paragraph(let id, _): id
            case .image(let id, _): id
            case .list(let id, _): id
            case .codeBlock(let id, _, _, _): id
            case .blockQuote(let id, _, _): id
            case .table(let id, _, _, _): id
            case .thematicBreak(let id): id
            }
        }
    }

    struct HeadingItem: Identifiable, Hashable, Sendable {
        let id: Int
        let level: Int
        let title: String
        let anchor: String
    }

    let blocks: [Block]
    let truncatedToSource: Bool
    let headings: [HeadingItem]
    let blockLineRanges: [Int: ClosedRange<Int>]

    var embeddedImages: [EmbeddedImage] {
        var result: [EmbeddedImage] = []
        for block in blocks {
            switch block {
            case .image(_, let image):
                if image.linkURL == nil { result.append(image) }
            case .list(_, let items):
                for item in items {
                    for image in item.images where image.linkURL == nil {
                        result.append(image)
                    }
                }
            case .blockQuote(_, _, let images):
                for image in images where image.linkURL == nil {
                    result.append(image)
                }
            default:
                continue
            }
        }
        return result
    }

    func blockID(forLine line: Int) -> Int? {
        guard line > 0, !blocks.isEmpty else { return nil }
        if let exact = blocks.first(where: { block in
            guard let range = blockLineRanges[block.id] else { return false }
            return range.contains(line)
        }) {
            return exact.id
        }
        var nearestPreceding: Int?
        for block in blocks {
            guard let range = blockLineRanges[block.id] else { continue }
            if range.lowerBound <= line {
                nearestPreceding = block.id
            } else {
                break
            }
        }
        return nearestPreceding ?? blocks.first?.id
    }

    func blockID(forAnchor anchor: String) -> Int? {
        let trimmed = anchor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        let slug = ChatFileLink.markdownAnchorSlug(decoded)
        let candidate = slug.isEmpty ? decoded.lowercased() : slug
        return headings.first(where: { $0.anchor == candidate })?.id
    }

    static func parse(_ source: String) -> MarkdownDocument {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty else {
            return MarkdownDocument(blocks: [], truncatedToSource: false, headings: [], blockLineRanges: [:])
        }
        guard source.utf8.count <= maxParsedUTF8Bytes else {
            return MarkdownDocument(blocks: [], truncatedToSource: true, headings: [], blockLineRanges: [:])
        }

        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible
        options.appliesSourcePositionAttributes = true
        let preprocessed = preprocessImages(in: source)
        let parsed = (try? AttributedString(markdown: preprocessed.text, options: options)) ?? AttributedString(source)
        let extracted = buildBlocks(from: parsed, source: source, linkedImageURLs: preprocessed.linkedImageURLs)
        return MarkdownDocument(
            blocks: extracted.blocks,
            truncatedToSource: false,
            headings: buildHeadings(from: extracted.blocks),
            blockLineRanges: extracted.lineRanges
        )
    }

    private static let emptyAltSentinel = "\u{FFFC}"
    private nonisolated(unsafe) static let linkedImageRegex =
        /\[!\[([^\]\n]*)\]\(\s*(<[^>\n]+>|[^)\s]+)(?:\s+"[^"\n]*")?\s*\)\]\(\s*(<[^>\n]+>|[^)\s]+)(?:\s+"[^"\n]*")?\s*\)/
    private nonisolated(unsafe) static let emptyAltImageRegex = /!\[[ \t]*\]\(/
    private nonisolated(unsafe) static let htmlImgTagRegex = /<img\b[^>]*>/
        .ignoresCase()
    private nonisolated(unsafe) static let htmlImgSrcRegex = /\bsrc\s*=\s*(?:"([^"\n]+)"|'([^'\n]+)')/
        .ignoresCase()
    private nonisolated(unsafe) static let htmlImgAltRegex = /\balt\s*=\s*(?:"([^"\n]*)"|'([^'\n]*)')/
        .ignoresCase()

    /// Preserves empty-alt Markdown images (`![](src)`), linked images (`[![alt](img)](link)`),
    /// and raw HTML `<img src="...">` tags across Foundation's `AttributedString(markdown:)`,
    /// which otherwise drops zero-length image runs, nested imageURLs inside links, and raw HTML.
    /// Skips fenced code blocks and inline code spans and keeps line breaks intact so
    /// `markdownSourcePosition` stays exact.
    private static func preprocessImages(in source: String) -> (text: String, linkedImageURLs: [String: URL]) {
        guard source.contains("![") || source.localizedCaseInsensitiveContains("<img") else {
            return (source, [:])
        }
        var outputLines: [String] = []
        var linkedImageURLs: [String: URL] = [:]
        var openFenceChar: Character?
        var openFenceCount = 0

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
            if openFenceChar != nil {
                outputLines.append(line)
                continue
            }
            outputLines.append(rewriteNonCodeSegments(in: line, linkedImageURLs: &linkedImageURLs))
        }
        return (outputLines.joined(separator: "\n"), linkedImageURLs)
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

    private static func rewriteNonCodeSegments(
        in line: String,
        linkedImageURLs: inout [String: URL]
    ) -> String {
        guard line.contains("![") || line.localizedCaseInsensitiveContains("<img") else {
            return line
        }
        var result = ""
        var segmentStart = line.startIndex
        var idx = line.startIndex

        while idx < line.endIndex {
            if line[idx] == "`" {
                var tickEnd = idx
                while tickEnd < line.endIndex, line[tickEnd] == "`" {
                    tickEnd = line.index(after: tickEnd)
                }
                let tickRun = line[idx..<tickEnd]
                if let closeRange = line.range(of: tickRun, range: tickEnd..<line.endIndex) {
                    if segmentStart < idx {
                        result += rewriteImageSyntax(
                            in: String(line[segmentStart..<idx]),
                            linkedImageURLs: &linkedImageURLs
                        )
                    }
                    result += line[idx..<closeRange.upperBound]
                    idx = closeRange.upperBound
                    segmentStart = idx
                    continue
                }
                idx = tickEnd
            } else {
                idx = line.index(after: idx)
            }
        }
        if segmentStart < line.endIndex {
            result += rewriteImageSyntax(
                in: String(line[segmentStart..<line.endIndex]),
                linkedImageURLs: &linkedImageURLs
            )
        }
        return result
    }

    private static func stripAngleBrackets(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func rewriteImageSyntax(
        in segment: String,
        linkedImageURLs: inout [String: URL]
    ) -> String {
        var text = segment
        if text.contains("[![") {
            let matches = Array(text.matches(of: linkedImageRegex))
            for match in matches.reversed() {
                let altRaw = String(match.output.1).trimmingCharacters(in: .whitespacesAndNewlines)
                let imgTargetRaw = String(match.output.2)
                let linkTargetRaw = stripAngleBrackets(String(match.output.3))
                let cleanImgRef = stripAngleBrackets(imgTargetRaw)
                if let linkURL = URL(string: linkTargetRaw) {
                    linkedImageURLs[cleanImgRef] = linkURL
                }
                let safeAlt = altRaw.isEmpty ? emptyAltSentinel : altRaw
                text.replaceSubrange(match.range, with: "![\(safeAlt)](\(imgTargetRaw))")
            }
        }
        if text.contains("![") {
            let matches = Array(text.matches(of: emptyAltImageRegex))
            for match in matches.reversed() {
                if match.range.lowerBound > text.startIndex,
                   text[text.index(before: match.range.lowerBound)] == "\\" {
                    continue
                }
                text.replaceSubrange(match.range, with: "![\(emptyAltSentinel)](")
            }
        }
        if text.localizedCaseInsensitiveContains("<img") {
            let matches = Array(text.matches(of: htmlImgTagRegex))
            for match in matches.reversed() {
                let tag = String(text[match.range])
                guard let srcMatch = tag.firstMatch(of: htmlImgSrcRegex) else { continue }
                let rawSrc = (srcMatch.output.1 ?? srcMatch.output.2).map(String.init)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !rawSrc.isEmpty else { continue }
                var rawAlt = ""
                if let altMatch = tag.firstMatch(of: htmlImgAltRegex) {
                    rawAlt = (altMatch.output.1 ?? altMatch.output.2).map(String.init)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                let safeAlt = rawAlt.isEmpty
                    ? emptyAltSentinel
                    : rawAlt.replacingOccurrences(of: "]", with: "\\]")
                let target = rawSrc.contains(where: \.isWhitespace) ? "<\(rawSrc)>" : rawSrc
                text.replaceSubrange(match.range, with: "![\(safeAlt)](\(target))")
            }
        }
        return text
    }

    private static func buildHeadings(from blocks: [Block]) -> [HeadingItem] {
        var seenCounts: [String: Int] = [:]
        var result: [HeadingItem] = []
        for block in blocks {
            guard case .heading(let id, let level, let text) = block else { continue }
            let title = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let base = ChatFileLink.markdownAnchorSlug(title)
            let count = seenCounts[base, default: 0]
            seenCounts[base] = count + 1
            let anchor: String
            if base.isEmpty {
                anchor = "section-\(id)"
            } else if count == 0 {
                anchor = base
            } else {
                anchor = "\(base)-\(count)"
            }
            result.append(HeadingItem(id: id, level: level, title: title, anchor: anchor))
        }
        return result
    }

    // MARK: - Block extraction

    private enum ActiveGroup {
        case heading(id: Int, level: Int, text: AttributedString)
        case paragraph(id: Int, text: AttributedString)
        case list(id: Int, items: [PendingListItem])
        case codeBlock(id: Int, language: String?, lines: [String])
        case blockQuote(id: Int, text: AttributedString, lastParagraphID: Int?)
        case table(id: Int, alignments: [PresentationIntent.TableColumn.Alignment], cells: [TableCoord: AttributedString])
        var activeID: Int? {
            switch self {
            case .heading(let id, _, _): id
            case .paragraph(let id, _): id
            case .list(let id, _): id
            case .codeBlock(let id, _, _): id
            case .blockQuote(let id, _, _): id
            case .table(let id, _, _): id
            }
        }
    }

    private struct PendingListItem {
        let id: Int
        let ordered: Bool
        let ordinal: Int
        let depth: Int
        var text: AttributedString
        var lastParagraphID: Int?
    }

    private struct TableCoord: Hashable {
        let row: Int
        let column: Int
    }

    private static func buildBlocks(
        from parsed: AttributedString,
        source: String,
        linkedImageURLs: [String: URL]
    ) -> (blocks: [Block], lineRanges: [Int: ClosedRange<Int>]) {
        var output: [Block] = []
        var active: ActiveGroup?
        var syntheticID = -1
        var lineRanges: [Int: ClosedRange<Int>] = [:]

        func recordSourceLine(for id: Int, position: AttributedString.MarkdownSourcePosition?) {
            guard let position else { return }
            let lower = min(position.startLine, position.endLine)
            let upper = max(position.startLine, position.endLine)
            if let existing = lineRanges[id] {
                lineRanges[id] = min(existing.lowerBound, lower) ... max(existing.upperBound, upper)
            } else {
                lineRanges[id] = lower ... upper
            }
        }

        func nextID() -> Int {
            defer { syntheticID -= 1 }
            return syntheticID
        }

        func resolveImageRef(_ url: URL) -> String {
            let raw = url.absoluteString
            if source.contains(raw) { return raw }
            if let decoded = raw.removingPercentEncoding, source.contains(decoded) {
                return decoded
            }
            return raw
        }

        func cleanAltText(_ raw: String) -> String {
            raw.replacingOccurrences(of: emptyAltSentinel, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        enum InlineSegment {
            case text(AttributedString)
            case image(EmbeddedImage)
        }

        func splitInlineImages(from attributed: AttributedString, ownerID: Int) -> [InlineSegment] {
            var segments: [InlineSegment] = []
            var pendingText = AttributedString()
            var pendingImageURL: URL?
            var pendingImageLink: URL?
            var pendingImageAlt = ""
            var imageIndex = 0

            func flushText() {
                let cleaned = trimmedAttributed(pendingText)
                if !cleaned.characters.isEmpty {
                    segments.append(.text(cleaned))
                }
                pendingText = AttributedString()
            }

            func flushImage() {
                guard let url = pendingImageURL else { return }
                let ref = resolveImageRef(url)
                let alt = cleanAltText(pendingImageAlt)
                segments.append(.image(EmbeddedImage(
                    id: "\(ownerID)-\(imageIndex)-\(ref)",
                    ref: ref,
                    alt: alt,
                    linkURL: pendingImageLink ?? linkedImageURLs[ref]
                )))
                imageIndex += 1
                pendingImageURL = nil
                pendingImageLink = nil
                pendingImageAlt = ""
            }

            for run in attributed.runs {
                let slice = AttributedString(attributed[run.range])
                if let imageURL = run.imageURL {
                    flushText()
                    if pendingImageURL == imageURL && pendingImageLink == run.link {
                        pendingImageAlt += String(slice.characters)
                    } else {
                        flushImage()
                        pendingImageURL = imageURL
                        pendingImageLink = run.link
                        pendingImageAlt = String(slice.characters)
                    }
                } else {
                    flushImage()
                    pendingText.append(slice)
                }
            }
            flushImage()
            flushText()
            return segments
        }

        func separateInlineImages(from attributed: AttributedString, ownerID: Int) -> (AttributedString, [EmbeddedImage]) {
            let segments = splitInlineImages(from: attributed, ownerID: ownerID)
            var combined = AttributedString()
            var images: [EmbeddedImage] = []
            for segment in segments {
                switch segment {
                case .text(let chunk):
                    if !combined.characters.isEmpty {
                        combined.append(AttributedString("\n"))
                    }
                    combined.append(chunk)
                case .image(let img):
                    images.append(img)
                }
            }
            return (trimmedAttributed(combined), images)
        }

        func flushActive() {
            guard let group = active else { return }
            active = nil
            switch group {
            case .heading(let id, let level, let text):
                let cleaned = trimmedAttributed(text)
                if !cleaned.characters.isEmpty {
                    output.append(.heading(id: id, level: level, text: cleaned))
                }
            case .paragraph(let id, let text):
                let hasImage = text.runs.contains { $0.imageURL != nil }
                if !hasImage {
                    let cleaned = trimmedAttributed(text)
                    if !cleaned.characters.isEmpty {
                        output.append(.paragraph(id: id, text: cleaned))
                    }
                } else {
                    let segments = splitInlineImages(from: text, ownerID: id)
                    let inheritedLines = lineRanges[id]
                    for (offset, segment) in segments.enumerated() {
                        let blockID = offset == 0 ? id : nextID()
                        if offset > 0, let inheritedLines {
                            lineRanges[blockID] = inheritedLines
                        }
                        switch segment {
                        case .text(let cleaned):
                            output.append(.paragraph(id: blockID, text: cleaned))
                        case .image(let img):
                            output.append(.image(id: blockID, image: img))
                        }
                    }
                }
            case .list(let id, let pendingItems):
                let items = pendingItems.compactMap { item -> ListItem? in
                    let hasImage = item.text.runs.contains { $0.imageURL != nil }
                    let cleaned: AttributedString
                    let images: [EmbeddedImage]
                    if hasImage {
                        (cleaned, images) = separateInlineImages(from: item.text, ownerID: item.id)
                    } else {
                        cleaned = trimmedAttributed(item.text)
                        images = []
                    }
                    guard !cleaned.characters.isEmpty || !images.isEmpty else { return nil }
                    let (checked, body) = extractTaskPrefix(from: cleaned)
                    return ListItem(
                        id: item.id,
                        ordered: item.ordered,
                        ordinal: item.ordinal,
                        depth: item.depth,
                        checked: checked,
                        text: body,
                        images: images
                    )
                }
                if !items.isEmpty {
                    output.append(.list(id: id, items: items))
                }
            case .codeBlock(let id, let language, let lines):
                let code = lines.joined().replacingOccurrences(
                    of: #"\n$"#, with: "", options: .regularExpression
                )
                let diagramKind = ChatDiagramBlock.classify(label: language ?? "", source: code)
                let diagram = diagramKind.map {
                    ChatDiagramBlock(
                        kind: $0,
                        source: code,
                        original: code,
                        codeIdentity: id,
                        progressive: false
                    )
                }
                output.append(.codeBlock(id: id, language: language, code: code, diagram: diagram))
            case .blockQuote(let id, let text, _):
                let hasImage = text.runs.contains { $0.imageURL != nil }
                if hasImage {
                    let (cleaned, images) = separateInlineImages(from: text, ownerID: id)
                    if !cleaned.characters.isEmpty || !images.isEmpty {
                        output.append(.blockQuote(id: id, text: cleaned, images: images))
                    }
                } else {
                    let cleaned = trimmedAttributed(text)
                    if !cleaned.characters.isEmpty {
                        output.append(.blockQuote(id: id, text: cleaned, images: []))
                    }
                }
            case .table(let id, let alignments, let cells):
                let columnCount = max(alignments.count, (cells.keys.map(\.column).max() ?? -1) + 1)
                let rowCount = (cells.keys.map(\.row).max() ?? -1) + 1
                guard columnCount > 0, rowCount > 0 else { return }
                let headers = (0 ..< columnCount).map { col in
                    trimmedAttributed(cells[TableCoord(row: 0, column: col)] ?? AttributedString())
                }
                var bodyRows: [[AttributedString]] = []
                for row in 1 ..< rowCount {
                    let built = (0 ..< columnCount).map { col in
                        trimmedAttributed(cells[TableCoord(row: row, column: col)] ?? AttributedString())
                    }
                    if built.contains(where: { !$0.characters.isEmpty }) {
                        bodyRows.append(built)
                    }
                }
                output.append(.table(id: id, alignments: alignments, headers: headers, rows: bodyRows))
            }
        }

        for run in parsed.runs {
            let slice = AttributedString(parsed[run.range])
            let sourcePos = run.markdownSourcePosition
            guard let intent = run.presentationIntent, !intent.components.isEmpty else {
                if !slice.characters.allSatisfy(\.isWhitespace) {
                    if case .paragraph(let id, var existing) = active {
                        existing.append(slice)
                        active = .paragraph(id: id, text: existing)
                        recordSourceLine(for: id, position: sourcePos)
                    } else {
                        flushActive()
                        let id = nextID()
                        active = .paragraph(id: id, text: slice)
                        recordSourceLine(for: id, position: sourcePos)
                    }
                }
                continue
            }

            let components = intent.components
            if components.contains(where: { if case .thematicBreak = $0.kind { return true }; return false }) {
                flushActive()
                let id = components.first(where: { if case .thematicBreak = $0.kind { return true }; return false })?.identity ?? nextID()
                output.append(.thematicBreak(id: id))
                recordSourceLine(for: id, position: sourcePos)
                continue
            }

            // 1. Table
            if let tableComp = components.last(where: { if case .table = $0.kind { return true }; return false }),
               case .table(let columns) = tableComp.kind {
                var rowIndex: Int?
                var colIndex: Int?
                for comp in components {
                    switch comp.kind {
                    case .tableHeaderRow: rowIndex = 0
                    case .tableRow(let idx): rowIndex = idx
                    case .tableCell(let idx): colIndex = idx
                    default: break
                    }
                }
                if let rowIndex, let colIndex {
                    let coord = TableCoord(row: rowIndex, column: colIndex)
                    if case .table(let id, let alignments, var cells) = active, id == tableComp.identity {
                        var current = cells[coord] ?? AttributedString()
                        current.append(slice)
                        cells[coord] = current
                        active = .table(id: id, alignments: alignments, cells: cells)
                    } else {
                        flushActive()
                        active = .table(
                            id: tableComp.identity,
                            alignments: columns.map(\.alignment),
                            cells: [coord: slice]
                        )
                    }
                    recordSourceLine(for: tableComp.identity, position: sourcePos)
                    continue
                }
            }

            // 2. BlockQuote (topmost)
            if let quoteComp = components.last(where: { if case .blockQuote = $0.kind { return true }; return false }) {
                let paraID = components.first(where: { if case .paragraph = $0.kind { return true }; return false })?.identity
                if case .blockQuote(let id, var existing, let lastParaID) = active, id == quoteComp.identity {
                    if let paraID, let lastParaID, paraID != lastParaID {
                        existing.append(AttributedString("\n\n"))
                    }
                    existing.append(slice)
                    active = .blockQuote(id: id, text: existing, lastParagraphID: paraID ?? lastParaID)
                } else {
                    flushActive()
                    active = .blockQuote(id: quoteComp.identity, text: slice, lastParagraphID: paraID)
                }
                recordSourceLine(for: quoteComp.identity, position: sourcePos)
                continue
            }

            // 3. Code block
            if let codeComp = components.first(where: { if case .codeBlock = $0.kind { return true }; return false }),
               case .codeBlock(let lang) = codeComp.kind {
                let text = String(slice.characters)
                if case .codeBlock(let id, let existingLang, var lines) = active, id == codeComp.identity {
                    lines.append(text)
                    active = .codeBlock(id: id, language: existingLang, lines: lines)
                } else {
                    flushActive()
                    let cleanedLang = lang?.trimmingCharacters(in: .whitespacesAndNewlines)
                    active = .codeBlock(
                        id: codeComp.identity,
                        language: (cleanedLang?.isEmpty == false) ? cleanedLang : nil,
                        lines: [text]
                    )
                }
                recordSourceLine(for: codeComp.identity, position: sourcePos)
                continue
            }

            // 4. List (supports nested lists by keeping outermost list as group and computing depth)
            if let outerList = components.last(where: {
                switch $0.kind {
                case .unorderedList, .orderedList: return true
                default: return false
                }
            }), let innerItem = components.first(where: {
                if case .listItem = $0.kind { return true }; return false
            }), case .listItem(let ordinal) = innerItem.kind {
                let listKinds = components.filter {
                    switch $0.kind {
                    case .unorderedList, .orderedList: return true
                    default: return false
                    }
                }
                let isOrdered: Bool = {
                    if case .orderedList = listKinds.first?.kind { return true }
                    return false
                }()
                let depth = max(0, listKinds.count - 1)
                let paraID = components.first(where: { if case .paragraph = $0.kind { return true }; return false })?.identity

                if case .list(let id, var items) = active, id == outerList.identity {
                    if let idx = items.lastIndex(where: { $0.id == innerItem.identity }) {
                        if let paraID, let prevPara = items[idx].lastParagraphID, paraID != prevPara {
                            items[idx].text.append(AttributedString("\n"))
                        }
                        items[idx].text.append(slice)
                        items[idx].lastParagraphID = paraID ?? items[idx].lastParagraphID
                    } else {
                        items.append(PendingListItem(
                            id: innerItem.identity,
                            ordered: isOrdered,
                            ordinal: ordinal,
                            depth: depth,
                            text: slice,
                            lastParagraphID: paraID
                        ))
                    }
                    active = .list(id: id, items: items)
                } else {
                    flushActive()
                    active = .list(id: outerList.identity, items: [
                        PendingListItem(
                            id: innerItem.identity,
                            ordered: isOrdered,
                            ordinal: ordinal,
                            depth: depth,
                            text: slice,
                            lastParagraphID: paraID
                        ),
                    ])
                }
                recordSourceLine(for: outerList.identity, position: sourcePos)
                continue
            }

            // 5. Heading
            if let headComp = components.first(where: { if case .header = $0.kind { return true }; return false }),
               case .header(let level) = headComp.kind {
                if case .heading(let id, let existingLevel, var existing) = active, id == headComp.identity {
                    existing.append(slice)
                    active = .heading(id: id, level: existingLevel, text: existing)
                } else {
                    flushActive()
                    active = .heading(id: headComp.identity, level: level, text: slice)
                }
                recordSourceLine(for: headComp.identity, position: sourcePos)
                continue
            }

            // 6. Paragraph (default)
            if let paraComp = components.last(where: { if case .paragraph = $0.kind { return true }; return false }) {
                if case .paragraph(let id, var existing) = active, id == paraComp.identity {
                    existing.append(slice)
                    active = .paragraph(id: id, text: existing)
                } else {
                    flushActive()
                    active = .paragraph(id: paraComp.identity, text: slice)
                }
                recordSourceLine(for: paraComp.identity, position: sourcePos)
                continue
            }
        }

        flushActive()
        return (output, lineRanges)
    }

    private static func trimmedAttributed(_ text: AttributedString) -> AttributedString {
        let chars = text.characters
        guard let first = chars.firstIndex(where: { !$0.isWhitespace }),
              let last = chars.lastIndex(where: { !$0.isWhitespace }) else {
            return AttributedString()
        }
        var copy = AttributedString(text[first ... last])
        // Individual blocks are already separated into headings, lists, quotes,
        // and grid cells; clearing `presentationIntent` prevents downstream
        // bubble-level passes like `MobileMarkdownTable` from re-transforming them.
        copy.presentationIntent = nil
        return copy
    }

    private static func extractTaskPrefix(from text: AttributedString) -> (Bool?, AttributedString) {
        let raw = String(text.characters)
        if raw.hasPrefix("[ ] ") {
            let idx = text.index(text.startIndex, offsetByCharacters: 4)
            return (false, AttributedString(text[idx...]))
        }
        if raw.hasPrefix("[x] ") || raw.hasPrefix("[X] ") {
            let idx = text.index(text.startIndex, offsetByCharacters: 4)
            return (true, AttributedString(text[idx...]))
        }
        return (nil, text)
    }
}
