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

    func testAutoCollapseCompletedTurnsDefaultsToTrueAndPersistsChanges() {
        let defaults = makeDefaults()
        XCTAssertTrue(ChatDisplayPreferences.loadAutoCollapseCompletedTurns(defaults: defaults))

        ChatDisplayPreferences.saveAutoCollapseCompletedTurns(false, defaults: defaults)
        XCTAssertFalse(ChatDisplayPreferences.loadAutoCollapseCompletedTurns(defaults: defaults))

        ChatDisplayPreferences.saveAutoCollapseCompletedTurns(true, defaults: defaults)
        XCTAssertTrue(ChatDisplayPreferences.loadAutoCollapseCompletedTurns(defaults: defaults))
    }

    func testTurnFoldDualToggleMatrixAndGuards() throws {
        let base: Double = 1_760_000_000
        let messages = [
            RichMessage(seq: 1, role: "user", text: "Fix bug", timestamp: base, turnID: 1),
            RichMessage(
                seq: 2, role: "assistant", text: "Checking file.",
                timestamp: base + 2, turnID: 1, phase: "commentary"
            ),
            RichMessage(
                seq: 3, role: "assistant", text: nil, timestamp: base + 3,
                tools: [ToolCall(callID: "t1", name: "read", kind: "read", summary: "Read a.swift", status: "ok")],
                turnID: 1, phase: "commentary"
            ),
            RichMessage(
                seq: 4, role: "assistant", text: "Fixed.",
                timestamp: base + 22, turnID: 1, phase: "final", turnDurationSeconds: 22
            ),
        ]
        let timeline = ConversationMessagePolicy.timelineItems(from: messages)

        // (showAgentActivity: true, autoCollapse: true) -> collapsed fold header + final reply
        let collapsed = ConversationMessagePolicy.visibleTimelineItems(
            from: timeline, showAgentActivity: true, autoCollapseCompletedTurns: true
        )
        XCTAssertEqual(collapsed.count, 3)
        XCTAssertEqual(collapsed[0].id, "message-1")
        XCTAssertEqual(collapsed[1].id, "turn-fold-t-1")
        XCTAssertEqual(collapsed[2].id, "message-4")
        if case .turnFold(let summary, let expanded) = collapsed[1] {
            XCTAssertFalse(expanded)
            XCTAssertEqual(summary.intermediateMessageCount, 1)
            XCTAssertEqual(summary.toolCount, 1)
            XCTAssertEqual(summary.durationSeconds, 22)
            XCTAssertEqual(summary.sourceSeqs, [2, 3])
        } else {
            XCTFail("Expected turnFold item")
        }

        // Expanded override exposes intermediate items followed by a bottom collapse button before final reply
        let expanded = ConversationMessagePolicy.visibleTimelineItems(
            from: timeline, showAgentActivity: true, autoCollapseCompletedTurns: true,
            expandedTurnKeys: ["t-1"]
        )
        XCTAssertEqual(
            expanded.map(\.id),
            ["message-1", "turn-fold-t-1", "message-2", "tools-3", "turn-fold-collapse-t-1", "message-4"]
        )
        if case .turnFoldCollapse(let collapseSummary) = expanded[4] {
            XCTAssertEqual(collapseSummary.turnKey, "t-1")
            XCTAssertEqual(collapseSummary.durationSeconds, 22)
        } else {
            XCTFail("Expected turnFoldCollapse button directly above final reply")
        }
        XCTAssertFalse(expanded[4].isProcessItem)
        XCTAssertFalse(expanded[5].isProcessItem)

        // Duration-only formatting handles sub-second, seconds, minutes, and hours cleanly
        XCTAssertEqual(TurnFoldSummary.formatDuration(0.4), "1s")
        XCTAssertEqual(TurnFoldSummary.formatDuration(35), "35s")
        XCTAssertEqual(TurnFoldSummary.formatDuration(125), "2m 5s")
        XCTAssertEqual(TurnFoldSummary.formatDuration(3660), "1h 1m")

        // (showAgentActivity: false, autoCollapse: true) -> hides tool count, still folds commentary
        let noToolsFold = ConversationMessagePolicy.visibleTimelineItems(
            from: timeline, showAgentActivity: false, autoCollapseCompletedTurns: true
        )
        if case .turnFold(let summary, _) = noToolsFold[1] {
            XCTAssertEqual(summary.intermediateMessageCount, 1)
            XCTAssertEqual(summary.toolCount, 0)
            XCTAssertEqual(summary.durationSeconds, 22)
        } else {
            XCTFail("Expected turnFold item when showAgentActivity is false")
        }

        // (showAgentActivity: false, autoCollapse: false) -> flat messages without tool groups or fold
        let flatNoTools = ConversationMessagePolicy.visibleTimelineItems(
            from: timeline, showAgentActivity: false, autoCollapseCompletedTurns: false
        )
        XCTAssertEqual(flatNoTools.map(\.id), ["message-1", "message-2", "message-4"])

        // Pending prompts guard keeps trailing turn expanded
        let blockedByPrompt = ConversationMessagePolicy.visibleTimelineItems(
            from: timeline, showAgentActivity: true, autoCollapseCompletedTurns: true,
            hasPendingPrompts: true
        )
        XCTAssertEqual(blockedByPrompt.map(\.id), ["message-1", "message-2", "tools-3", "message-4"])

        // Cursor final_inferred folds only when !isAssistantWorking
        let cursorMsgs = [
            RichMessage(seq: 1, role: "user", text: "Hi", turnID: 1),
            RichMessage(seq: 2, role: "assistant", text: "Looking.", turnID: 1, phase: "commentary"),
            RichMessage(seq: 3, role: "assistant", text: "Answer.", turnID: 1, phase: "final_inferred"),
        ]
        let cursorTL = ConversationMessagePolicy.timelineItems(from: cursorMsgs)
        let working = ConversationMessagePolicy.visibleTimelineItems(
            from: cursorTL, showAgentActivity: true, autoCollapseCompletedTurns: true,
            isAssistantWorking: true
        )
        XCTAssertEqual(working.map(\.id), ["message-1", "message-2", "message-3"])
        let idle = ConversationMessagePolicy.visibleTimelineItems(
            from: cursorTL, showAgentActivity: true, autoCollapseCompletedTurns: true,
            isAssistantWorking: false
        )
        XCTAssertEqual(idle.map(\.id), ["message-1", "turn-fold-t-1", "message-3"])

        // Time separator attaches to the collapsed fold header
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let lateMsgs = [
            RichMessage(seq: 1, role: "user", text: "Go", timestamp: base, turnID: 1),
            RichMessage(seq: 2, role: "assistant", text: "Step", timestamp: base + 600, turnID: 1, phase: "commentary"),
            RichMessage(seq: 3, role: "assistant", text: "Done", timestamp: base + 610, turnID: 1, phase: "final"),
        ]
        let lateTL = ConversationMessagePolicy.timelineItems(from: lateMsgs)
        let lateCollapsed = ConversationMessagePolicy.visibleTimelineItems(
            from: lateTL, showAgentActivity: true, autoCollapseCompletedTurns: true
        )
        let seps = ConversationTimePolicy.separators(for: lateCollapsed, messages: lateMsgs, calendar: calendar)
        XCTAssertNotNil(seps["turn-fold-t-1"])
    }
}
