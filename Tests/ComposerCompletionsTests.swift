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
            "GPT-6.2 Sol · XHigh"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "deepseek-v4.1-flash", reasoningLevel: "max"),
            "DeepSeek V4.1 Flash · Max"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "Gemini 4 Neon (Medium)", reasoningLevel: nil),
            "Gemini 4 Neon · Medium"
        )
        XCTAssertNil(ComposerModelFormatter.displayText(model: nil, reasoningLevel: nil))
    }

    func testModelChoicesDistinguishProvidersAndRespectEmptyEfforts() {
        let options = [
            SessionModelOption(id: "one/shared", label: "shared", efforts: ["high"], provider: "one"),
            SessionModelOption(id: "two/shared", label: "shared", efforts: [], provider: "two"),
        ]
        let catalog = SessionModelsResponse(
            currentModel: "two/shared", canSwitchModel: true, canSwitchEffort: true,
            models: options, efforts: ["high"]
        )
        XCTAssertFalse(catalog.isCurrentModel(options[0]))
        XCTAssertTrue(catalog.isCurrentModel(options[1]))
        XCTAssertEqual(catalog.effortsForModel("two/shared"), [])
        XCTAssertFalse(catalog.isCurrentModel(options[0], currentModel: "shared"))
        XCTAssertFalse(catalog.isCurrentModel(options[1], currentModel: "shared"))
        let switched = catalog.withSelection(model: "one/shared", effort: "high")
        XCTAssertTrue(switched.isCurrentModel(options[0]))
        XCTAssertFalse(switched.isCurrentModel(options[1]))
        XCTAssertEqual(switched.currentEffort, "high")
    }

    func testSwitchingToAReasoningModelEnablesItsEfforts() {
        let catalog = SessionModelsResponse(
            currentModel: "provider/plain", canSwitchModel: true, canSwitchEffort: false,
            models: [
                SessionModelOption(id: "provider/plain", label: "plain", efforts: []),
                SessionModelOption(id: "provider/reasoning", label: "reasoning", efforts: ["low", "high"]),
            ]
        )
        let updated = catalog.withSelection(model: "provider/reasoning", effort: "high")
        XCTAssertTrue(updated.canSwitchEffort)
        XCTAssertEqual(updated.effortsForModel(updated.currentModel), ["low", "high"])
    }

    @MainActor
    func testConfirmedSwitchUpdatesCachedSelectionAndEfforts() async throws {
        let client = RemoteClient(devicePrivateKey: Data(repeating: 0, count: 32))
        _ = client.installPlaneForTesting(isControl: true)
        client.controlConfirmed = true
        client.hostCapabilities.sessionModelSwitch = true
        defer { client.disconnect() }
        let store = ConversationStore(sessionKey: "pi:fixture", client: client, live: true)
        let snapshot = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "one/shared", "reasoning_level": "low",
         "model_catalog": {"current_model": "one/shared", "current_effort": "low",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"one/shared", "label":"shared", "efforts":["low","high"]},
                     {"id":"two/shared", "label":"shared", "efforts":["medium","high"]}],
          "efforts": ["low","high"]}}
        """.utf8))
        _ = store.applySnapshot(snapshot)
        let operation = Task { try await store.setSessionModel(model: "two/shared", effort: nil) }
        for _ in 0..<2_000 where !client.pendingRequests.values.contains(where: { $0.method == WireProtocol.mSessionSetModel }) {
            await Task.yield()
        }
        let requestID = try XCTUnwrap(client.pendingRequests.first(where: { $0.value.method == WireProtocol.mSessionSetModel })?.key)
        client.dispatch(["t": "res", "id": requestID, "ok": true,
                         "d": ["ok": true, "model": "two/shared", "reasoning_level": "medium"]])
        try await operation.value
        XCTAssertEqual(store.sessionModel, "two/shared")
        XCTAssertEqual(store.modelCatalog?.currentModel, "two/shared")
        XCTAssertEqual(store.modelCatalog?.currentEffort, "medium")
        XCTAssertEqual(store.modelCatalog?.effortsForModel("two/shared"), ["medium", "high"])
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

    func testSessionModelsAndSetModelDecodeAndCapabilityFlag() throws {
        let capsJSON = #"{"session_model_switch": true}"#.data(using: .utf8)!
        let caps = try JSONDecoder().decode(HostCapabilities.self, from: capsJSON)
        XCTAssertTrue(caps.sessionModelSwitch)

        let modelsJSON = """
        {
          "current_model": "gpt-6.2-sol",
          "current_effort": "xhigh",
          "can_switch_model": true,
          "can_switch_effort": true,
          "requires_idle": true,
          "models": [
            {"id": "gpt-6.2-sol", "label": "GPT-6.2-Sol", "efforts": ["low", "high", "xhigh"]}
          ],
          "efforts": ["low", "high", "xhigh"]
        }
        """.data(using: .utf8)!
        let catalog = try JSONDecoder().decode(SessionModelsResponse.self, from: modelsJSON)
        XCTAssertTrue(catalog.canSwitchModel)
        XCTAssertTrue(catalog.canSwitchEffort)
        XCTAssertEqual(catalog.effortsForModel("gpt-6.2-sol"), ["low", "high", "xhigh"])

        let setJSON = #"{"ok": true, "model": "gpt-6.2-astra", "reasoning_level": "max"}"#.data(using: .utf8)!
        let setResp = try JSONDecoder().decode(SessionSetModelResponse.self, from: setJSON)
        XCTAssertTrue(setResp.ok)
        XCTAssertEqual(setResp.model, "gpt-6.2-astra")
        XCTAssertEqual(setResp.reasoningLevel, "max")
    }
}
