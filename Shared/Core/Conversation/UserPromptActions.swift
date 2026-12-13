import Foundation

/// Pure formatting and draft-insertion helpers shared by the Mac prompts card
/// and the iOS/iPadOS prompts sheet.
enum UserPromptActions {
    /// Returns the trimmed full prompt text suitable for copying or inserting
    /// into the composer, stripping host paste-attachment wrappers while
    /// preserving original line breaks.
    static func copyableText(for prompt: RichMessage) -> String {
        (prompt.chatBodyText ?? prompt.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Formats all non-empty prompts in chronological order for "Copy All Prompts".
    /// A single prompt is copied verbatim; multiple prompts are numbered and
    /// separated by blank lines so multi-line prompts remain distinct.
    static func copyAllText(from prompts: [RichMessage]) -> String {
        let items = prompts.map(copyableText(for:)).filter { !$0.isEmpty }
        guard !items.isEmpty else { return "" }
        if items.count == 1 { return items[0] }
        return items.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n\n")
    }

    /// Non-destructively inserts `promptText` into an existing composer draft:
    /// replaces whitespace-only drafts and appends on a new line otherwise.
    static func inserting(_ promptText: String, into existingDraft: String) -> String {
        let cleaned = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return existingDraft }
        if existingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return cleaned
        }
        if existingDraft.hasSuffix("\n") {
            return existingDraft + cleaned
        }
        return existingDraft + "\n" + cleaned
    }
}
