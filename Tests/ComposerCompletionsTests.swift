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

        // A second brand-new session on the same (hostID, runtime) reuses the
        // catalog options on frame 0 but never inherits the first session's
        // cached model/effort selection.
        let secondNewStore = ConversationStore(sessionKey: "antigravity:ef567890", client: nil, live: true, hostID: "host-1")
        XCTAssertEqual(secondNewStore.modelCatalog?.models.count, 2)
        XCTAssertNil(secondNewStore.modelCatalog?.currentModel)
        XCTAssertNil(secondNewStore.modelCatalog?.currentEffort)
        XCTAssertNil(secondNewStore.sessionModel)
        XCTAssertNil(secondNewStore.sessionReasoningLevel)
    }

    @MainActor
    func testPersistedCatalogEntriesStripForeignSessionSelection() throws {
        let suite = "composer-model-cache-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldCatalog = SessionModelsResponse(
            currentModel: "subswap-codex/gpt-6.3-astra",
            currentEffort: "high",
            canSwitchModel: true,
            canSwitchEffort: true,
            models: [
                SessionModelOption(id: "subswap-codex/gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "high"]),
                SessionModelOption(id: "deepseek-v4.1-flash", label: "DeepSeek V4.1 Flash", efforts: ["high", "max"]),
            ],
            efforts: ["low", "high", "max"]
        )
        let data = try JSONEncoder().encode(["host-a::pi": oldCatalog])
        defaults.set(data, forKey: "corral.model_catalog_cache.v1")

        let store = ModelPreferenceStore(defaults: defaults)
        let loaded = try XCTUnwrap(store.loadCatalog(hostID: "host-a", runtime: "pi"))
        XCTAssertEqual(loaded.models.count, 2)
        XCTAssertNil(loaded.currentModel)
        XCTAssertNil(loaded.currentEffort)

        let reloaded = ModelPreferenceStore(defaults: defaults)
        let persisted = try XCTUnwrap(reloaded.loadCatalog(hostID: "host-a", runtime: "pi"))
        XCTAssertNil(persisted.currentModel)
        XCTAssertNil(persisted.currentEffort)
    }

    @MainActor
    func testCachedAstraNeverLeaksAndLateConfirmedDeepSeekMaxConverges() async throws {
        ModelPreferenceStore.shared.resetForTesting()
        defer { ModelPreferenceStore.shared.resetForTesting() }
        let catalog = SessionModelsResponse(
            currentModel: "subswap-codex/gpt-6.3-astra",
            currentEffort: "high",
            canSwitchModel: true,
            canSwitchEffort: true,
            models: [
                SessionModelOption(id: "subswap-codex/gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "high", "xhigh"]),
                SessionModelOption(id: "subswap-opencode-go/deepseek-v4.1-flash", label: "DeepSeek V4.1 Flash", efforts: ["high", "max"]),
            ],
            efforts: ["low", "high", "xhigh", "max"]
        )
        ModelPreferenceStore.shared.saveCatalog(catalog, hostID: "host-model", runtime: "pi")

        let store = ConversationStore(sessionKey: "pi:new-session", client: nil, live: true, hostID: "host-model")
        XCTAssertEqual(store.modelCatalog?.models.count, 2)
        XCTAssertNil(store.sessionModel)
        XCTAssertNil(store.sessionReasoningLevel)
        XCTAssertNil(store.modelCatalog?.currentModel)
        XCTAssertNil(store.modelCatalog?.currentEffort)

        // Initial watch snapshot still has no session model evidence.
        let emptySnapshot = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": null, "reasoning_level": null,
         "model_catalog": {"current_model": null, "current_effort": null,
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high","xhigh"]},
                     {"id":"subswap-opencode-go/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","efforts":["high","max"]}],
          "efforts": ["low","high","xhigh","max"]}}
        """.utf8))
        var modelCalls = 0
        store.modelsRequestForTesting = { params in
            XCTAssertEqual(params["key"] as? String, "pi:new-session")
            modelCalls += 1
            if modelCalls == 1 {
                return SessionModelsResponse(
                    currentModel: "subswap-opencode-go/deepseek-v4.1-flash",
                    currentEffort: "max",
                    canSwitchModel: true, canSwitchEffort: true,
                    models: catalog.models, efforts: catalog.efforts
                )
            }
            return SessionModelsResponse(
                currentModel: "subswap-codex/gpt-6.3-astra",
                currentEffort: "xhigh",
                canSwitchModel: true, canSwitchEffort: true,
                models: catalog.models, efforts: catalog.efforts
            )
        }
        store.applySnapshot(emptySnapshot)
        XCTAssertNil(store.sessionModel)
        for _ in 0..<2_000 where store.sessionModel != "subswap-opencode-go/deepseek-v4.1-flash" {
            await Task.yield()
        }
        XCTAssertEqual(modelCalls, 1)
        XCTAssertEqual(store.sessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.sessionReasoningLevel, "max")
        XCTAssertEqual(store.observedSessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.observedSessionReasoningLevel, "max")
        XCTAssertEqual(store.modelCatalog?.currentModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.modelCatalog?.currentEffort, "max")
        // Reusable cache still contains options only, never DeepSeek/Astra selection.
        XCTAssertNil(ModelPreferenceStore.shared.loadCatalog(hostID: "host-model", runtime: "pi")?.currentModel)

        // Switch to Astra at a different effort and converge from the keyed RPC.
        store.setModelRequestForTesting = { _ in
            SessionSetModelResponse(ok: true, model: "subswap-codex/gpt-6.3-astra", reasoningLevel: "xhigh", applied: "immediate")
        }
        try await store.setSessionModel(model: "subswap-codex/gpt-6.3-astra", effort: "xhigh")
        for _ in 0..<2_000 where store.sessionModel != "subswap-codex/gpt-6.3-astra" || modelCalls < 2 {
            await Task.yield()
        }
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.sessionReasoningLevel, "xhigh")
        XCTAssertEqual(store.modelCatalog?.currentModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.modelCatalog?.currentEffort, "xhigh")
        XCTAssertGreaterThanOrEqual(modelCalls, 2)
    }

    @MainActor
    func testWatchClearsStaleSelectionWhileStreamWithoutModelPreservesIt() async throws {
        let store = ConversationStore(sessionKey: "pi:watch-clear", client: nil, live: true, hostID: "host-watch")
        let astra = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "high",
         "model_catalog": {"current_model": "subswap-codex/gpt-6.3-astra", "current_effort": "high",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high"]}],
          "efforts": ["low","high"]}}
        """.utf8))
        store.applySnapshot(astra)
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.sessionReasoningLevel, "high")

        // A fresh watch with explicit null clears stale observed values.
        let cleared = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": null, "reasoning_level": null,
         "model_catalog": {"current_model": null, "current_effort": null,
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high"]}],
          "efforts": ["low","high"]}}
        """.utf8))
        store.applySnapshot(cleared)
        XCTAssertNil(store.sessionModel)
        XCTAssertNil(store.sessionReasoningLevel)
        XCTAssertNil(store.modelCatalog?.currentModel)

        let deepseek = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-opencode-go/deepseek-v4.1-flash", "reasoning_level": "max",
         "model_catalog": {"current_model": "subswap-opencode-go/deepseek-v4.1-flash", "current_effort": "max",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-opencode-go/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","efforts":["high","max"]}],
          "efforts": ["high","max"]}}
        """.utf8))
        store.applySnapshot(deepseek)
        // A stream push without model fields must preserve the observed choice.
        await store.handle(RemoteEvent(channel: "session:pi:watch-clear", data: [
            "kind": "stream", "session": "pi:watch-clear", "stream_id": "s1", "op": "replace",
            "rev": 1, "text": "hello", "complete": false,
        ]))
        XCTAssertEqual(store.sessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.sessionReasoningLevel, "max")

        // Observed model change without new effort evidence must not carry old effort.
        let changedModel = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": null}
        """.utf8))
        store.applySnapshot(changedModel)
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertNil(store.sessionReasoningLevel)
    }

    @MainActor
    func testLiveSwitchKeepsPendingAndIgnoresStaleRefreshResponse() async throws {
        let store = ConversationStore(sessionKey: "pi:live-switch", client: nil, live: true, hostID: "host-live")
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "high",
         "model_catalog": {"current_model": "subswap-codex/gpt-6.3-astra", "current_effort": "high",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high","xhigh"]},
                     {"id":"subswap-opencode-go/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","efforts":["high","max"]}],
          "efforts": ["low","high","xhigh","max"]}}
        """.utf8))
        store.applySnapshot(initial)

        var modelCalls = 0
        store.modelsRequestForTesting = { _ in
            modelCalls += 1
            if modelCalls == 1 {
                try? await Task.sleep(for: .milliseconds(120))
                return SessionModelsResponse(
                    currentModel: "subswap-codex/gpt-6.3-astra", currentEffort: "high",
                    canSwitchModel: true, canSwitchEffort: true,
                    models: [
                        SessionModelOption(id: "subswap-codex/gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "high", "xhigh"]),
                        SessionModelOption(id: "subswap-opencode-go/deepseek-v4.1-flash", label: "DeepSeek V4.1 Flash", efforts: ["high", "max"]),
                    ]
                )
            }
            return SessionModelsResponse(
                currentModel: "subswap-opencode-go/deepseek-v4.1-flash", currentEffort: "max",
                canSwitchModel: true, canSwitchEffort: true,
                models: [
                    SessionModelOption(id: "subswap-codex/gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "high", "xhigh"]),
                    SessionModelOption(id: "subswap-opencode-go/deepseek-v4.1-flash", label: "DeepSeek V4.1 Flash", efforts: ["high", "max"]),
                ]
            )
        }
        // Start an old in-flight refresh that will answer Astra after the switch.
        store.refreshModelState(force: true)
        for _ in 0..<1_000 where modelCalls == 0 { await Task.yield() }

        store.setModelRequestForTesting = { _ in
            try? await Task.sleep(for: .milliseconds(120))
            return SessionSetModelResponse(ok: true, model: "subswap-opencode-go/deepseek-v4.1-flash", reasoningLevel: "max", applied: "immediate")
        }
        let switchTask = Task { try await store.setSessionModel(model: "subswap-opencode-go/deepseek-v4.1-flash", effort: "max") }
        for _ in 0..<1_000 where store.sessionModel != "subswap-opencode-go/deepseek-v4.1-flash" {
            await Task.yield()
        }
        // Pending desired is an internal offline target; the observed badge
        // and an artificial stale snapshot applied before confirmation stay Astra.
        XCTAssertEqual(store.sessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.sessionReasoningLevel, "max")
        store.applySnapshot(initial)
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.observedSessionReasoningLevel, "high")
        XCTAssertEqual(store.sessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.sessionReasoningLevel, "max")
        try await switchTask.value
        // Wait past the old refresh response and allow the post-switch refresh.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.observedSessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.observedSessionReasoningLevel, "max")
        XCTAssertEqual(store.sessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.sessionReasoningLevel, "max")
        XCTAssertEqual(store.modelCatalog?.currentModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.modelCatalog?.currentEffort, "max")
    }

    @MainActor
    func testDeferredSwitchClearsLocalTargetButKeepsObservedBadgeUntilHostConfirms() async throws {
        let store = ConversationStore(sessionKey: "pi:deferred-badge", client: nil, live: true, hostID: "host-deferred")
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "high",
         "model_catalog": {"current_model": "subswap-codex/gpt-6.3-astra", "current_effort": "high",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high","xhigh"]},
                     {"id":"subswap-opencode-go/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","efforts":["high","max"]}],
          "efforts": ["low","high","xhigh","max"]}}
        """.utf8))
        store.applySnapshot(initial)
        store.setModelRequestForTesting = { _ in
            SessionSetModelResponse(ok: true, model: "subswap-opencode-go/deepseek-v4.1-flash", reasoningLevel: "max", applied: "deferred")
        }
        try await store.setSessionModel(model: "subswap-opencode-go/deepseek-v4.1-flash", effort: "max")
        // Deferred acceptance clears the local target but never claims the host
        // has observed DeepSeek yet.
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.observedSessionReasoningLevel, "high")
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.modelCatalog?.currentModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertNil(ModelPreferenceStore.shared.pendingSwitch(hostID: "host-deferred", sessionKey: "pi:deferred-badge"))

        // When the idle host snapshot confirms the applied switch, observed updates.
        let confirmed = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-opencode-go/deepseek-v4.1-flash", "reasoning_level": "max",
         "model_catalog": {"current_model": "subswap-opencode-go/deepseek-v4.1-flash", "current_effort": "max",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high","xhigh"]},
                     {"id":"subswap-opencode-go/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","efforts":["high","max"]}],
          "efforts": ["low","high","xhigh","max"]}}
        """.utf8))
        store.applySnapshot(confirmed)
        XCTAssertEqual(store.observedSessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.observedSessionReasoningLevel, "max")
    }

    @MainActor
    func testKeyedRPCNilSelectionClearsStaleObservedAndRetriesBounded() async throws {
        let store = ConversationStore(sessionKey: "pi:nil-selection", client: nil, live: true, hostID: "host-nil")
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "high"}
        """.utf8))
        store.applySnapshot(initial)
        var calls = 0
        store.modelsRequestForTesting = { _ in
            calls += 1
            if calls == 1 {
                return SessionModelsResponse(
                    currentModel: nil, currentEffort: nil,
                    canSwitchModel: true, canSwitchEffort: true,
                    models: [SessionModelOption(id: "subswap-codex/gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "high"])],
                    efforts: ["low", "high"]
                )
            }
            XCTAssertNil(store.observedSessionModel)
            XCTAssertNil(store.observedSessionReasoningLevel)
            return SessionModelsResponse(
                currentModel: "subswap-codex/gpt-6.3-astra", currentEffort: "high",
                canSwitchModel: true, canSwitchEffort: true,
                models: [SessionModelOption(id: "subswap-codex/gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "high"])],
                efforts: ["low", "high"]
            )
        }
        store.refreshModelState(force: true)
        for _ in 0..<40 where store.observedSessionModel != "subswap-codex/gpt-6.3-astra" || calls < 2 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(calls, 2)
        XCTAssertLessThanOrEqual(calls, 4)
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.observedSessionReasoningLevel, "high")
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

    @MainActor
    func testImmediateOKWithoutModelRetainsObservedUntilKeyedRefresh() async throws {
        let store = ConversationStore(sessionKey: "pi:ok-no-model", client: nil, live: true, hostID: "host-ok")
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "high",
         "model_catalog": {"current_model": "subswap-codex/gpt-6.3-astra", "current_effort": "high",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high"]},
                     {"id":"subswap-opencode-go/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","efforts":["high","max"]}],
          "efforts": ["low","high","max"]}}
        """.utf8))
        store.applySnapshot(initial)
        store.setModelRequestForTesting = { _ in
            SessionSetModelResponse(ok: true, model: nil, reasoningLevel: nil, applied: "immediate")
        }
        store.modelsRequestForTesting = { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return SessionModelsResponse(
                currentModel: "subswap-opencode-go/deepseek-v4.1-flash", currentEffort: "max",
                canSwitchModel: true, canSwitchEffort: true,
                models: [
                    SessionModelOption(id: "subswap-codex/gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "high"]),
                    SessionModelOption(id: "subswap-opencode-go/deepseek-v4.1-flash", label: "DeepSeek V4.1 Flash", efforts: ["high", "max"]),
                ],
                efforts: ["low", "high", "max"]
            )
        }
        try await store.setSessionModel(model: "subswap-opencode-go/deepseek-v4.1-flash", effort: "max")
        // No confirmed model evidence: retain prior observed pair, never attribute
        // the requested target or its effort to the observed session choice.
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.observedSessionReasoningLevel, "high")
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.modelCatalog?.currentModel, "subswap-codex/gpt-6.3-astra")

        for _ in 0..<20 where store.observedSessionModel != "subswap-opencode-go/deepseek-v4.1-flash" {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(store.observedSessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.observedSessionReasoningLevel, "max")
    }

    @MainActor
    func testNewerWatchEvidenceSurvivesPermanentSwitchRejection() async throws {
        let store = ConversationStore(sessionKey: "pi:reject-newer", client: nil, live: true, hostID: "host-reject")
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "high"}
        """.utf8))
        store.applySnapshot(initial)
        store.setModelRequestForTesting = { _ in
            try? await Task.sleep(for: .milliseconds(120))
            throw RemoteCallError(code: "usage_error", message: "unsupported", hint: "")
        }
        let switchTask = Task {
            try await store.setSessionModel(model: "subswap-opencode-go/deepseek-v4.1-flash", effort: "max")
        }
        for _ in 0..<1_000 where store.sessionModel != "subswap-opencode-go/deepseek-v4.1-flash" {
            await Task.yield()
        }
        let newer = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.2-sol", "reasoning_level": "low",
         "model_catalog": {"current_model": "subswap-codex/gpt-6.2-sol", "current_effort": "low",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.2-sol","label":"GPT-6.2 Sol","efforts":["low","high"]}],
          "efforts": ["low","high"]}}
        """.utf8))
        store.applySnapshot(newer)
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertEqual(store.observedSessionReasoningLevel, "low")
        do {
            try await switchTask.value
            XCTFail("Expected permanent usage_error to throw")
        } catch {}
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertEqual(store.observedSessionReasoningLevel, "low")
        XCTAssertEqual(store.sessionModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertEqual(store.sessionReasoningLevel, "low")
        XCTAssertEqual(store.modelCatalog?.currentModel, "subswap-codex/gpt-6.2-sol")
        XCTAssertEqual(store.modelCatalog?.currentEffort, "low")
    }

    @MainActor
    func testWatchDoesNotMixCatalogEffortFromAnotherModel() throws {
        let store = ConversationStore(sessionKey: "pi:catalog-mismatch", client: nil, live: true, hostID: "host-mismatch")
        let mismatched = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "explicit/model", "reasoning_level": null,
         "model_catalog": {"current_model": "other/model", "current_effort": "max",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"explicit/model","label":"Explicit","efforts":["low","high"]},
                     {"id":"other/model","label":"Other","efforts":["high","max"]}],
          "efforts": ["low","high","max"]}}
        """.utf8))
        store.applySnapshot(mismatched)
        XCTAssertEqual(store.observedSessionModel, "explicit/model")
        XCTAssertNil(store.observedSessionReasoningLevel)

        let nullModel = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": null, "reasoning_level": "high",
         "model_catalog": {"current_model": "other/model", "current_effort": "max",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"other/model","label":"Other","efforts":["high","max"]}],
          "efforts": ["high","max"]}}
        """.utf8))
        store.applySnapshot(nullModel)
        XCTAssertNil(store.observedSessionModel)
        XCTAssertNil(store.observedSessionReasoningLevel)
    }

    func testCatalogAwareFormatterUsesCanonicalLabelAndSuppressesEffortlessModels() {
        let catalog = SessionModelsResponse(
            currentModel: "gemini-pro-orchestrator-neon",
            currentEffort: nil,
            canSwitchModel: true,
            canSwitchEffort: true,
            models: [
                SessionModelOption(id: "gemini-pro-orchestrator-neon", label: "Orchestrator (Neon)", efforts: []),
                SessionModelOption(id: "gemini-4-neon", label: "Gemini Neon", efforts: ["low", "medium", "high"]),
            ],
            efforts: []
        )
        let orch = ComposerModelFormatter.parts(
            model: "gemini-pro-orchestrator-neon",
            reasoningLevel: "high",
            catalog: catalog
        )
        XCTAssertEqual(orch, ComposerModelParts(model: "Orchestrator (Neon)", effort: nil))

        let neon = ComposerModelFormatter.parts(
            model: "gemini-4-neon",
            reasoningLevel: "high",
            catalog: catalog
        )
        XCTAssertEqual(neon, ComposerModelParts(model: "Gemini Neon", effort: "High"))
    }

    @MainActor
    func testLiveModelPushEventUpdatesObservedModelAndClearsStaleEffort() async throws {
        let store = ConversationStore(
            sessionKey: "antigravity:live-push-test",
            client: nil,
            live: true,
            hostID: "host-live-push"
        )
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "gemini-4-neon", "reasoning_level": "high",
         "model_catalog": {"current_model": "gemini-4-neon", "current_effort": "high",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [
            {"id":"gemini-pro-orchestrator-neon","label":"Orchestrator (Neon)","efforts":[]},
            {"id":"gemini-4-neon","label":"Gemini Neon","efforts":["low","medium","high"]}
          ],
          "efforts": ["low","medium","high"]}}
        """.utf8))
        store.applySnapshot(initial)
        XCTAssertEqual(store.observedSessionModel, "gemini-4-neon")
        XCTAssertEqual(store.observedSessionReasoningLevel, "high")

        let evt = RemoteEvent(
            channel: "session:antigravity:live-push-test",
            data: [
                "kind": "model",
                "session": "antigravity:live-push-test",
                "model": "gemini-pro-orchestrator-neon",
                "reasoning_level": NSNull(),
            ]
        )
        await store.handle(evt)
        XCTAssertEqual(store.observedSessionModel, "gemini-pro-orchestrator-neon")
        XCTAssertNil(store.observedSessionReasoningLevel)
        XCTAssertEqual(
            ComposerModelFormatter.parts(
                model: store.observedSessionModel,
                reasoningLevel: store.observedSessionReasoningLevel,
                catalog: store.modelCatalog
            ),
            ComposerModelParts(model: "Orchestrator (Neon)", effort: nil)
        )
    }

    @MainActor
    func testStaleAliasNeverAllowsProvisionalToOverwriteCanonicalSession() throws {
        let store = SessionListStore()
                let canonical = try JSONDecoder().decode(SessionSummary.self, from: Data("""
        {"key":"antigravity:769a1150-ed3d-4e59-824b-58f839ebd08b","id":"769a1150-ed3d-4e59-824b-58f839ebd08b",
         "short_id":"769a1150","corral_id":"antigravity:cz0nbb4k","runtime":"antigravity",
         "title":"🎨 设置新图标","cwd":"/tmp/Forenote","live":true,"size_kb":400}
        """.utf8))
        let provisional = try JSONDecoder().decode(SessionSummary.self, from: Data("""
        {"key":"antigravity:8616f7a7","id":"8616f7a7","short_id":"8616f7a7","corral_id":"",
         "runtime":"antigravity","title":"Antigravity · 新会话","cwd":"/tmp/Forenote",
         "live":true,"size_kb":0}
        """.utf8))
        // Seed a bogus alias mapping the provisional key onto the canonical key.
        store.updateSessions([canonical])
        _ = store.applyAliases(["antigravity:8616f7a7": canonical.key])
        // When the host returns both sessions, the stale alias must be evicted and the
        // canonical session must retain its title and Corral ID.
        store.updateSessions([canonical, provisional])
        let resolved = store.session(for: canonical.key)
        XCTAssertEqual(resolved?.title, "🎨 设置新图标")
        XCTAssertEqual(resolved?.corralID, "antigravity:cz0nbb4k")
        XCTAssertEqual(resolved?.id, canonical.id)
    }

    // MARK: - Cross-Repo Wire Contract & Three Core Invariants

    @MainActor
    func testInvariantMonotonicIdentityNeverDowngradesCanonicalSession() throws {
        let store = SessionListStore()
        let canonical = try JSONDecoder().decode(SessionSummary.self, from: Data("""
        {"key":"antigravity:769a1150-ed3d-4e59-824b-58f839ebd08b","id":"769a1150-ed3d-4e59-824b-58f839ebd08b",
         "short_id":"769a1150","corral_id":"antigravity:cz0nbb4k","runtime":"antigravity",
         "title":"Contract Canonical Session","cwd":"/tmp/proj","live":true,"size_kb":400}
        """.utf8))
        let emptyShell = try JSONDecoder().decode(SessionSummary.self, from: Data("""
        {"key":"antigravity:769a1150-ed3d-4e59-824b-58f839ebd08b","id":"769a1150-ed3d-4e59-824b-58f839ebd08b",
         "short_id":"769a1150","corral_id":"","runtime":"antigravity",
         "title":"Antigravity · 新会话","cwd":"/tmp/proj","live":true,"size_kb":0}
        """.utf8))

        store.updateSessions([canonical])
        // Even a direct update with the same key carrying empty corral_id and zero size_kb
        // must not strip the canonical session's Corral ID or real title.
        store.updateSessions([emptyShell])
        let resolved = store.session(for: canonical.key)
        XCTAssertEqual(resolved?.corralID, "antigravity:cz0nbb4k")
        XCTAssertEqual(resolved?.title, "Contract Canonical Session")
    }

    func testInvariantModelEffortConsistencyAcrossRuntimes() throws {
        let multiCatalog = try JSONDecoder().decode(SessionModelsResponse.self, from: Data("""
        {
          "runtime": "codex",
          "models": [
            {"id": "gpt-5.4", "label": "GPT-5.4", "efforts": ["low", "medium", "high"]},
            {"id": "gpt-5-mini", "label": "GPT-5 Mini", "efforts": []}
          ],
          "can_switch_model": true,
          "can_switch_effort": true
        }
        """.utf8))

        // Unsupported effort on an effortless model must be stripped to nil.
        XCTAssertEqual(
            ComposerModelFormatter.parts(model: "gpt-5-mini", reasoningLevel: "high", catalog: multiCatalog),
            ComposerModelParts(model: "GPT-5 Mini", effort: nil)
        )
        // Out-of-catalog effort on a model with explicit efforts must be stripped to nil.
        XCTAssertEqual(
            ComposerModelFormatter.parts(model: "gpt-5.4", reasoningLevel: "ultra", catalog: multiCatalog),
            ComposerModelParts(model: "GPT-5.4", effort: nil)
        )
        // Valid catalog effort must be preserved.
        XCTAssertEqual(
            ComposerModelFormatter.parts(model: "gpt-5.4", reasoningLevel: "high", catalog: multiCatalog),
            ComposerModelParts(model: "GPT-5.4", effort: "High")
        )
    }

    func testCrossRepoWireContractV1Deserialization() throws {
        // Load the shared Wire JSON contract fixture synchronized with Corral/cli.
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/wire_contract_v1.json")
        let data = try Data(contentsOf: fixtureURL)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "wire_contract_v1.json must be a JSON object"
        )
        XCTAssertEqual(root["schema_version"] as? Int, 1)

        let decoder = JSONDecoder()

        // 1. SessionsListResponse (`sessions` + `aliases`)
        let listObj = try XCTUnwrap(root["sessions_list"])
        let listData = try JSONSerialization.data(withJSONObject: listObj)
        let listResp = try decoder.decode(SessionsListResponse.self, from: listData)
        XCTAssertEqual(listResp.sessions.count, 1)
        XCTAssertEqual(listResp.sessions[0].key, "antigravity:769a1150-ed3d-4e59-824b-58f839ebd08b")
        XCTAssertEqual(listResp.sessions[0].corralID, "antigravity:cz0nbb4k")
        XCTAssertEqual(
            listResp.aliases?["antigravity:deadbeef"],
            "antigravity:769a1150-ed3d-4e59-824b-58f839ebd08b"
        )

        // 2. SessionMessagesResponse (`model`, `reasoning_level`, `model_catalog`)
        let msgObj = try XCTUnwrap(root["session_messages"])
        let msgData = try JSONSerialization.data(withJSONObject: msgObj)
        let msgResp = try decoder.decode(SessionMessagesResponse.self, from: msgData)
        XCTAssertEqual(msgResp.model, "gemini-pro-orchestrator-neon")
        XCTAssertNil(msgResp.reasoningLevel)
        XCTAssertEqual(msgResp.modelCatalog?.runtime, "antigravity")
        XCTAssertEqual(msgResp.modelCatalog?.models.count, 2)

        // 3. ConversationEventPayload (`kind: "model"` push event)
        let pushObj = try XCTUnwrap(root["model_push_event"])
        let pushData = try JSONSerialization.data(withJSONObject: pushObj)
        let pushEvt = try decoder.decode(ConversationEventPayload.self, from: pushData)
        XCTAssertEqual(pushEvt.kind, "model")
        XCTAssertEqual(pushEvt.session, "antigravity:769a1150-ed3d-4e59-824b-58f839ebd08b")
        XCTAssertEqual(pushEvt.model, "gemini-pro-orchestrator-neon")
        XCTAssertNil(pushEvt.reasoningLevel)
        XCTAssertEqual(pushEvt.modelCatalog?.models.first?.id, "gemini-pro-orchestrator-neon")
        XCTAssertEqual(pushEvt.modelCatalog?.models.first?.efforts, [])
    }

    func testSkillFilterRanksSegmentMatchesBeforeDescriptionsAndSupportsInitials() {
        let skills = [
            ComposerSkillItem(name: "agents-md-edit", description: "Update AGENTS.md; for docs use repomem-sync"),
            ComposerSkillItem(name: "repomem-compact", description: "Compact cards; not for repomem-sync"),
            ComposerSkillItem(name: "repomem-sync", description: "Capture session decisions into memory"),
            ComposerSkillItem(name: "repomem-xray", description: "Onboard repo; do not use for repomem-sync"),
            ComposerSkillItem(name: "corral-smartlist", description: "Smart session list"),
            ComposerSkillItem(name: "product-demo", description: "Record product walkthrough demos"),
            ComposerSkillItem(name: "version-bump", description: "Bump release versions"),
            ComposerSkillItem(name: "macos-window-screenshot", description: "Capture macOS windows"),
            ComposerSkillItem(name: "apple-app-icon-pack", description: "Design Apple app icons"),
        ]

        let syncNames = ComposerSkillFilter.filter(skills, query: "sync", limit: 20).map(\.name)
        XCTAssertEqual(syncNames, ["repomem-sync", "agents-md-edit", "repomem-compact", "repomem-xray"])

        let rsNames = ComposerSkillFilter.filter(skills, query: "rs", limit: 20).map(\.name)
        XCTAssertEqual(rsNames, ["repomem-sync", "version-bump"])
        XCTAssertFalse(rsNames.contains("corral-smartlist"))
        XCTAssertFalse(rsNames.contains("product-demo"))

        XCTAssertEqual(ComposerSkillFilter.filter(skills, query: "rsy", limit: 20).map(\.name), ["repomem-sync"])
        XCTAssertEqual(ComposerSkillFilter.filter(skills, query: "r-s", limit: 20).map(\.name), ["repomem-sync"])
        XCTAssertEqual(ComposerSkillFilter.filter(skills, query: "re-sy", limit: 20).map(\.name), ["repomem-sync"])
        XCTAssertEqual(ComposerSkillFilter.filter(skills, query: "mws", limit: 20).first?.name, "macos-window-screenshot")
        XCTAssertEqual(ComposerSkillFilter.filter(skills, query: "ms", limit: 20).first?.name, "macos-window-screenshot")
        XCTAssertEqual(ComposerSkillFilter.filter(skills, query: "aa", limit: 20).first?.name, "apple-app-icon-pack")

        // Empty query preserves input order up to limit.
        XCTAssertEqual(ComposerSkillFilter.filter(skills, query: "", limit: 2).map(\.name), ["agents-md-edit", "repomem-compact"])

        // Full tier precedence (0...8) + camelCase segmentation.
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "sync", description: "", query: "sync"), 0)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "sync-tool", description: "", query: "sync"), 1)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "repomem-sync", description: "", query: "sync"), 2)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "repomem-syncing", description: "", query: "sync"), 3)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "repomem-sync", description: "", query: "rs"), 4)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "macos-window-screenshot", description: "", query: "mw"), 5)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "macos-window-screenshot", description: "", query: "ms"), 6)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "repomem-sync", description: "", query: "rsy"), 6)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "repomem-sync", description: "", query: "r-s"), 6)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "repomem-sync", description: "", query: "re-sy"), 6)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "version-bump", description: "", query: "rs"), 7)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "agents-md-edit", description: "Use repomem-sync", query: "sync"), 8)
        XCTAssertNil(ComposerSkillFilter.matchTier(name: "corral-smartlist", description: "", query: "rs"))
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "mySkillTool", description: "", query: "mst"), 4)
        XCTAssertEqual(ComposerSkillFilter.matchTier(name: "alpha", description: "", query: ""), 0)
    }

    @MainActor
    func testOptimisticDisplayUpdatesOnFrameZeroAndSurvivesDeferredSwitch() async throws {
        ModelPreferenceStore.shared.resetForTesting()
        defer { ModelPreferenceStore.shared.resetForTesting() }

        let store = ConversationStore(sessionKey: "pi:opt-display", client: nil, live: true, hostID: "host-opt")
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "high",
         "model_catalog": {"current_model": "subswap-codex/gpt-6.3-astra", "current_effort": "high",
          "can_switch_model": true, "can_switch_effort": true,
          "models": [{"id":"subswap-codex/gpt-6.3-astra","label":"GPT-6.3 Astra","efforts":["low","high","xhigh"]},
                     {"id":"subswap-opencode-go/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","efforts":["high","max"]}],
          "efforts": ["low","high","xhigh","max"]}}
        """.utf8))
        store.applySnapshot(initial)
        XCTAssertEqual(store.displaySessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.displaySessionReasoningLevel, "high")

        // Deferred switch on a working session: display switches on frame 0 and
        // stays on the user's chosen model/effort without snapping back.
        store.setModelRequestForTesting = { _ in
            try? await Task.sleep(for: .milliseconds(40))
            return SessionSetModelResponse(
                ok: true,
                model: "subswap-opencode-go/deepseek-v4.1-flash",
                reasoningLevel: "max",
                applied: "deferred"
            )
        }
        let switchTask = Task {
            try await store.setSessionModel(model: "subswap-opencode-go/deepseek-v4.1-flash", effort: "max")
        }
        for _ in 0..<1_000 where store.displaySessionModel != "subswap-opencode-go/deepseek-v4.1-flash" {
            await Task.yield()
        }
        XCTAssertEqual(store.displaySessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.displaySessionReasoningLevel, "max")
        XCTAssertEqual(store.displayModelCatalog?.currentModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.displayModelCatalog?.efforts, ["high", "max"])
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.3-astra")

        try await switchTask.value
        // After deferred acceptance, display MUST remain on DeepSeek/max while
        // observed stays honest on Astra/high.
        XCTAssertEqual(store.displaySessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.displaySessionReasoningLevel, "max")
        XCTAssertEqual(store.observedSessionModel, "subswap-codex/gpt-6.3-astra")

        // A stale baseline snapshot arriving before host flush must NOT snap display back.
        store.applySnapshot(initial)
        XCTAssertEqual(store.displaySessionModel, "subswap-opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(store.displaySessionReasoningLevel, "max")

        // An external switch in TUI to a different model overrides deferred cleanly.
        let externalTUI = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "subswap-codex/gpt-6.3-astra", "reasoning_level": "low"}
        """.utf8))
        store.applySnapshot(externalTUI)
        XCTAssertEqual(store.displaySessionModel, "subswap-codex/gpt-6.3-astra")
        XCTAssertEqual(store.displaySessionReasoningLevel, "low")
    }

    @MainActor
    func testSendTextDuringInFlightModelSwitchQueuesWithoutDuplicateRPC() async throws {
        ModelPreferenceStore.shared.resetForTesting()
        defer { ModelPreferenceStore.shared.resetForTesting() }

        let client = RemoteClient(devicePrivateKey: Data(repeating: 0, count: 32))
        defer { client.disconnect() }
        let store = ConversationStore(sessionKey: "antigravity:queue-barrier", client: client, live: true, hostID: "host-queue")
        var timeline: [String] = []
        var setModelCalls = 0

        store.setModelRequestForTesting = { params in
            setModelCalls += 1
            timeline.append("setModel:start:\(params["model"] as? String ?? "")")
            try? await Task.sleep(for: .milliseconds(80))
            timeline.append("setModel:end")
            return SessionSetModelResponse(
                ok: true,
                model: params["model"] as? String,
                reasoningLevel: params["effort"] as? String,
                applied: "immediate"
            )
        }
        store.inputRequestForTesting = { params in
            timeline.append("input.text:\(params["text"] as? String ?? "")")
            return ["ok": true, "status": "delivered"]
        }

        let switchTask = Task {
            try await store.setSessionModel(model: "gemini-4-neon", effort: "xhigh")
        }
        // Let setSessionModel install its in-flight barrier, then immediately hit Enter.
        for _ in 0..<1_000 where setModelCalls == 0 {
            await Task.yield()
        }
        XCTAssertEqual(store.displaySessionModel, "gemini-4-neon")
        XCTAssertEqual(store.displaySessionReasoningLevel, "xhigh")

        try await store.sendText("deliver to new model", submit: true)
        try await switchTask.value

        XCTAssertEqual(setModelCalls, 1, "Send barrier must await in-flight switch without firing a duplicate session.setModel RPC")
        XCTAssertEqual(timeline, [
            "setModel:start:gemini-4-neon",
            "setModel:end",
            "input.text:deliver to new model",
        ])
    }

    @MainActor
    func testImmediateSwitchDoesNotFlashBackOnStaleBaselineRefreshOrPush() async throws {
        ModelPreferenceStore.shared.resetForTesting()
        defer { ModelPreferenceStore.shared.resetForTesting() }

        let store = ConversationStore(
            sessionKey: "antigravity:768da819-2998-4996-93fc-b0d483f5f764",
            client: nil,
            live: true,
            hostID: "host-no-flash"
        )
        let catalogJSON = """
        {
          "current_model": "gemini-pro-orchestrator-neon",
          "current_effort": null,
          "can_switch_model": true,
          "can_switch_effort": true,
          "models": [
            {"id":"gemini-pro-orchestrator-neon","label":"Orchestrator (Neon)","efforts":[]},
            {"id":"gemini-4-neon","label":"Gemini Neon","efforts":["low","medium","high","xhigh"]},
            {"id":"claude-opus-5-5","label":"Claude Opus 5.5","efforts":["medium","high"]}
          ],
          "efforts": ["low","medium","high","xhigh"]
        }
        """
        let initial = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data("""
        {"messages": [], "model": "gemini-pro-orchestrator-neon", "reasoning_level": null,
         "model_catalog": \(catalogJSON)}
        """.utf8))
        store.applySnapshot(initial)
        XCTAssertEqual(store.displaySessionModel, "gemini-pro-orchestrator-neon")

        // Host confirms immediate switch, but its immediate post-switch `session.models`
        // refresh still echoes the pre-respawn baseline while the replacement CLI boots.
        store.setModelRequestForTesting = { _ in
            SessionSetModelResponse(
                ok: true,
                model: "gemini-4-neon",
                reasoningLevel: "xhigh",
                applied: "immediate"
            )
        }
        var staleRefreshCalls = 0
        store.modelsRequestForTesting = { _ in
            staleRefreshCalls += 1
            return try JSONDecoder().decode(SessionModelsResponse.self, from: Data(catalogJSON.utf8))
        }

        try await store.setSessionModel(model: "gemini-4-neon", effort: "xhigh")
        for _ in 0..<2_000 where staleRefreshCalls == 0 {
            await Task.yield()
        }
        // Display and observed MUST stay rock-solid on Gemini Neon / xhigh — zero flash-back!
        XCTAssertEqual(store.displaySessionModel, "gemini-4-neon")
        XCTAssertEqual(store.displaySessionReasoningLevel, "xhigh")
        XCTAssertEqual(store.observedSessionModel, "gemini-4-neon")
        XCTAssertEqual(store.observedSessionReasoningLevel, "xhigh")

        // Stale baseline watch snapshot and `kind: "model"` push (and transient nil) must also be ignored.
        store.applySnapshot(initial)
        await store.handle(RemoteEvent(
            channel: "session:antigravity:768da819-2998-4996-93fc-b0d483f5f764",
            data: [
                "kind": "model",
                "session": "antigravity:768da819-2998-4996-93fc-b0d483f5f764",
                "model": "gemini-pro-orchestrator-neon",
                "reasoning_level": NSNull(),
            ]
        ))
        await store.handle(RemoteEvent(
            channel: "session:antigravity:768da819-2998-4996-93fc-b0d483f5f764",
            data: [
                "kind": "model",
                "session": "antigravity:768da819-2998-4996-93fc-b0d483f5f764",
                "model": NSNull(),
                "reasoning_level": NSNull(),
            ]
        ))
        XCTAssertEqual(store.displaySessionModel, "gemini-4-neon")
        XCTAssertEqual(store.displaySessionReasoningLevel, "xhigh")

        // A genuine external switch inside TUI to a third model still applies immediately.
        await store.handle(RemoteEvent(
            channel: "session:antigravity:768da819-2998-4996-93fc-b0d483f5f764",
            data: [
                "kind": "model",
                "session": "antigravity:768da819-2998-4996-93fc-b0d483f5f764",
                "model": "claude-opus-5-5",
                "reasoning_level": "medium",
            ]
        ))
        XCTAssertEqual(store.displaySessionModel, "claude-opus-5-5")
        XCTAssertEqual(store.displaySessionReasoningLevel, "medium")
        XCTAssertEqual(store.observedSessionModel, "claude-opus-5-5")
        XCTAssertEqual(store.observedSessionReasoningLevel, "medium")
    }

    func testMacComposerIncrementalDiffComputesMinimalUTF16Span() {
        let append = ComposerTextDiff.incrementalDiff(
            from: "我正在 Mac 客户端测试" as NSString,
            to: "我正在 Mac 客户端测试语音输入" as NSString
        )
        XCTAssertEqual(append?.range, NSRange(location: 13, length: 0))
        XCTAssertEqual(append?.replacement, "语音输入")

        let midEdit = ComposerTextDiff.incrementalDiff(
            from: "Hello 🙂 world!" as NSString,
            to: "Hello 🚀 world!" as NSString
        )
        // UTF-16: "Hello " = 6, "🙂" = 2, " world!" = 7 -> replaces only the 2 UTF-16 units of emoji.
        XCTAssertEqual(midEdit?.range, NSRange(location: 6, length: 2))
        XCTAssertEqual(midEdit?.replacement, "🚀")

        XCTAssertNil(ComposerTextDiff.incrementalDiff(from: "same" as NSString, to: "same" as NSString))
    }
}
