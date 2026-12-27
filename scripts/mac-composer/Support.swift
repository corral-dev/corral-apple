import AppKit
import SwiftUI
enum ChatMarkdown {
    static func applyLinkFont(to _: NSMutableAttributedString, in _: NSRange) {}
}
enum Palette {
    static let accent = Color.accentColor
    static let onAccent = Color.white
    static let danger = Color.red
    static let inkPrimary = Color.primary
    // Diagnostic colours isolate the model glyphs in the window-pixel oracle.
    static let inkSecondary = CommandLine.arguments.contains("--model-geometry") ? Color.red : Color.secondary
    static let inkTertiary = CommandLine.arguments.contains("--model-geometry") ? Color.green : Color.secondary
    static let elevatedCanvas = Color(.windowBackgroundColor)
}
nonisolated final class ChatImageAttachment: NSTextAttachment {
    let ref: String = ""
    let animatedData: Data? = nil
}
final class PassthroughAnimatedNSImageView: NSImageView {
    func setAnimatedData(_ _: Data, fallback _: NSImage?) {}
}
