import SwiftUI

/// Hit line as text: keywords bold in accent, windowed so the first one shows.
@MainActor
enum FulltextHighlight {
    private struct CacheKey: Hashable {
        let text: String
        let spans: [[Int]]
        let maxLeadScalars: Int
        let lead: Int
    }

    private static var cache: [CacheKey: AttributedString] = [:]
    private static let maxCacheEntries = 256

    static func text(_ line: FulltextLine, maxLeadScalars: Int, lead: Int) -> Text {
        let key = CacheKey(
            text: line.text,
            spans: line.spans,
            maxLeadScalars: maxLeadScalars,
            lead: lead
        )
        if let cached = cache[key] {
            return Text(cached)
        }
        let window = FulltextSnippet.window(line, maxLeadScalars: maxLeadScalars, lead: lead)
        var attributed = AttributedString(window.text)
        let scalars = attributed.unicodeScalars
        for range in window.ranges {
            let lower = scalars.index(scalars.startIndex, offsetBy: range.lowerBound)
            let upper = scalars.index(scalars.startIndex, offsetBy: range.upperBound)
            attributed[lower..<upper].foregroundColor = Palette.accent
            attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        if cache.count >= maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = attributed
        return Text(attributed)
    }
}
