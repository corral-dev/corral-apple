import Foundation

/// An image a chat message cites: Markdown/HTML image syntax, a bare file path,
/// a `file://` link, or an `http(s)` image URL. `ref` is the exact substring of
/// the message text — the host only previews references it can find verbatim.
nonisolated struct ChatImageReference: Hashable, Sendable {
    enum Kind: Sendable {
        /// `![alt](src)` / `<img src>`: the author meant to show an image.
        case explicit
        /// A path or link mentioned in prose; hide it quietly if it does not resolve.
        case mention
    }

    let ref: String
    let kind: Kind
    let alt: String?

    /// Short label for placeholders and accessibility: alt text, else the file name.
    var displayName: String {
        if let alt, !alt.isEmpty { return alt }
        let trimmed = ref.split(separator: "?").first.map(String.init) ?? ref
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    static let maxPerMessage = 6

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff",
    ]

    /// Parse references in reading order, de-duplicated, capped per message.
    static func references(in text: String?) -> [ChatImageReference] {
        guard let text, !text.isEmpty, mightContainImage(text) else { return [] }
        var found: [(offset: Int, reference: ChatImageReference)] = []
        var claimed: [Range<String.Index>] = []

        func add(_ ref: String, kind: Kind, alt: String?, at range: Range<String.Index>) {
            let cleaned = normalize(ref)
            guard !cleaned.isEmpty, hasImageExtension(cleaned) else { return }
            guard text.range(of: cleaned) != nil else { return }
            claimed.append(range)
            let offset = text.distance(from: text.startIndex, to: range.lowerBound)
            found.append((offset, ChatImageReference(ref: cleaned, kind: kind, alt: alt)))
        }

        for match in text.matches(of: markdownImage) {
            let alt = String(match.output.1).trimmingCharacters(in: .whitespaces)
            add(String(match.output.2), kind: .explicit, alt: alt.isEmpty ? nil : alt, at: match.range)
        }
        for match in text.matches(of: htmlImage) {
            add(String(match.output.1), kind: .explicit, alt: nil, at: match.range)
        }

        let fencedRanges = fencedCodeRanges(in: text)
        for match in text.matches(of: markdownLink) {
            let range = match.range
            if range.lowerBound > text.startIndex, text[text.index(before: range.lowerBound)] == "!" {
                continue
            }
            guard !claimed.contains(where: { $0.overlaps(range) }) else { continue }
            guard !fencedRanges.contains(where: { $0.overlaps(range) }) else { continue }
            let alt = String(match.output.1).trimmingCharacters(in: .whitespaces)
            add(String(match.output.2), kind: .explicit, alt: alt.isEmpty ? nil : alt, at: range)
        }
        for match in text.matches(of: bareReference) {
            let range = match.range
            guard !claimed.contains(where: { $0.overlaps(range) }) else { continue }
            guard !fencedRanges.contains(where: { $0.overlaps(range) }) else { continue }
            add(String(match.output), kind: .mention, alt: nil, at: range)
        }

        let explicitRefs = Set(found.compactMap { $0.reference.kind == .explicit ? $0.reference.ref : nil })
        var seen = Set<String>()
        return found
            .filter { $0.reference.kind == .explicit || !explicitRefs.contains($0.reference.ref) }
            .sorted { $0.offset < $1.offset }
            .map(\.reference)
            .filter { seen.insert($0.ref).inserted }
            .prefix(maxPerMessage)
            .map { $0 }
    }

    static func isImageURL(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased(),
           scheme != "http", scheme != "https", scheme != "file" {
            return false
        }
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return true }
        return hasImageExtension(url.absoluteString)
    }

    // MARK: - Parsing helpers

    static func mightContainImage(_ text: String) -> Bool {
        @inline(__always)
        func asciiLower(_ b: UInt8) -> UInt8 {
            (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
        }
        return text.utf8.withContiguousStorageIfAvailable { buf -> Bool in
            let count = buf.count
            guard count >= 4 else { return false }
            var i = 0
            let limit = count - 3
            while i < limit {
                if buf[i] == 0x2E { // '.'
                    let b1 = asciiLower(buf[i + 1])
                    let b2 = asciiLower(buf[i + 2])
                    let b3 = asciiLower(buf[i + 3])
                    let b4: UInt8 = (i + 4 < count) ? asciiLower(buf[i + 4]) : 0
                    switch b1 {
                    case 0x70: // 'p' -> png
                        if b2 == 0x6E && b3 == 0x67 { return true }
                    case 0x6A: // 'j' -> jpg, jpeg
                        if b2 == 0x70 && (b3 == 0x67 || (b3 == 0x65 && b4 == 0x67)) { return true }
                    case 0x67: // 'g' -> gif
                        if b2 == 0x69 && b3 == 0x66 { return true }
                    case 0x77: // 'w' -> webp
                        if b2 == 0x65 && b3 == 0x62 && b4 == 0x70 { return true }
                    case 0x68: // 'h' -> heic, heif
                        if b2 == 0x65 && b3 == 0x69 && (b4 == 0x63 || b4 == 0x66) { return true }
                    case 0x62: // 'b' -> bmp
                        if b2 == 0x6D && b3 == 0x70 { return true }
                    case 0x74: // 't' -> tif, tiff
                        if b2 == 0x69 && b3 == 0x66 { return true }
                    default:
                        break
                    }
                }
                i &+= 1
            }
            return false
        } ?? {
            let bytes = Array(text.utf8)
            let count = bytes.count
            guard count >= 4 else { return false }
            var i = 0
            let limit = count - 3
            while i < limit {
                if bytes[i] == 0x2E {
                    let b1 = asciiLower(bytes[i + 1])
                    let b2 = asciiLower(bytes[i + 2])
                    let b3 = asciiLower(bytes[i + 3])
                    let b4: UInt8 = (i + 4 < count) ? asciiLower(bytes[i + 4]) : 0
                    switch b1 {
                    case 0x70:
                        if b2 == 0x6E && b3 == 0x67 { return true }
                    case 0x6A:
                        if b2 == 0x70 && (b3 == 0x67 || (b3 == 0x65 && b4 == 0x67)) { return true }
                    case 0x67:
                        if b2 == 0x69 && b3 == 0x66 { return true }
                    case 0x77:
                        if b2 == 0x65 && b3 == 0x62 && b4 == 0x70 { return true }
                    case 0x68:
                        if b2 == 0x65 && b3 == 0x69 && (b4 == 0x63 || b4 == 0x66) { return true }
                    case 0x62:
                        if b2 == 0x6D && b3 == 0x70 { return true }
                    case 0x74:
                        if b2 == 0x69 && b3 == 0x66 { return true }
                    default:
                        break
                    }
                }
                i &+= 1
            }
            return false
        }()
    }

    private static func hasImageExtension(_ ref: String) -> Bool {
        var path = ref
        if let url = URL(string: ref), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" || scheme == "file" {
            path = url.path
        } else {
            if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
            if let h = path.firstIndex(of: "#") { path = String(path[..<h]) }
        }
        let ext = (path as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    /// Strip wrappers and trailing prose punctuation without touching the path body.
    private static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<"), text.hasSuffix(">") {
            text = String(text.dropFirst().dropLast())
        }
        while let last = text.last, ".,;:!?)]}'\"`。，；：！？）】".contains(last) {
            text.removeLast()
        }
        return text
    }

    /// Keep every range in the original string. Replacing Unicode graphemes with
    /// ASCII spaces changes encoded offsets, making cross-string indices invalid.
    private static func fencedCodeRanges(in text: String) -> [Range<String.Index>] {
        guard text.contains("```") else { return [] }
        var ranges: [Range<String.Index>] = []
        var inFence = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let isFence = line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
            if isFence || inFence {
                ranges.append(line.startIndex..<line.endIndex)
            }
            if isFence { inFence.toggle() }
        }
        return ranges
    }

    private nonisolated(unsafe) static let markdownImage =
        /!\[([^\]\n]*)\]\(\s*(<[^>\n]+>|[^)\s]+)(?:\s+"[^"\n]*")?\s*\)/

    private nonisolated(unsafe) static let markdownLink =
        /\[([^\]\n]+)\]\(\s*(<[^>\n]+>|[^)\s]+)(?:\s+"[^"\n]*")?\s*\)/

    private nonisolated(unsafe) static let htmlImage =
        /<img\b[^>]*?\bsrc\s*=\s*["']([^"'\n]+)["'][^>]*>/.ignoresCase()

    /// URLs, `file://`, absolute, home-relative, and relative paths ending in an
    /// image extension. Paths with spaces need Markdown's `<…>` form.
    private nonisolated(unsafe) static let bareReference =
        /(?:https?:\/\/|file:\/\/)[^\s<>()"'`]+|(?:~\/|\.{1,2}\/|\/)?(?:[\w@.+-]+\/)*[\w@+-][\w@.+-]*\.(?:png|jpe?g|gif|webp|heic|heif|bmp|tiff?)\b/.ignoresCase()
}

/// Preview size the phone requests, chosen from its network path.
nonisolated enum ChatImageTier: Int, Comparable, Sendable, CaseIterable {
    case low = 0
    case medium = 1
    case high = 2
    /// User-initiated full view: always the best quality offered.
    case full = 3

    var maxPixels: Int {
        switch self {
        case .low: 640
        case .medium: 1080
        case .high: 1600
        case .full: 2560
        }
    }

    var quality: Int {
        switch self {
        case .low: 55
        case .medium: 68
        case .high: 78
        case .full: 85
        }
    }

    static func < (lhs: ChatImageTier, rhs: ChatImageTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Below this measured throughput (bytes per second) previews drop to low.
    static let slowThroughput: Double = 120_000

    /// Apple: reduce image quality on Low Data Mode; cellular and the relay are
    /// the expensive/slow paths; the LAN gets the sharpest inline preview.
    static func inline(
        isLocalRoute: Bool,
        isConstrained: Bool,
        isExpensive: Bool,
        recentThroughput: Double?
    ) -> ChatImageTier {
        if isConstrained { return .low }
        if let recentThroughput, recentThroughput < slowThroughput { return .low }
        if isLocalRoute, !isExpensive { return .high }
        return .medium
    }
}
