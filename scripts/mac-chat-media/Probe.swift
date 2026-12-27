import AppKit
import Foundation
import SwiftUI

// MARK: - Minimal transport/environment shims (never stubbing ChatImageLoader!)

nonisolated enum WireProtocol {
    static let mMediaImage = "media.image"
    static let mMediaFile = "media.file"
    static let eNotFound = "not_found"
}

nonisolated struct RemoteCallError: Error, Sendable {
    let code: String
    let message: String
}

nonisolated enum ClientDiagnosticEvent: String, Sendable {
    case mediaRetryExhausted
}

@MainActor
final class RemoteClient {
    enum TransportKind { case local, relay }
    var supportsMediaImage = true
    var supportsMediaFile = false
    var connectionGeneration = 1
    var activeTransport: TransportKind = .local
    var diagnosedEvents: [(ClientDiagnosticEvent, String?)] = []

    func call(_ method: String, params: [String: Any]) async throws -> Any {
        throw RemoteCallError(code: "unavailable", message: "test shim expects injected fetcher")
    }

    func diagnose(_ event: ClientDiagnosticEvent, method: String? = nil) {
        diagnosedEvents.append((event, method))
    }
}

nonisolated enum AppStorageLocation {
    static let cachesDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-media-probe-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
}

nonisolated protocol ChatSourceAttachment {
    var original: String { get }
}

nonisolated final class ChatDiagramAttachment: NSTextAttachment, ChatSourceAttachment {
    var original: String = ""
    var selectionLength: Int { 1 }
}

@MainActor
@Observable
final class ChatDiagramStore {
    let hostID: String
    init(hostID: String) { self.hostID = hostID }
    func revision(text: String, dark: Bool) -> Int { 0 }
    func attributed(text: String, dark: Bool) -> AttributedString { ChatMarkdown.attributed(text) }
}

enum ChatImageReferenceCache {
    static func references(in text: String) -> [ChatImageReference] {
        ChatImageReference.references(in: text)
    }
}

struct MacImageLightboxPage: Identifiable {
    let id = UUID()
    let key: String
    let title: String
    let ref: String
    let initialImage: NSImage?
    let rawData: Data?
    let loadFileURL: (@MainActor () async -> URL?)?
}

struct MacImageLightboxItem: Identifiable {
    let id = UUID()
    let pages: [MacImageLightboxPage]
    let initialIndex: Int
}

enum MacChatImageActions {
    @MainActor
    static func makeContextMenu(
        title: String,
        ref: String,
        image: NSImage?,
        rawData: Data?,
        onPreview: @escaping @MainActor () -> Void,
        loadFileURL: @escaping @MainActor () async -> URL?
    ) -> NSMenu? { nil }
}

// MARK: - Helpers

@MainActor
private func makeTestPNG(width: Int, height: Int, color: NSColor) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    color.setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

@MainActor
private func extractAttachments(from attributed: AttributedString) -> [ChatImageAttachment] {
    let ns = NSAttributedString(attributed)
    var list: [ChatImageAttachment] = []
    ns.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ns.length)) { val, _, _ in
        if let att = val as? ChatImageAttachment { list.append(att) }
    }
    return list
}

@MainActor
private func extractAttachments(from ns: NSAttributedString) -> [ChatImageAttachment] {
    var list: [ChatImageAttachment] = []
    ns.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ns.length)) { val, _, _ in
        if let att = val as? ChatImageAttachment { list.append(att) }
    }
    return list
}

private func expect(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private enum ProbeError: Error {
    case transientTimeout
}

// MARK: - Production End-to-End Scenarios

@main
@MainActor
struct MacChatMediaProbe {
    static func main() async {
        _ = NSApplication.shared
        defer { try? FileManager.default.removeItem(at: AppStorageLocation.cachesDirectory) }

        await scenario1_BluebirdRelativePathsAndDocumentUpdate()
        await scenario2_TransientFailureAutoRetryHealsWithoutReconnect()
        await scenario3_LightboxFullTierBackfillInvalidatesRenderedCache()
        await scenario4_ExtensionlessImageURLTracksMediaRevision()
        await scenario5_NotFoundHidesPlaceholderAndReconnectRecovers()

        print("PASS: all 5 real-path Mac chat media regression scenarios passed")
    }

    /// Scenario 1: Exact Bluebird `seq=190` relative-path Markdown images.
    /// Cold render -> 2 placeholders -> self-driven/real fetch -> renderedCache invalidates ->
    /// MacConversationTextDocument replaces placeholders in NSTextStorage with real images.
    static func scenario1_BluebirdRelativePathsAndDocumentUpdate() async {
        let lockPNG = makeTestPNG(width: 720, height: 261, color: .systemBlue)
        let islandPNG = makeTestPNG(width: 420, height: 97, color: .systemGreen)
        let markdown = """
        **锁屏实测截图（模拟器）**

        ![锁屏实时活动](tmp/activity-acceptance/lock-screen.png)

        **灵动岛实测截图（模拟器）**

        ![灵动岛](tmp/activity-acceptance/island.png)
        """

        let loader = ChatImageLoader(
            client: nil,
            hostID: "s1-\(UUID().uuidString)",
            sessionKey: "pi:c4bb7e01",
            fetcher: { seq, ref, _ in
                expect(seq == 190, "s1: unexpected seq \(seq)")
                if ref == "tmp/activity-acceptance/lock-screen.png" {
                    return .init(data: lockPNG, mime: "image/png", hostFlaggedAnimated: false)
                }
                if ref == "tmp/activity-acceptance/island.png" {
                    return .init(data: islandPNG, mime: "image/png", hostFlaggedAnimated: false)
                }
                throw RemoteCallError(code: WireProtocol.eNotFound, message: "not found")
            },
            retryDelays: [0.02, 0.04]
        )

        let doc = MacConversationTextDocument()
        let identity = ObjectIdentifier(doc)
        let font = NSFont.systemFont(ofSize: 15)
        let style = MacConversationTextDocument.Style(
            font: font, foreground: .labelColor, userForeground: .labelColor, isDark: false
        )

        // Frame 0: cold render produces 2 placeholders AND self-schedules loading.
        let initialRev = loader.revision
        let initialRendered = loader.rendered(text: markdown, dark: false, seq: 190)
        let initialAtts = extractAttachments(from: initialRendered)
        expect(initialAtts.count == 2, "s1: expected 2 initial attachments, got \(initialAtts.count)")
        expect(initialAtts.allSatisfy(\.isPlaceholder), "s1: expected placeholders on frame 0")
        expect(loader.hasTrackedInlineImages(seq: 190), "s1: seq 190 must be tracked for mediaRevision")

        doc.update(
            identity: identity,
            sources: [.init(id: 190, text: markdown, isUser: false, mediaRevision: initialRev)],
            style: style
        ) { source in
            MacMessageTextRenderer.convert(
                loader.rendered(text: source.text, dark: false, seq: source.id),
                font: font, foreground: .labelColor, isUser: false
            )
        }

        // Wait for self-driven loads to complete (no manual prepareImages call needed!).
        for _ in 0..<80 {
            if loader.revision >= initialRev + 2 { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        expect(loader.revision >= initialRev + 2, "s1: expected revision bump after self-driven loads")

        // Re-update MacConversationTextDocument with new mediaRevision -> NSTextStorage must hold real images.
        doc.update(
            identity: identity,
            sources: [.init(id: 190, text: markdown, isUser: false, mediaRevision: loader.revision)],
            style: style
        ) { source in
            MacMessageTextRenderer.convert(
                loader.rendered(text: source.text, dark: false, seq: source.id),
                font: font, foreground: .labelColor, isUser: false
            )
        }
        let docText = doc.text(for: 190)!
        let docAtts = extractAttachments(from: docText)
        expect(docAtts.count == 2, "s1: expected 2 attachments in MacConversationTextDocument, got \(docAtts.count)")
        expect(docAtts.allSatisfy { !$0.isPlaceholder }, "s1: document attachments must become real images")
    }

    /// Scenario 2: First fetch fails transiently (timeout / unavailable), second succeeds.
    /// Loader must auto-retry with backoff and replace placeholder without any reconnect.
    static func scenario2_TransientFailureAutoRetryHealsWithoutReconnect() async {
        let png = makeTestPNG(width: 240, height: 160, color: .systemOrange)
        let markdown = "![Retry Test](tmp/retry-check.png)"
        @MainActor final class Counter { var count = 0 }
        let attempts = Counter()

        let loader = ChatImageLoader(
            client: nil,
            hostID: "s2-\(UUID().uuidString)",
            sessionKey: "pi:retry-session",
            fetcher: { _, _, _ in
                attempts.count += 1
                if attempts.count == 1 {
                    throw ProbeError.transientTimeout
                }
                return .init(data: png, mime: "image/png", hostFlaggedAnimated: false)
            },
            retryDelays: [0.03, 0.06]
        )

        let firstRender = loader.rendered(text: markdown, dark: false, seq: 10)
        expect(extractAttachments(from: firstRender).first?.isPlaceholder == true, "s2: initial placeholder expected")

        for _ in 0..<80 {
            let atts = extractAttachments(from: loader.rendered(text: markdown, dark: false, seq: 10))
            if atts.count == 1 && !atts[0].isPlaceholder { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let settled = extractAttachments(from: loader.rendered(text: markdown, dark: false, seq: 10))
        expect(attempts.count >= 2, "s2: expected automatic retry after transient failure, attempts=\(attempts.count)")
        expect(settled.count == 1 && !settled[0].isPlaceholder, "s2: placeholder must auto-heal after transient failure")
    }

    /// Scenario 3: Exact 2026-12-27 Bluebird failure mode!
    /// Inline tier (.high / .medium) fails transiently, placeholder sits cached in `renderedCache`.
    /// User clicks placeholder -> `fullImageFile` (`fetchRawBytes`, tier=.full) succeeds ->
    /// `revision` MUST increment, `renderedCache` MUST invalidate, and `rendered()` MUST show real image!
    static func scenario3_LightboxFullTierBackfillInvalidatesRenderedCache() async {
        let png = makeTestPNG(width: 720, height: 261, color: .systemPurple)
        let ref = "tmp/activity-acceptance/lock-screen.png"
        let markdown = "![锁屏实时活动](\(ref))"

        let loader = ChatImageLoader(
            client: nil,
            hostID: "s3-\(UUID().uuidString)",
            sessionKey: "pi:c4bb7e01",
            fetcher: { _, _, tier in
                if tier != .full {
                    throw ProbeError.transientTimeout
                }
                return .init(data: png, mime: "image/png", hostFlaggedAnimated: false)
            },
            // Long retry delay so inline retry does not race the lightbox click.
            retryDelays: [30.0]
        )

        // Populate `renderedCache` with the placeholder and let inline tier fail once.
        let before = loader.rendered(text: markdown, dark: false, seq: 190)
        expect(extractAttachments(from: before).first?.isPlaceholder == true, "s3: expected placeholder before lightbox")
        _ = await loader.load(seq: 190, ref: ref, tier: loader.inlineTier())
        let stillPlaceholder = loader.rendered(text: markdown, dark: false, seq: 190)
        expect(extractAttachments(from: stillPlaceholder).first?.isPlaceholder == true, "s3: placeholder expected while inline failed")
        let revBeforeLightbox = loader.revision

        // User clicks placeholder -> lightbox calls fullImageFile (fetchRawBytes tier=.full).
        let fileURL = await loader.fullImageFile(seq: 190, ref: ref, name: "锁屏实时活动")
        expect(fileURL != nil, "s3: fullImageFile must succeed")
        expect(loader.revision > revBeforeLightbox, "s3: fetchRawBytes must bump revision to invalidate renderedCache")

        // Immediately after lightbox loads tier=.full, inline bubble MUST show the real image!
        let after = loader.rendered(text: markdown, dark: false, seq: 190)
        let afterAtts = extractAttachments(from: after)
        expect(afterAtts.count == 1 && !afterAtts[0].isPlaceholder, "s3: tier=.full lightbox load must heal inline placeholder immediately")
    }

    /// Scenario 4: Extensionless Markdown image URL (where regex ChatImageReference returns [])
    /// still produces an inline attachment and registers `hasTrackedInlineImages(seq:)` so
    /// `ChatView.mediaRevision` observes `imageLoader.revision`.
    static func scenario4_ExtensionlessImageURLTracksMediaRevision() async {
        let png = makeTestPNG(width: 180, height: 120, color: .systemTeal)
        let markdown = "![Dynamic Chart](https://example.com/render?id=42)"
        expect(ChatImageReference.references(in: markdown).isEmpty, "s4: regex parser should skip extensionless URL")

        let loader = ChatImageLoader(
            client: nil,
            hostID: "s4-\(UUID().uuidString)",
            sessionKey: "pi:extensionless",
            fetcher: { _, _, _ in
                .init(data: png, mime: "image/png", hostFlaggedAnimated: false)
            },
            retryDelays: [0.02]
        )

        let initial = loader.rendered(text: markdown, dark: false, seq: 77)
        expect(extractAttachments(from: initial).count == 1, "s4: Foundation imageURL must create attachment")
        expect(loader.hasTrackedInlineImages(seq: 77), "s4: loader must track seq 77 so mediaRevision observes revision")

        for _ in 0..<80 {
            let atts = extractAttachments(from: loader.rendered(text: markdown, dark: false, seq: 77))
            if atts.count == 1 && !atts[0].isPlaceholder { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let settled = extractAttachments(from: loader.rendered(text: markdown, dark: false, seq: 77))
        expect(settled.count == 1 && !settled[0].isPlaceholder, "s4: extensionless URL placeholder must upgrade to real image")
    }

    /// Scenario 5: Definitive `not_found` collapses placeholder cleanly (alt text remains),
    /// and client reconnect (`bind` with bumped `connectionGeneration`) clears negative state and recovers.
    static func scenario5_NotFoundHidesPlaceholderAndReconnectRecovers() async {
        let png = makeTestPNG(width: 200, height: 140, color: .systemIndigo)
        let ref = "tmp/appears-after-reconnect.png"
        let markdown = "![Later](\(ref))"
        @MainActor final class MutableFlag { var value = false }
        let hostHasFile = MutableFlag()

        let client = RemoteClient()
        let hostID = "s5-\(UUID().uuidString)"
        let loader = ChatImageLoader(
            client: client,
            hostID: hostID,
            sessionKey: "pi:reconnect",
            fetcher: { _, _, _ in
                if !hostHasFile.value {
                    throw RemoteCallError(code: WireProtocol.eNotFound, message: "missing")
                }
                return .init(data: png, mime: "image/png", hostFlaggedAnimated: false)
            },
            retryDelays: [0.02]
        )

        let outcome = await loader.load(seq: 55, ref: ref, tier: .high)
        expect(outcome.isMissing, "s5: expected .missing on not_found")
        let afterMissing = loader.rendered(text: markdown, dark: false, seq: 55)
        expect(extractAttachments(from: afterMissing).isEmpty, "s5: definitive not_found must collapse placeholder")

        // File appears on host and transport reconnects with new connectionGeneration.
        hostHasFile.value = true
        client.connectionGeneration += 1
        loader.bind(client: client, hostID: hostID)

        let afterReconnect = loader.rendered(text: markdown, dark: false, seq: 55)
        expect(extractAttachments(from: afterReconnect).count == 1, "s5: reconnect must clear negative state and re-mount attachment")
        for _ in 0..<80 {
            let atts = extractAttachments(from: loader.rendered(text: markdown, dark: false, seq: 55))
            if atts.count == 1 && !atts[0].isPlaceholder { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let healed = extractAttachments(from: loader.rendered(text: markdown, dark: false, seq: 55))
        expect(healed.count == 1 && !healed[0].isPlaceholder, "s5: image must load cleanly after reconnect")
    }
}
