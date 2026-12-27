import Foundation
import Observation
#if os(macOS) && !SWIFT_PACKAGE
import AppKit
#endif
import XCTest
@testable import Corral

@MainActor
final class ClientPerformanceTests: XCTestCase {
    private func makeSessions(count: Int, baseTime: Double = 1_791_097_200) -> [SessionSummary] {
        (0..<count).map { idx in
            let attention: AttentionKind = idx.isMultiple(of: 10) ? .waiting : (idx.isMultiple(of: 5) ? .working : .none)
            let marker = attention == .waiting ? "waiting" : (attention == .working ? "working" : (idx.isMultiple(of: 7) ? "unread" : ""))
            return SessionSummary(
                key: "codex:perf-\(idx)",
                runtime: idx.isMultiple(of: 2) ? "codex" : "claude",
                title: "Session \(idx)",
                cwd: "/work/project-\(idx % 6)",
                mtime: baseTime - Double(idx) * 180,
                live: attention == .working,
                attention: attention,
                lastAgent: idx.isMultiple(of: 3) ? "**Bold** summary for session \(idx)" : "Plain summary \(idx)",
                pinned: idx < 3,
                marker: marker,
                needsAttention: attention != .none || !marker.isEmpty
            )
        }
    }

    // MARK: - 1. RemoteClient state-change event notifications & steady-state idempotency

    func testRemoteClientStateChangeHandlerIgnoresEqualWrites() {
        let client = RemoteClient(devicePrivateKey: Data(repeating: 1, count: 32))
        defer { client.disconnect() }
        var callbacks = 0
        let id = client.addStateChangeHandler {
            callbacks += 1
        }
        defer { client.removeStateChangeHandler(id) }

        client.setConnectionStateForTesting(.ready)
        client.controlConfirmed = true
        client.activeTransport = .local
        let afterInitial = callbacks
        XCTAssertEqual(afterInitial, 3)

        // Repeated equal writes must emit zero state-change callbacks.
        client.setConnectionStateForTesting(.ready)
        client.controlConfirmed = true
        client.activeTransport = .local
        XCTAssertEqual(callbacks, afterInitial)
    }

    // MARK: - 2. SessionListStore Observation & unchanged short-circuit

    func testSessionListStoreNoOpUnchangedAndEqualWindowDoNotInvalidate() {
        let store = SessionListStore()
        let sessions = makeSessions(count: 200)
        store.applyListResponse(SessionsListResponse(sessions: sessions, version: "v1", revision: 1))
        let epochAfterLoad = store.metadataEpoch
        let windowRevAfterLoad = store.windowRevision
        XCTAssertEqual(store.windowSessions.count, 200)
        XCTAssertEqual(store.waitingCount, 20)

        let invalidations = PerfObservationCounter()
        withObservationTracking {
            _ = store.sections
            _ = store.windowSessions
            _ = store.waitingCount
            _ = store.metadataEpoch
            _ = store.windowRevision
        } onChange: {
            invalidations.increment()
        }

        // Identical window reply should bump neither metadataEpoch nor windowRevision.
        store.applyListResponse(SessionsListResponse(sessions: sessions, version: "v1", revision: 2), persist: false)
        XCTAssertEqual(store.metadataEpoch, epochAfterLoad)
        XCTAssertEqual(store.windowRevision, windowRevAfterLoad)
        XCTAssertEqual(invalidations.value, 0)

        // Unchanged recheck response should short-circuit completely.
        store.applyListResponse(SessionsListResponse(sessions: [], version: "v1", unchanged: true, revision: 3), persist: false)
        XCTAssertEqual(store.metadataEpoch, epochAfterLoad)
        XCTAssertEqual(store.windowRevision, windowRevAfterLoad)
        XCTAssertEqual(invalidations.value, 0)
    }

    // MARK: - 3. Single-pass WireMessage & RemoteEvent decoding

    func testSinglePassWireEnvelopeAndEventDecoding() async throws {
        let sessionsPayload = (0..<10).map { i in
            [
                "key": "claude:s\(i)",
                "runtime": "claude",
                "title": "Title \(i)",
                "mtime": 1_791_097_200.0 + Double(i),
            ] as [String: Any]
        }
        let resMessage = WireMessage.response(
            id: 42,
            data: ["sessions": sessionsPayload, "version": "v42", "unchanged": false]
        )
        let unpackedData = try WireMessage.unpackPayload(try WireMessage.pack(resMessage, compression: false))
        let compressedData = try WireMessage.unpackPayload(try WireMessage.pack(resMessage, compression: true))
        XCTAssertEqual(unpackedData, compressedData)

        let header = try JSONDecoder().decode(WireFrameEnvelopeHeader.self, from: compressedData)
        XCTAssertEqual(header.t, "res")
        XCTAssertEqual(header.id, 42)
        XCTAssertEqual(header.ok, true)

        let decodedList = try await RemoteJSONDecoder.decodeEnvelopeDataOffMain(
            SessionsListResponse.self, from: compressedData
        )
        XCTAssertEqual(decodedList.sessions.count, 10)
        XCTAssertEqual(decodedList.version, "v42")

        // Float-encoded IDs and omitted `d` must decode safely.
        let floatHeader = try JSONDecoder().decode(
            WireFrameEnvelopeHeader.self,
            from: Data(#"{"t":"res","id":7.0,"ok":true,"wire":{"compression":"deflate"}}"#.utf8)
        )
        XCTAssertEqual(floatHeader.id, 7)
        XCTAssertEqual(floatHeader.wireCompression, "deflate")
        let emptyPrompts = try await RemoteJSONDecoder.decodeEnvelopeDataOffMain(
            SessionUserPromptsResponse.self,
            from: Data(#"{"t":"res","id":8,"ok":true,"d":{"prompts":[],"generation":3.0}}"#.utf8)
        )
        XCTAssertEqual(emptyPrompts.generation, 3)

        // Wire RemoteEvent exposes O(1) wireByteSize matching raw envelope size and lazy `.data`.
        let evtMessage = WireMessage.event(channel: "sessions", data: ["unchanged": true, "version": "v9"])
        let evtRaw = try WireMessage.dumps(evtMessage)
        let event = RemoteEvent(channel: "sessions", rawEnvelopeData: evtRaw)
        XCTAssertEqual(event.wireByteSize, evtRaw.count)
        XCTAssertEqual(event.data["version"] as? String, "v9")
    }

    // MARK: - 4. Parity checks for optimized helpers

    func testHelperOptimizationParity() throws {
        // DesktopLayout O(1) first-group-wins lookup including after mutation.
        let g1 = DesktopGroup(id: "g1", name: "First", members: ["a", "b"])
        let g2 = DesktopGroup(id: "g2", name: "Second", members: ["b", "c"])
        var layout = DesktopLayout(revision: 1, groups: [g1, g2], pinnedSessions: [:])
        XCTAssertEqual(layout.group(containing: "a")?.id, "g1")
        XCTAssertEqual(layout.group(containing: "b")?.id, "g1")
        XCTAssertEqual(layout.group(containing: "c")?.id, "g2")
        XCTAssertNil(layout.group(containing: "missing"))
        layout.groups.append(DesktopGroup(id: "g3", name: "Third", members: ["d"]))
        XCTAssertEqual(layout.group(containing: "d")?.id, "g3")

        // SessionQuickFilter zero-allocation count parity.
        let sessions = makeSessions(count: 60)
        for filter in SessionQuickFilter.allCases {
            let expected = (filter == .all ? SessionQuickFilter.attention : filter).apply(sessions: sessions).count
            XCTAssertEqual(filter.count(sessions: sessions), expected)
        }

        // SessionPresentation.preview strips bold delimiters cleanly.
        let boldSession = SessionSummary(key: "codex:b", lastAgent: "检查**中文**和**bold**渲染", lastMessageRole: "assistant")
        let plainSession = SessionSummary(key: "codex:p", lastAgent: "Plain single line   text", lastMessageRole: "assistant")
        XCTAssertEqual(SessionPresentation.preview(for: boldSession), "检查中文和bold渲染")
        XCTAssertEqual(SessionPresentation.preview(for: plainSession), "Plain single line text")

        // ConversationTimePolicy relative yesterday formatting remains intact.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = Date()
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        let label = ConversationTimePolicy.label(for: yesterday, now: now, locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone)
        XCTAssertTrue(label.contains("Yesterday"))
    }

    // MARK: - 5. Performance Benchmarks

    func testBenchmark200SessionProjectionAndReplaceWindow() throws {
        let sessions = makeSessions(count: 200)
        let store = SessionListStore()
        var order = DesktopSidebarProjection.StableOrder()
        let cache = DesktopSidebarProjection.Cache()
        let now = Date(timeIntervalSince1970: 1_791_097_200)
        let layout = DesktopLayout(
            revision: 1,
            groups: [DesktopGroup(id: "g1", name: "G", members: sessions.prefix(4).map(\.key))],
            pinnedSessions: [sessions[5].key: 100]
        )

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
            store.applyListResponse(SessionsListResponse(sessions: sessions, version: "v1"), persist: false)
            _ = cache.sections(
                hostID: "bench",
                sessions: store.windowSessions,
                sessionsRevision: store.windowRevision,
                layout: layout,
                filter: "",
                order: &order,
                now: now,
                calendar: .current
            )
        }
    }

    func testBenchmarkSinglePassSessionsDecode() throws {
        var sessions: [[String: Any]] = []
        sessions.reserveCapacity(200)
        for i in 0..<200 {
            let attn: String = i < 5 ? "waiting" : "none"
            let mark: String = i < 5 ? "waiting" : ""
            var row: [String: Any] = [:]
            row["key"] = "codex:bench-\(i)"
            row["runtime"] = "codex"
            row["title"] = "Benchmark Session \(i)"
            row["cwd"] = "/work/repo-\(i % 5)"
            row["mtime"] = 1_791_097_200.0 - Double(i) * 60.0
            row["live"] = i < 3
            row["attention"] = attn
            row["marker"] = mark
            sessions.append(row)
        }
        let raw = try WireMessage.dumps(WireMessage.response(
            id: 1,
            data: [
                "version": "v100",
                "unchanged": false,
                "sessions": sessions,
            ]
        ))

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()]) {
            let decoded = try? RemoteJSONDecoder.decodeEnvelopeData(SessionsListResponse.self, from: raw)
            XCTAssertEqual(decoded?.sessions.count, 200)
        }
    }

    func testCocoCwdUTF8MatcherEdgeCases() {
        XCTAssertTrue(CocoSessionIsolation.isCocoCwd("/fixture/.local/state/corral/coco"))
        XCTAssertTrue(CocoSessionIsolation.isCocoCwd("  /fixture/.local/state/corral/coco/// \n"))
        XCTAssertTrue(CocoSessionIsolation.isCocoCwd("/fixture/.local/state/corral/coco/sub/dir"))
        XCTAssertTrue(CocoSessionIsolation.isCocoCwd("/fixture/.corral/coco"))
        XCTAssertTrue(CocoSessionIsolation.isCocoCwd("/fixture/.corral/coco/"))
        XCTAssertTrue(CocoSessionIsolation.isCocoCwd("/fixture/.corral/coco/workspace"))
        XCTAssertTrue(CocoSessionIsolation.isCocoCwd("/用户/测试/.corral/coco/子目录"))

        XCTAssertFalse(CocoSessionIsolation.isCocoCwd(nil))
        XCTAssertFalse(CocoSessionIsolation.isCocoCwd(""))
        XCTAssertFalse(CocoSessionIsolation.isCocoCwd("   \t\n  "))
        XCTAssertFalse(CocoSessionIsolation.isCocoCwd("/"))
        XCTAssertFalse(CocoSessionIsolation.isCocoCwd("/fixture/.corral/coco2"))
        XCTAssertFalse(CocoSessionIsolation.isCocoCwd("/fixture/.local/state/corral/coco-backup"))
        XCTAssertFalse(CocoSessionIsolation.isCocoCwd("/fixture/workspace/Corral"))
    }

    #if os(macOS) && !SWIFT_PACKAGE
    func testMacMessageTextRendererReusesFontInstancesAcrossMessages() {
        let bodyFont = NSFont.systemFont(ofSize: 13.5)
        let fg = NSColor.labelColor
        let samples = [
            "Alpha 中文测试 *italic* 和 ***bold italic*** 以及 [a link](corral://link/1) 和 `code_中文` → ✅",
            "Beta 内存优化 *italic* 和 ***bold italic*** 以及 [another link](corral://link/2) 和 `code_优化` → ✅",
            "Gamma 性能验证 *italic* 和 ***bold italic*** 以及 [third link](corral://link/3) 和 `code_验证` → ✅"
        ]

        var fontIDsPerMessage: [Set<ObjectIdentifier>] = []
        var engines: [MacSingleTextEngine] = []
        for text in samples {
            let parsed = ChatMarkdown.attributed(text)
            let converted = MacMessageTextRenderer.convert(parsed, font: bodyFont, foreground: fg)
            let engine = MacSingleTextEngine()
            engine.setText(converted, font: bodyFont)
            _ = engine.size(forProposalWidth: 420, font: bodyFont, hugWidth: false)

            var ids: Set<ObjectIdentifier> = []
            let full = NSRange(location: 0, length: engine.storage.length)
            engine.storage.enumerateAttributes(in: full, options: []) { attrs, _, _ in
                XCTAssertNil(attrs[NSAttributedString.Key("NSMarkdownSourcePosition")])
                if let font = attrs[.font] as? NSFont {
                    ids.insert(ObjectIdentifier(font))
                }
            }
            XCTAssertFalse(ids.isEmpty)
            fontIDsPerMessage.append(ids)
            engines.append(engine)
        }
        withExtendedLifetime(engines) {}

        // All three messages have the exact same style and script set (including
        // CJK PingFang SC and Emoji fallbacks); every NSFont instance must be
        // shared by pointer identity across conversions and NSTextStorage layout
        // so UIFoundation does not allocate per-message ~368 KB glyph caches.
        XCTAssertEqual(fontIDsPerMessage[0], fontIDsPerMessage[1])
        XCTAssertEqual(fontIDsPerMessage[1], fontIDsPerMessage[2])
    }
    #endif
}

private final class PerfObservationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
