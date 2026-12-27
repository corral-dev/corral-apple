import Foundation
import XCTest
@testable import Corral

final class CocoCoreTests: XCTestCase {
    func testDraftPolicyHostSwitchesAndCallbacks() {
        let scopeA = CocoComposerScope(hostID: "hostA", sessionKey: "keyA")
        let scopeB = CocoComposerScope(hostID: "hostB", sessionKey: "keyB")
        let emptySessionB = CocoComposerScope(hostID: "hostB", sessionKey: "")
        let empty = CocoComposerScope.empty

        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: "", savedDraft: "Saved", previousScope: nil, newScope: scopeA
            ),
            "Saved"
        )
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: "Typed offline", savedDraft: "Old saved",
                previousScope: nil, newScope: scopeA
            ),
            "Typed offline"
        )
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: "Editing", savedDraft: "Old save",
                previousScope: scopeA, newScope: scopeA
            ),
            "Editing"
        )

        // Host A -> empty -> Host B: A's draft must not leak into B.
        let afterEmpty = CocoDraftPolicy.draftForScopeChange(
            currentDraft: "Host A draft", savedDraft: nil,
            previousScope: scopeA, newScope: empty
        )
        XCTAssertEqual(afterEmpty, "Host A draft")
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: afterEmpty, savedDraft: "Host B saved",
                previousScope: scopeA, newScope: scopeB
            ),
            "Host B saved"
        )
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: afterEmpty, savedDraft: nil,
                previousScope: scopeA, newScope: scopeB
            ),
            ""
        )
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: afterEmpty, savedDraft: nil,
                previousScope: scopeA, newScope: emptySessionB
            ),
            ""
        )

        // Same-host session attach preserves offline typing.
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: "Typed for B", savedDraft: "Old B",
                previousScope: emptySessionB, newScope: scopeB
            ),
            "Typed for B"
        )
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: "", savedDraft: "Saved B",
                previousScope: emptySessionB, newScope: scopeB
            ),
            "Saved B"
        )
        XCTAssertEqual(
            CocoDraftPolicy.draftForScopeChange(
                currentDraft: "Still editing", savedDraft: nil,
                previousScope: scopeA, newScope: CocoComposerScope(hostID: "hostA", sessionKey: "")
            ),
            "Still editing"
        )

        XCTAssertTrue(CocoDraftPolicy.shouldApplyCallback(scope: scopeA, currentScope: scopeA))
        XCTAssertFalse(CocoDraftPolicy.shouldApplyCallback(scope: scopeA, currentScope: scopeB))
        XCTAssertFalse(CocoDraftPolicy.shouldApplyCallback(scope: empty, currentScope: empty))
    }

    @MainActor
    func testComposerSendPolicyRestoreAndStop() {
        XCTAssertEqual(
            ComposerSendPolicy.restoredDraft(failedText: "Try again", currentDraft: "Next thought"),
            "Try again\nNext thought"
        )
        XCTAssertEqual(
            ComposerSendPolicy.restoredDraft(failedText: "Try again", currentDraft: "  \n"),
            "Try again"
        )
        XCTAssertEqual(
            ComposerSendPolicy.restoredDraft(
                failedText: "Failed", currentDraft: "Still typing", didClearComposer: false
            ),
            "Still typing"
        )
        XCTAssertTrue(ComposerSendPolicy.showsStop(text: "", attachmentCount: 0, isRunning: true))
        XCTAssertFalse(ComposerSendPolicy.showsStop(text: "steer", attachmentCount: 0, isRunning: true))
        XCTAssertFalse(ComposerSendPolicy.showsStop(text: "", attachmentCount: 0, isRunning: false))
    }

    func testSelectPreferredExistingSessionFiltersNonCocoAndPrefersLiveThenNewest() {
        let codingLive = makeSummary(key: "pi:coding", cwd: "/fixture/App", mtime: 9999, live: true, scope: nil)
        let cocoOldLive = makeSummary(key: "pi:coco-live", cwd: "/home/me/.local/state/corral/coco", mtime: 200, live: true, scope: "coco")
        let cocoNewerOffline = makeSummary(key: "pi:coco-offline", cwd: "/home/me/.local/state/corral/coco", mtime: 500, live: false, scope: "coco")
        let cocoNewerLive = makeSummary(key: "claude:coco-live-2", cwd: "/custom/coco", mtime: 300, live: true, scope: "coco")

        // Never returns coding session even if live & newest.
        XCTAssertNil(CocoSessionPolicy.selectPreferredExistingSession(from: [codingLive]))
        // Prefers live Coco over newer offline Coco, and breaks live tie by mtime desc.
        let picked = CocoSessionPolicy.selectPreferredExistingSession(
            from: [codingLive, cocoOldLive, cocoNewerOffline, cocoNewerLive]
        )
        XCTAssertEqual(picked?.key, "claude:coco-live-2")

        // Canonical front-office virtual session `coco:main` strictly wins over legacy runtime loops.
        let cocoMain = makeSummary(key: "coco:main", cwd: "/home/me/.local/state/corral/coco", mtime: 100, live: true, scope: "coco")
        let pickedMain = CocoSessionPolicy.selectPreferredExistingSession(
            from: [codingLive, cocoOldLive, cocoNewerOffline, cocoNewerLive, cocoMain]
        )
        XCTAssertEqual(pickedMain?.key, "coco:main")
        XCTAssertTrue(CocoSessionPolicy.isCocoSession(makeSummary(key: "coco:main", cwd: "", mtime: 0, live: false, scope: nil)))
        // Falls back to newest offline Coco when none are live.
        XCTAssertEqual(
            CocoSessionPolicy.selectPreferredExistingSession(from: [codingLive, cocoNewerOffline])?.key,
            "pi:coco-offline"
        )
        // Recognizes Coco workspace cwd even if legacy host omits scope field.
        let legacyCoco = makeSummary(key: "pi:legacy-coco", cwd: "/fixture/.local/state/corral/coco", mtime: 100, live: false, scope: nil)
        XCTAssertEqual(CocoSessionPolicy.selectPreferredExistingSession(from: [legacyCoco])?.key, "pi:legacy-coco")
    }

    func testPreviewSnippetUsesLatestNonEmptyMessage() {
        let agentLatest = makeSummary(
            key: "pi:coco",
            cwd: "/x/.local/state/corral/coco",
            mtime: 10,
            live: true,
            scope: "coco",
            lastUser: "Remind me tomorrow",
            lastAgent: "Got it,\nI will remind you at 8 PM.",
            lastMessageRole: "assistant"
        )
        XCTAssertEqual(CocoSessionPolicy.previewSnippet(for: agentLatest), "Got it, I will remind you at 8 PM.")

        let userLatest = makeSummary(
            key: "pi:coco",
            cwd: "/x/.local/state/corral/coco",
            mtime: 10,
            live: true,
            scope: "coco",
            lastUser: "  Draft   reply  ",
            lastAgent: "Previous reply",
            lastMessageRole: "user"
        )
        XCTAssertEqual(CocoSessionPolicy.previewSnippet(for: userLatest), "Draft reply")
        XCTAssertNil(CocoSessionPolicy.previewSnippet(for: nil))
    }

    func testCocoMemoryDecoding() throws {
        let json = """
        {
          "count": 1,
          "memories": [
            {
              "id": "pref.coffee",
              "kind": "preference",
              "pinned": true,
              "content": "Prefers iced americano, no sugar",
              "tags": ["drink"],
              "source": "user",
              "revision": 3,
              "created_at": 1700000000000,
              "updated_at": 1700000005000,
              "expires_at": null,
              "deleted_at": null
            }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(CocoMemoryListResponse.self, from: json)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.memories.first?.id, "pref.coffee")
        XCTAssertEqual(decoded.memories.first?.kind, .preference)
        XCTAssertEqual(decoded.memories.first?.pinned, true)
        XCTAssertEqual(decoded.memories.first?.revision, 3)
        XCTAssertEqual(decoded.memories.first?.createdAt, 1_700_000_000_000)
        XCTAssertEqual(decoded.memories.first?.updatedAt, 1_700_000_005_000)
        XCTAssertNil(decoded.memories.first?.expiresAt)
        XCTAssertNil(decoded.memories.first?.deletedAt)
    }

    func testCocoMemoryTieredSectionsSeparatesCoreAndRecall() {
        let profile = CocoMemoryRecord(
            id: "user.name",
            kind: .profile,
            pinned: true,
            content: "User's name is Max",
            tags: [],
            source: "user",
            revision: 1,
            createdAt: 1_000,
            updatedAt: 1_000,
            expiresAt: nil,
            deletedAt: nil
        )
        let pref = CocoMemoryRecord(
            id: "pref.style",
            kind: .preference,
            pinned: false,
            content: "Keep replies concise",
            tags: ["style"],
            source: "sleep-consolidation",
            revision: 1,
            createdAt: 2_000,
            updatedAt: 2_000,
            expiresAt: nil,
            deletedAt: nil
        )
        let tempFact = CocoMemoryRecord(
            id: "trip.chengdu",
            kind: .fact,
            pinned: false,
            content: "Trip to Chengdu next week",
            tags: ["trip"],
            source: "sleep-consolidation",
            revision: 1,
            createdAt: 3_000,
            updatedAt: 3_000,
            expiresAt: 1_900_000_000_000,
            deletedAt: nil
        )

        let sections = CocoMemoryPolicy.tieredSections(from: [tempFact, pref, profile])
        XCTAssertEqual(sections.map(\.tier), [.core, .recall])
        XCTAssertEqual(sections[0].items.map(\.id), ["user.name"])
        XCTAssertEqual(sections[1].items.map(\.id), ["pref.style", "trip.chengdu"])

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(CocoMemoryPolicy.remainingTTL(for: nil, now: now))
        XCTAssertNil(CocoMemoryPolicy.remainingTTL(for: Int64(now.timeIntervalSince1970 * 1000) - 1000, now: now))
        XCTAssertEqual(
            CocoMemoryPolicy.remainingTTL(for: Int64(now.timeIntervalSince1970 * 1000) + 3 * 86_400_000, now: now),
            .days(3)
        )
        XCTAssertEqual(
            CocoMemoryPolicy.remainingTTL(for: Int64(now.timeIntervalSince1970 * 1000) + 5 * 3_600_000, now: now),
            .hours(5)
        )
    }

    func testCocoJobsDecoding() throws {
        let json = """
        {
          "count": 1,
          "active_count": 1,
          "jobs": [
            {
              "job_id": "job_1234",
              "thread_id": "main",
              "title": "Compare quotes",
              "prompt": "Compare A, B, C",
              "runtime": "pi",
              "cwd": "/tmp",
              "status": "running",
              "worker_pid": 4242,
              "progress_text": "Running on pi",
              "result_summary": null,
              "announce_state": "none",
              "created_at_ms": 1700000000000,
              "started_at_ms": 1700000000500,
              "finished_at_ms": null
            }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(CocoJobsListResponse.self, from: json)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.activeCount, 1)
        XCTAssertEqual(decoded.jobs.first?.id, "job_1234")
        XCTAssertEqual(decoded.jobs.first?.status, .running)
        XCTAssertEqual(decoded.jobs.first?.isActive, true)
        XCTAssertEqual(decoded.jobs.first?.workerPID, 4242)
        XCTAssertEqual(decoded.jobs.first?.progressText, "Running on pi")
    }

    func testCocoTimelineEventDeepLinkAndThreadStatusDecoding() throws {
        let evJSON = """
        {
          "count": 1,
          "events": [{
            "seq": 42,
            "thread_id": "main",
            "event_id": "ev_abc",
            "command_id": "watch:1",
            "kind": "proactive_message",
            "visibility": "user",
            "role": "assistant",
            "text": "Fix login completed",
            "payload_json": "{\\"session_key\\":\\"codex:sess-9\\",\\"source_kind\\":\\"session_watch\\"}",
            "source_loop_id": null,
            "source_job_id": null,
            "source_turn_id": null,
            "created_at_ms": 1700000000000
          }]
        }
        """.data(using: .utf8)!
        let evResp = try JSONDecoder().decode(CocoThreadEventsResponse.self, from: evJSON)
        XCTAssertEqual(evResp.events.first?.deepLinkSessionKey, "codex:sess-9")
        XCTAssertEqual(evResp.events.first?.kind, "proactive_message")

        let statusJSON = """
        {
          "thread": {
            "thread_id": "main",
            "active_loop_id": "loop_2",
            "preferred_runtime": "pi",
            "preferred_model": null,
            "latest_seq": 42
          },
          "active_loop": {
            "loop_id": "loop_2",
            "thread_id": "main",
            "role": "foreground",
            "runtime": "pi",
            "model": null,
            "session_key": null,
            "cwd": "/tmp/coco",
            "state": "idle",
            "turn_count": 0,
            "last_injected_memory_seq": 5,
            "rotated_from_loop_id": "loop_1"
          },
          "active_jobs": []
        }
        """.data(using: .utf8)!
        let status = try JSONDecoder().decode(CocoThreadStatusResponse.self, from: statusJSON)
        XCTAssertEqual(status.activeLoop?.rotatedFromLoopID, "loop_1")
        XCTAssertNil(status.activeLoop?.sessionKey)
    }

    private func makeSummary(
        key: String,
        cwd: String,
        mtime: Double,
        live: Bool,
        scope: String?,
        lastUser: String = "",
        lastAgent: String = "",
        lastMessageRole: String? = nil
    ) -> SessionSummary {
        SessionSummary(
            key: key,
            runtime: "pi",
            sessionID: key,
            shortID: key,
            corralID: nil,
            title: "Coco",
            cwd: cwd,
            cwdDisplay: cwd,
            mtime: mtime,
            time: "now",
            sizeKB: 1,
            status: live ? "idle" : "stopped",
            live: live,
            hosted: live,
            attention: .none,
            lastUser: lastUser,
            lastAgent: lastAgent,
            lastMessageRole: lastMessageRole,
            rich: true,
            group: nil,
            pinned: false,
            marker: nil,
            needsAttention: false,
            completionID: "",
            loopCount: nil,
            scope: scope
        )
    }

    func testHostCapabilitiesCocoEnabledDefaultsOffAndDecodes() throws {
        let missing = Data(#"{"command_receipts":true,"tool_detail":false}"#.utf8)
        let decodedMissing = try JSONDecoder().decode(HostCapabilities.self, from: missing)
        XCTAssertFalse(decodedMissing.cocoEnabled)

        let enabled = Data(#"{"command_receipts":true,"tool_detail":false,"coco_enabled":true}"#.utf8)
        let decodedEnabled = try JSONDecoder().decode(HostCapabilities.self, from: enabled)
        XCTAssertTrue(decodedEnabled.cocoEnabled)
        XCTAssertEqual(WireProtocol.eFeatureDisabled, "feature_disabled")
    }

    #if !SWIFT_PACKAGE
    @MainActor
    func testPrepareCachedSessionDoesNotInstallEmptyStore() {
        let hostID = "test-empty-coco-host-\(UUID().uuidString)"
        let key = CocoAgentSessionStore.sessionDefaultsKey(for: hostID)
        UserDefaults.standard.set("coco:main", forKey: key)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            CocoAgentSessionStore.shared.resetForTesting()
        }

        CocoAgentSessionStore.shared.resetForTesting()
        CocoAgentSessionStore.shared.prepareCachedSession(hostID: hostID, client: nil)
        XCTAssertNil(CocoAgentSessionStore.shared.conversationStore)
    }
    #endif
}
