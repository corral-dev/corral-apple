import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(SwiftMath)
import SwiftMath
#endif

extension NSAttributedString.Key {
    static let chatMathExpression = NSAttributedString.Key("corral.chatMathExpression")
}

/// TextKit 1 inline/display LaTeX attachment carrying the original `$...$` / `$$...$$`
/// source for Copy/Paste (`ChatSourceAttachment` / `MacMessageTextAttachment`).
nonisolated final class ChatMathAttachment: NSTextAttachment {
    let payload: ChatMathPayload
    var original: String { payload.rawSource }
    var selectionLength: Int { payload.rawSource.utf16.count }

    init(payload: ChatMathPayload, image: PlatformImage, bounds: CGRect) {
        self.payload = payload
        super.init(data: nil, ofType: nil)
        self.image = image
        self.bounds = bounds
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

#if os(macOS)
extension ChatMathAttachment: MacMessageTextAttachment {}
#endif

/// Native LaTeX math rasterizer backed by `SwiftMath` (`MTMathImage`), modeled on
/// NeatMark's `MathRenderService`: CJK `\text{...}` prewarm, sRGB color resolution,
/// optical inline baseline alignment, and a 32 MiB `NSCache`.
@MainActor
final class ChatMathRenderService {
    static let shared = ChatMathRenderService()

    enum Outcome {
        case rendered(image: PlatformImage, size: CGSize, ascent: CGFloat, descent: CGFloat)
        case error(String)
    }

    private final class CacheEntry: NSObject {
        let outcome: Outcome
        init(_ outcome: Outcome) { self.outcome = outcome }
    }

    private let cache = NSCache<NSString, CacheEntry>()
    private var didPrewarmCJK = false

    private init() {
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    func render(
        latex: String,
        fontSize: CGFloat,
        textColor: MarkdownColor,
        isDark: Bool,
        isDisplay: Bool
    ) -> Outcome {
        let normalized = ChatLatexPreprocessor.normalize(latex, isDisplay: isDisplay)
        guard !normalized.isEmpty else { return .error("Empty expression") }

        #if canImport(SwiftMath)
        let (resolvedColor, colorTag) = resolveSRGB(textColor, isDark: isDark)
        let key = "\(normalized)|\(String(format: "%.1f", fontSize))|\(isDark ? 1 : 0)|\(isDisplay ? 1 : 0)|\(colorTag)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit.outcome
        }

        if !didPrewarmCJK && normalized.contains("\\text{") {
            didPrewarmCJK = true
            _ = MTMathImage(
                latex: "\\text{中}",
                fontSize: fontSize,
                textColor: resolvedColor,
                labelMode: .text
            ).asImage()
        }

        let mode: MTMathUILabelMode = isDisplay ? .display : .text
        let builder = MTMathImage(
            latex: normalized,
            fontSize: fontSize,
            textColor: resolvedColor,
            labelMode: mode
        )
        let (error, image) = builder.asImage()
        if let error {
            let entry = CacheEntry(.error(error.localizedDescription))
            cache.setObject(entry, forKey: key, cost: 256)
            return entry.outcome
        }
        guard let image, image.size.width > 0.5, image.size.height > 0.5 else {
            let entry = CacheEntry(.error("Unsupported LaTeX construct"))
            cache.setObject(entry, forKey: key, cost: 256)
            return entry.outcome
        }

        let size = image.size
        // Compute optical descent so inline math aligns on the surrounding SF Pro / PingFang baseline.
        let descent: CGFloat = isDisplay ? 0 : max(0, (size.height - fontSize * 0.72) * 0.44)
        let ascent = max(1, size.height - descent)
        let pixelCost = Int(ceil(size.width * 2) * ceil(size.height * 2) * 4)
        let outcome = Outcome.rendered(image: image, size: size, ascent: ascent, descent: descent)
        cache.setObject(CacheEntry(outcome), forKey: key, cost: max(1024, pixelCost))
        return outcome
        #else
        return .error("SwiftMath unavailable")
        #endif
    }

    func makeAttachment(
        for payload: ChatMathPayload,
        fontSize: CGFloat,
        foreground: MarkdownColor
    ) -> ChatMathAttachment? {
        let mathFontSize = payload.isDisplay ? fontSize * 1.12 : fontSize * 1.02

        #if os(macOS)
        let isDarkNow = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard case .rendered(_, let size, _, let descent) = render(
            latex: payload.latex,
            fontSize: mathFontSize,
            textColor: foreground,
            isDark: isDarkNow,
            isDisplay: payload.isDisplay
        ) else {
            return nil
        }
        // Dynamic NSImage resolves Light/Dark live on every draw pass using the cached raster.
        let dynamicImage = NSImage(size: size, flipped: false) { rect in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if case .rendered(let img, _, _, _) = ChatMathRenderService.shared.render(
                latex: payload.latex,
                fontSize: mathFontSize,
                textColor: foreground,
                isDark: dark,
                isDisplay: payload.isDisplay
            ) {
                img.draw(in: rect)
                return true
            }
            return false
        }
        let bounds = CGRect(x: 0, y: -descent, width: size.width, height: size.height)
        return ChatMathAttachment(payload: payload, image: dynamicImage, bounds: bounds)
        #elseif os(iOS)
        guard case .rendered(let lightImg, let size, _, let descent) = render(
            latex: payload.latex,
            fontSize: mathFontSize,
            textColor: foreground,
            isDark: false,
            isDisplay: payload.isDisplay
        ) else {
            return nil
        }
        let imageToUse: UIImage
        if case .rendered(let darkImg, _, _, _) = render(
            latex: payload.latex,
            fontSize: mathFontSize,
            textColor: foreground,
            isDark: true,
            isDisplay: payload.isDisplay
        ) {
            let asset = UIImageAsset()
            asset.register(lightImg, with: UITraitCollection(userInterfaceStyle: .light))
            asset.register(darkImg, with: UITraitCollection(userInterfaceStyle: .dark))
            imageToUse = asset.image(with: UITraitCollection.current)
        } else {
            imageToUse = lightImg
        }
        let bounds = CGRect(x: 0, y: -descent, width: size.width, height: size.height)
        return ChatMathAttachment(payload: payload, image: imageToUse, bounds: bounds)
        #endif
    }

    #if canImport(SwiftMath)
    private func resolveSRGB(_ color: MarkdownColor, isDark: Bool) -> (MarkdownColor, String) {
        #if os(macOS)
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        var resolved = color
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB) ?? color
            }
        } else {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        let r = resolved.redComponent
        let g = resolved.greenComponent
        let b = resolved.blueComponent
        let a = resolved.alphaComponent
        let tag = String(format: "%.3f,%.3f,%.3f,%.3f", r, g, b, a)
        return (resolved, tag)
        #elseif os(iOS)
        let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolved = color.resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        let tag = String(format: "%.3f,%.3f,%.3f,%.3f", r, g, b, a)
        return (resolved, tag)
        #endif
    }
    #endif
}

extension ChatMarkdownDecorator {
    /// Phase 3: replaces `.chatMathExpression` spans with rendered `ChatMathAttachment`
    /// graphics (preserving surrounding attributes and original LaTeX for Copy/Paste).
    /// Runs after table rewriting and code-card header insertion so math inside
    /// paragraphs, lists, headings, blockquotes, and table cells all render cleanly.
    static func replaceMathExpressions(
        in mutable: NSMutableAttributedString,
        bodyFont: MarkdownFont,
        foreground: MarkdownColor
    ) {
        let full = NSRange(location: 0, length: mutable.length)
        guard full.length > 0 else { return }

        var matches: [(NSRange, ChatMathPayload, MarkdownFont, MarkdownColor)] = []
        mutable.enumerateAttribute(.chatMathExpression, in: full, options: []) { value, range, _ in
            guard let payload = value as? ChatMathPayload, range.length > 0 else { return }
            let runFont = (mutable.attribute(.font, at: range.location, effectiveRange: nil) as? MarkdownFont) ?? bodyFont
            let runColor = (mutable.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? MarkdownColor) ?? foreground
            matches.append((range, payload, runFont, runColor))
        }
        guard !matches.isEmpty else { return }

        for (range, payload, runFont, runColor) in matches.reversed() {
            mutable.removeAttribute(.chatMathExpression, range: range)
            guard let attachment = ChatMathRenderService.shared.makeAttachment(
                for: payload,
                fontSize: runFont.pointSize,
                foreground: runColor
            ) else {
                continue
            }
            var attrs = mutable.attributes(at: range.location, effectiveRange: nil)
            attrs[.attachment] = attachment
            attrs.removeValue(forKey: .chatMathExpression)
            if payload.isDisplay {
                let ps = (attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                    ?? NSMutableParagraphStyle()
                ps.alignment = .center
                ps.paragraphSpacingBefore = max(ps.paragraphSpacingBefore, 6)
                ps.paragraphSpacing = max(ps.paragraphSpacing, 8)
                attrs[.paragraphStyle] = ps
            }
            let replacement = NSAttributedString(string: "\u{FFFC}", attributes: attrs)
            mutable.replaceCharacters(in: range, with: replacement)
        }
    }
}
