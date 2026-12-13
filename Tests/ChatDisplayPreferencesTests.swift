import Foundation
@testable import Corral
import XCTest

@MainActor
final class ChatDisplayPreferencesTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suiteName = "com.caozc.corral.tests.chat-display.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    func testShowAgentActivityDefaultsToTrueAndPersistsChanges() {
        let defaults = makeDefaults()
        XCTAssertTrue(ChatDisplayPreferences.loadShowAgentActivity(defaults: defaults))

        ChatDisplayPreferences.saveShowAgentActivity(false, defaults: defaults)
        XCTAssertFalse(ChatDisplayPreferences.loadShowAgentActivity(defaults: defaults))

        ChatDisplayPreferences.saveShowAgentActivity(true, defaults: defaults)
        XCTAssertTrue(ChatDisplayPreferences.loadShowAgentActivity(defaults: defaults))
    }

    func testVisibleTimelineItemsHidesOnlyToolGroupsAndRecomputesTimeSeparators() throws {
        let base: Double = 1_760_000_000
        let messages = [
            RichMessage(seq: 1, role: "user", text: "Check files", timestamp: base),
            RichMessage(
                seq: 2,
                role: "assistant",
                text: nil,
                timestamp: base + 600,
                tools: [ToolCall(callID: "t1", name: "read", kind: "tool", summary: "Read file")]
            ),
            RichMessage(seq: 3, role: "assistant", text: "Done", timestamp: base + 610),
        ]

        let timeline = ConversationMessagePolicy.timelineItems(from: messages)
        XCTAssertEqual(timeline.count, 3)

        let shown = ConversationMessagePolicy.visibleTimelineItems(from: timeline, showAgentActivity: true)
        XCTAssertEqual(shown, timeline)

        let hidden = ConversationMessagePolicy.visibleTimelineItems(from: timeline, showAgentActivity: false)
        XCTAssertEqual(hidden.count, 2)
        XCTAssertEqual(hidden.map(\.id), ["message-1", "message-3"])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let separators = ConversationTimePolicy.separators(for: hidden, messages: messages, calendar: calendar)
        XCTAssertNotNil(separators["message-1"])
        XCTAssertNotNil(
            separators["message-3"],
            "Time separator must attach to the visible reply when the preceding tool group is hidden"
        )
    }

    func testHidingAgentActivityDoesNotSuppressPendingQuestionPrompts() {
        let questionTool = ToolCall(
            callID: "q1",
            name: "ask_user",
            kind: "question",
            summary: "Pick an option",
            status: "running",
            options: ["Yes", "No"]
        )
        let messages = [
            RichMessage(seq: 1, role: "user", text: "Proceed?"),
            RichMessage(seq: 2, role: "assistant", text: nil, tools: [questionTool]),
        ]

        let timeline = ConversationMessagePolicy.timelineItems(from: messages)
        let hidden = ConversationMessagePolicy.visibleTimelineItems(from: timeline, showAgentActivity: false)
        XCTAssertEqual(hidden.map(\.id), ["message-1"])

        let prompts = ConversationPromptPolicy.pendingPrompts(from: messages)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(prompts.first?.id, "q1")
    }
}
