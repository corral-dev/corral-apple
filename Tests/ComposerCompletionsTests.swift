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

    func testModelFormatterStripsEmbeddedEffortFromModelName() {
        // Explicit reasoning level wins over an effort embedded in the model string.
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "Gemini 4 Neon Medium", reasoningLevel: "high"),
            "Gemini 4 Neon · High"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "Gemini 4 Neon (Medium)", reasoningLevel: "high"),
            "Gemini 4 Neon · High"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "claude-opus-5-5-high", reasoningLevel: nil),
            "Opus 5.5 · High"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "claude-opus-5-5.high", reasoningLevel: nil),
            "Opus 5.5 · High"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "subswap-opencode-go/deepseek-v4.1-flash:max", reasoningLevel: nil),
            "DeepSeek V4.1 Flash · Max"
        )
        // Ambiguous trailing tokens stay part of real model names without a catalog.
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "gpt-5.1-codex-max", reasoningLevel: "high"),
            "GPT-5.1 Codex Max · High"
        )
        XCTAssertEqual(
            ComposerModelFormatter.displayText(model: "gpt-6.2-sol", reasoningLevel: "high"),
            "GPT-6.2 Sol · High"
        )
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

    func testResolvedSelectionMatchesAntigravityVariantsAndEmbeddedEfforts() {
        let catalog = SessionModelsResponse(
            currentModel: "gemini-4-neon",
            currentEffort: "medium",
            canSwitchModel: true,
            canSwitchEffort: true,
            requiresIdle: true,
            models: [
                SessionModelOption(
                    id: "gemini-4-neon",
                    label: "Gemini 4 Neon",
                    efforts: ["low", "medium", "high", "xhigh"],
                    defaultEffort: "medium"
                ),
                SessionModelOption(
                    id: "orchestrator-carbon",
                    label: "Orchestrator (Carbon)",
                    efforts: []
                ),
            ],
            efforts: ["low", "medium", "high", "xhigh"]
        )

        // Variant slug with hyphenated effort
        let slugRes = catalog.resolvedSelection(model: "gemini-4-neon-medium", effort: nil)
        XCTAssertEqual(slugRes.model?.id, "gemini-4-neon")
        XCTAssertEqual(slugRes.effort, "medium")

        // Display name with space-separated effort (e.g. "Gemini 4 Neon Medium")
        let spaceRes = catalog.resolvedSelection(model: "Gemini 4 Neon Medium", effort: nil)
        XCTAssertEqual(spaceRes.model?.id, "gemini-4-neon")
        XCTAssertEqual(spaceRes.effort, "medium")

        // Display name with parenthesized effort (e.g. "Gemini 4 Neon (High)")
        let parenRes = catalog.resolvedSelection(model: "Gemini 4 Neon (High)", effort: nil)
        XCTAssertEqual(parenRes.model?.id, "gemini-4-neon")
        XCTAssertEqual(parenRes.effort, "high")

        // Unmatched raw model falls back to catalog.currentModel / catalog.currentEffort
        let fallbackRes = catalog.resolvedSelection(model: "unknown-alias", effort: "")
        XCTAssertEqual(fallbackRes.model?.id, "gemini-4-neon")
        XCTAssertEqual(fallbackRes.effort, "medium")

        // Orchestrator without efforts matches directly without stripping "(Carbon)"
        let orchRes = catalog.resolvedSelection(model: "Orchestrator (Carbon)", effort: nil)
        XCTAssertEqual(orchRes.model?.id, "orchestrator-carbon")
    }

    func testResolvedSelectionMatchesColonEffortAndProviderDisambiguation() {
        let catalog = SessionModelsResponse(
            currentModel: "subswap-opencode-go/deepseek-v4.1-flash",
            currentEffort: "high",
            canSwitchModel: true,
            canSwitchEffort: true,
            requiresIdle: false,
            models: [
                SessionModelOption(
                    id: "subswap-opencode-go/deepseek-v4.1-flash",
                    label: "deepseek-v4.1-flash",
                    efforts: ["off", "low", "medium", "high", "max"],
                    provider: "subswap-opencode-go"
                ),
                SessionModelOption(
                    id: "llm-gateway/deepseek-v4.1-flash",
                    label: "deepseek-v4.1-flash",
                    efforts: ["off", "low", "high"],
                    provider: "llm-gateway"
                ),
            ],
            efforts: ["off", "low", "medium", "high", "max"]
        )

        let colonRes = catalog.resolvedSelection(
            model: "subswap-opencode-go/deepseek-v4.1-flash:max",
            effort: nil
        )
        XCTAssertEqual(colonRes.model?.id, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(colonRes.effort, "max")

        // Ambiguous unqualified name falls back to catalog.currentModel
        let ambigRes = catalog.resolvedSelection(model: "deepseek-v4.1-flash", effort: nil)
        XCTAssertEqual(ambigRes.model?.id, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(ambigRes.effort, "high")
    }

    func testSessionModelOptionDecodesDefaultEffort() throws {
        let json = """
        {
          "current_model": "gemini-4-neon",
          "current_effort": "medium",
          "can_switch_model": true,
          "can_switch_effort": true,
          "models": [
            {"id": "gemini-4-neon", "label": "Gemini 4 Neon", "efforts": ["low", "medium", "high", "xhigh"], "default_effort": "medium"}
          ]
        }
        """.data(using: .utf8)!
        let catalog = try JSONDecoder().decode(SessionModelsResponse.self, from: json)
        XCTAssertEqual(catalog.defaultEffortForModel("gemini-4-neon"), "medium")
        XCTAssertEqual(catalog.defaultEffortForModel("gemini-4-neon-high"), "medium")
    }

    @MainActor
    func testNewSessionSnapshotHydratesModelFromCatalogFallback() throws {
        let store = ConversationStore(sessionKey: "antigravity:abcd1234", client: nil, live: true, hostID: "host-1")
        let snapshotJSON = """
        {
          "version": 1,
          "kind": "snapshot",
          "resume": "tail",
          "generation": 1,
          "oldest_seq": 0,
          "newest_seq": 0,
          "has_more": false,
          "total": 0,
          "live": true,
          "attention": "none",
          "model_catalog": {
            "current_model": "gemini-4-neon",
            "current_effort": "medium",
            "can_switch_model": true,
            "can_switch_effort": true,
            "models": [
              {"id": "gemini-4-neon", "label": "Gemini 4 Neon", "efforts": ["low", "medium", "high"]},
              {"id": "gemini-4-hydrogen", "label": "Gemini 4 Hydrogen", "efforts": ["medium", "high"]}
            ],
            "efforts": ["low", "medium", "high"]
          },
          "messages": []
        }
        """.data(using: .utf8)!
        let watch = try JSONDecoder().decode(SessionMessagesResponse.self, from: snapshotJSON)
        store.applySnapshot(watch)
        XCTAssertEqual(store.sessionModel, "gemini-4-neon")
        XCTAssertEqual(store.sessionReasoningLevel, "medium")
        XCTAssertEqual(store.modelCatalog?.models.count, 2)

        // A second brand-new session on the same (hostID, runtime) gets the cached
        // catalog on frame 0 before any snapshot arrives.
        let secondNewStore = ConversationStore(sessionKey: "antigravity:ef567890", client: nil, live: true, hostID: "host-1")
        XCTAssertEqual(secondNewStore.modelCatalog?.models.count, 2)
        XCTAssertEqual(secondNewStore.sessionModel, "gemini-4-neon")
        XCTAssertEqual(secondNewStore.sessionReasoningLevel, "medium")
    }

    @MainActor
    func testOfflineModelSwitchPersistsSurvivesStaleSnapshotAndConverges() async throws {
        ModelPreferenceStore.shared.resetForTesting()
        defer { ModelPreferenceStore.shared.resetForTesting() }

        let store = ConversationStore(sessionKey: "pi:offline-1", client: nil, live: true, hostID: "host-offline")
        let staleJSON = """
        {
          "version": 1,
          "kind": "snapshot",
          "resume": "tail",
          "generation": 1,
          "oldest_seq": 0,
          "newest_seq": 0,
          "has_more": false,
          "total": 0,
          "live": true,
          "attention": "working",
          "model": "subswap-codex/gpt-6.3-astra",
          "reasoning_level": "high",
          "model_catalog": {
            "current_model": "subswap-codex/gpt-6.3-astra",
            "current_effort": "high",
            "can_switch_model": true,
            "can_switch_effort": true,
            "models": [
              {"id": "subswap-codex/gpt-6.3-astra", "label": "GPT-6.3 Astra", "efforts": ["low", "high", "xhigh"]},
              {"id": "subswap-codex/gpt-6.2-sol", "label": "GPT-6.2 Sol", "efforts": ["low", "high", "xhigh"]}
            ],
            "efforts": ["low", "high", "xhigh"]
          },
          "messages": []
        }
        """.data(using: .utf8)!
        let staleWatch = try JSONDecoder().decode(SessionMessagesResponse.self, from: staleJSON)
        store.applySnapshot(staleWatch)
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.3-astra")

        // Offline switch: must commit locally immediately without throwing.
        try await store.setSessionModel(model: "subswap-codex/gpt-6.2-sol", effort: "xhigh")
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertEqual(store.sessionReasoningLevel, "xhigh")
        XCTAssertNotNil(ModelPreferenceStore.shared.pendingSwitch(hostID: "host-offline", sessionKey: "pi:offline-1"))

        // Stale server snapshot arriving while pending must NOT revert the user's choice.
        store.applySnapshot(staleWatch)
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertEqual(store.sessionReasoningLevel, "xhigh")

        // Legacy busy error from host stays staged locally without throwing or rolling back.
        var attempts = 0
        store.setModelRequestForTesting = { _ in
            attempts += 1
            if attempts == 1 {
                throw RemoteCallError(code: "busy", message: "session is currently working", hint: "")
            }
            return SessionSetModelResponse(
                ok: true,
                model: "subswap-codex/gpt-6.2-sol",
                reasoningLevel: "xhigh",
                applied: "immediate"
            )
        }
        try await store.setSessionModel(model: "subswap-codex/gpt-6.2-sol", effort: "xhigh")
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertNotNil(ModelPreferenceStore.shared.pendingSwitch(hostID: "host-offline", sessionKey: "pi:offline-1"))

        // Flush on idle/reconnect converges cleanly and clears pending switch.
        await store.flushPendingModelSwitchIfNeeded()
        XCTAssertEqual(attempts, 2)
        XCTAssertNil(ModelPreferenceStore.shared.pendingSwitch(hostID: "host-offline", sessionKey: "pi:offline-1"))
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertEqual(store.sessionReasoningLevel, "xhigh")

        // Permanent semantic rejection rolls back UI and throws.
        store.setModelRequestForTesting = { _ in
            throw RemoteCallError(code: "usage_error", message: "reasoning level 'ultra' is not supported", hint: "")
        }
        do {
            try await store.setSessionModel(model: "subswap-codex/gpt-6.2-sol", effort: "ultra")
            XCTFail("Expected permanent usage_error to throw")
        } catch {
            XCTAssertEqual(store.sessionReasoningLevel, "xhigh")
            XCTAssertNil(ModelPreferenceStore.shared.pendingSwitch(hostID: "host-offline", sessionKey: "pi:offline-1"))
        }
    }
}
