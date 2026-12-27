import CoreGraphics
import Foundation

/// 会话输入发送互斥：先清空再发，避免连点把同一条发出去。
enum ComposerSendPolicy {
    static let maxAttachments = 6

    static func trimmedSendableText(_ text: String, isBusy: Bool) -> String? {
        guard !isBusy else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func canStartAction(isBusy: Bool) -> Bool {
        !isBusy
    }

    /// Send is allowed when there is non-empty text and/or at least one staged image.
    static func canSend(text: String, attachmentCount: Int, isBusy: Bool) -> Bool {
        guard !isBusy else { return false }
        if attachmentCount > 0 { return true }
        return trimmedSendableText(text, isBusy: false) != nil
    }

    /// Stop replaces send while the assistant runs and nothing is drafted;
    /// typing or attaching brings send back so a mid-turn message still steers.
    static func showsStop(text: String, attachmentCount: Int, isRunning: Bool) -> Bool {
        isRunning && attachmentCount == 0
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Recovery must retain anything typed while the previous send was awaiting delivery.
    static func restoredDraft(failedText: String, currentDraft: String) -> String {
        guard !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return failedText
        }
        guard currentDraft != failedText else { return currentDraft }
        return failedText + "\n" + currentDraft
    }

    /// A bubble retry never cleared the composer, so its failure must leave the
    /// draft untouched. `didClearComposer` carries the send's clearDraftOnStart:
    /// only a send that cleared the composer restores its payload on failure.
    static func restoredDraft(failedText: String, currentDraft: String, didClearComposer: Bool) -> String {
        guard didClearComposer else { return currentDraft }
        return restoredDraft(failedText: failedText, currentDraft: currentDraft)
    }

    /// After a partial multi-image failure, only the failed/not-yet-attempted
    /// suffix returns to the composer. Acknowledged successes must not be sent
    /// a second time. The suffix keeps its staged elements untouched (including
    /// any receipt command ID) so the user's explicit retry reuses the
    /// original ID. Element-generic so portable tests need no UIKit.
    static func unsentImageSuffix<Element>(images: [Element], sentCount: Int) -> [Element] {
        guard sentCount < images.count else { return [] }
        return Array(images.dropFirst(max(0, sentCount)))
    }

    static let maxFileAttachmentBytes = 20 * 1024 * 1024
    static let fileChunkRawBytes = 1_536_000
}

/// Computes minimal UTF-16 replacement ranges for streaming voice / programmatic
/// composer updates so TextKit 1 leaves unchanged prefix line fragments intact.
nonisolated enum ComposerTextDiff {
    private static func isHighSurrogate(_ unit: unichar) -> Bool {
        unit >= 0xD800 && unit <= 0xDBFF
    }

    private static func isLowSurrogate(_ unit: unichar) -> Bool {
        unit >= 0xDC00 && unit <= 0xDFFF
    }

    static func incrementalDiff(from old: NSString, to new: NSString) -> (range: NSRange, replacement: String)? {
        let oldLen = old.length
        let newLen = new.length
        let minLen = min(oldLen, newLen)
        var prefix = 0
        while prefix < minLen && old.character(at: prefix) == new.character(at: prefix) {
            prefix += 1
        }
        if prefix == oldLen && prefix == newLen {
            return nil
        }
        // Never split a UTF-16 surrogate pair across the prefix boundary.
        if prefix > 0 && isHighSurrogate(old.character(at: prefix - 1)) {
            prefix -= 1
        }
        var suffix = 0
        let maxSuffix = minLen - prefix
        while suffix < maxSuffix
            && old.character(at: oldLen - 1 - suffix) == new.character(at: newLen - 1 - suffix) {
            suffix += 1
        }
        // Never split a UTF-16 surrogate pair across the suffix boundary.
        if suffix > 0 && isLowSurrogate(old.character(at: oldLen - suffix)) {
            suffix -= 1
        }
        let replaceRange = NSRange(location: prefix, length: oldLen - prefix - suffix)
        let insertedRange = NSRange(location: prefix, length: newLen - prefix - suffix)
        return (replaceRange, new.substring(with: insertedRange))
    }
}
