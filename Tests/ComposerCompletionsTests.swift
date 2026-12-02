import Foundation
import XCTest
@testable import Corral

final class ComposerCompletionsTests: XCTestCase {
    func testSlashTriggerDetectsSkillQueryAndIgnoresAlreadyInsertedSkill() {
        let t1 = ComposerCompletionTrigger.detect(in: "/co")
        XCTAssertEqual(t1?.kind, .skill)
        XCTAssertEqual(t1?.query, "co")
        XCTAssertEqual(t1?.applying(in: "/co", skillName: "compare"), "/skill:compare ")

        let t2 = ComposerCompletionTrigger.detect(in: "please /comp")
        XCTAssertEqual(t2?.kind, .skill)
        XCTAssertEqual(t2?.applying(in: "please /comp", skillName: "compare"), "please /skill:compare ")

        // Already inserted `/skill:compare` should not re-open the slash menu.
        XCTAssertNil(ComposerCompletionTrigger.detect(in: "/skill:compare"))
        // Path-like slash tokens should not open the slash menu.
        XCTAssertNil(ComposerCompletionTrigger.detect(in: "/usr/bin"))
    }

    func testAtTriggerDetectsFileQueryAndReplacesWithRelativePath() {
        let t = ComposerCompletionTrigger.detect(in: "check @skill")
        XCTAssertEqual(t?.kind, .file)
        XCTAssertEqual(t?.query, "skill")
        XCTAssertEqual(
            t?.applying(in: "check @skill", filePath: "cli/src/corral/skill_invocation.py"),
            "check @cli/src/corral/skill_invocation.py "
        )
        // Email-like token must not trigger.
        XCTAssertNil(ComposerCompletionTrigger.detect(in: "user@example.com"))
    }

    func testModelFormatterPreservesEffortAndShortensClaudeIDs() {
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "claude-opus-4-6", reasoningLevel: "high"),
            "Opus 4.6 · High"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "gpt-6.2-sol", reasoningLevel: "xhigh"),
            "gpt-6.2-sol · XHigh"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "Gemini 4 Neon (Medium)", reasoningLevel: nil),
            "Gemini 4 Neon (Medium)"
        )
        XCTAssertNil(ComposerModelFormatter.displayText(model: nil, reasoningLevel: nil))
    }

    func testLargePastePolicyThresholdsAndSequentialNames() {
        XCTAssertFalse(ComposerLargePastePolicy.shouldCollapse("hello world"))
        XCTAssertTrue(ComposerLargePastePolicy.shouldCollapse(String(repeating: "a", count: 8_192)))
        XCTAssertTrue(ComposerLargePastePolicy.shouldCollapse(Array(repeating: "line", count: 120).joined(separator: "\n")))
        XCTAssertEqual(ComposerLargePastePolicy.nextFilename(existingNames: []), "pasted-1.txt")
        XCTAssertEqual(ComposerLargePastePolicy.nextFilename(existingNames: ["pasted-1.txt"]), "pasted-2.txt")
    }

    func testHostCapabilitiesDecodeComposerCompletions() throws {
        let json = #"{"composer_completions": true, "input_file": true}"#.data(using: .utf8)!
        let caps = try JSONDecoder().decode(HostCapabilities.self, from: json)
        XCTAssertTrue(caps.composerCompletions)
        XCTAssertTrue(caps.inputFile)
    }

    func testSessionMessagesResponseDecodesModelAndReasoningLevel() throws {
        let json = #"{"messages": [], "model": "gpt-6.2-sol", "reasoning_level": "xhigh"}"#.data(using: .utf8)!
        let resp = try JSONDecoder().decode(SessionMessagesResponse.self, from: json)
        XCTAssertEqual(resp.model, "gpt-6.2-sol")
        XCTAssertEqual(resp.reasoningLevel, "xhigh")
    }
}
