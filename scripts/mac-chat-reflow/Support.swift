import AppKit
import SwiftUI


struct RichMessage: Equatable {
    let seq: Int
    let text: String?
    let role: String
    /// Production bubble inputs the fixture must also carry. Fixtures never
    /// fail and never carry images, so these stay at their quiet defaults and
    /// existing three-argument constructions keep compiling.
    var delivery: MessageDelivery = .sent
    var failureDetail: String? = nil
    var localImageData: [Data] = []
    var localFiles: [LocalFileAttachment] = []
    var isStreaming: Bool = false
    var hasLocalImages: Bool { !localImageData.isEmpty }
    var chatBodyText: String? { text }
}
struct LocalFileAttachment: Equatable {}

/// Quiet subset of the production delivery states: only failed/needsReview
/// render extra feedback under the bubble, which fixtures never exercise.
enum MessageDelivery: Equatable {
    case sent
    case failed
    case needsReview
}
#if !CORRAL_REAL_MARKDOWN
enum ChatMarkdown {
    static let referenceBodyPointSize: CGFloat = 14
    static func attributed(_ text: String) -> AttributedString { AttributedString(text) }
    static func attributed(_ text: String, cache: Bool, streaming: Bool = false) -> AttributedString { AttributedString(text) }
    static func applyLinkFont(to _: NSMutableAttributedString, in _: NSRange) {}
}
#endif
 enum Palette {
 static let accent = Color.accentColor
 static let userBubbleForeground = Color.primary
 static let assistantBubble = Color(white: 0.94)
 /// Fixture-only stand-ins for the asset-catalog bubble colors (absent from
 /// the probe bundle): row heights never depend on fill colors.
 static let userBubble = Color(nsColor: .selectedControlColor)
 static let danger = Color(nsColor: .systemRed)
 static let inkHeading = Color.primary
 static let inkPrimary = Color.primary
 static let inkSecondary = Color.secondary
 static let pageCanvas = Color(nsColor: .windowBackgroundColor)
}
struct ToolCall: Identifiable, Equatable { let id: String; var name: String { id }; var kind: String { "other" }; var needsDetailFetch = false }
final class ConversationStore { func fetchToolDetails(sourceSeqs: [Int]) async -> [ToolCall]? { nil } }
struct ToolCardView: View { let tool: ToolCall; var isGrouped: Bool = false; var body: some View { Text(tool.id) } }
struct ToolDetailView: View { let tool: ToolCall; var isLoadingDetail: Bool = false; var detailError: String? = nil; var isGrouped: Bool = false; var onRetry: (() -> Void)? = nil; var body: some View { Text(tool.id) } }
struct PressableButtonStyle: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }

#if !CORRAL_REAL_MARKDOWN
enum MacMarkdownTable { static func apply(to: NSMutableAttributedString, source: AttributedString, bodyFont: NSFont) {} }
#endif

final class HapticFeedback { static let shared = HapticFeedback(); enum Event { case committed }; func emit(_ event: Event) {} }
