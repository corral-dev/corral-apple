#if DEBUG
import AppKit
import ImageIO
import SwiftUI

/// Opt-in fixture inside the actual client; no history writes, pointer input,
/// preferences or pairing changes. Saves numeric/copy evidence, not sources.
@MainActor
enum MacChatMediaInspection {
    private static var started = false
    private static var window: NSWindow?
    static func runIfRequested(model: AppModel) async {
        guard ProcessInfo.processInfo.arguments.contains("-CorralInspectChatMedia"), !started else { return }
        started = true
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectMediaCancellation") {
            await inspectCancellation()
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectChatEcho") {
            inspectEcho()
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectMediaLive") {
            await inspectLive(model: model)
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectGifLightbox") {
            inspectGifLightbox(model: model)
            return
        }
        let loader = ChatImageLoader(client: nil, hostID: "media-inspection", sessionKey: "fixture")
        let text = """
        Image and diagram acceptance

        ```mermaid
        flowchart LR
          A[读取消息] --> B{已缓存?}
          B -->|是| C[显示图表]
          B -->|否| D[本地渲染]
          D --> C
        ```

        Between the two drawings: selectable native text.

        | 内容 | 状态 | 位置 |
        |:---|:---:|---:|
        | **图片** | 支持 | 消息内 |
        | Mermaid | 支持 | 本地 |

        ```plantuml
        @startuml
        participant "Mac 客户端" as Mac
        participant "本地渲染器" as Renderer
        Mac -> Renderer : 绘制图表
        Renderer --> Mac : 完成
        @enduml
        ```

        End of the same native message.
        """
        let store = ConversationStore(sessionKey: "media-inspection", client: nil, live: false)
        let message = RichMessage(seq: 1, role: "assistant", text: text)
        guard let data = try? JSONEncoder().encode([message]),
              let list = try? JSONSerialization.jsonObject(with: data),
              let payload = try? JSONSerialization.data(withJSONObject: ["messages": list, "oldest_seq": 1, "newest_seq": 1]),
              let snapshot = try? JSONDecoder().decode(SessionMessagesResponse.self, from: payload) else { return }
        store.applySnapshot(snapshot)
        let dark = ProcessInfo.processInfo.arguments.contains("-CorralInspectMediaDark")
        let document = MacConversationTextDocument()
        let root = NSHostingView(rootView: ChatView(store: store, runtimeID: "pi")
            .environment(model).environment(\.chatImageLoader, loader)
            .environment(\.macConversationTextDocument, document)
            .environment(\.colorScheme, dark ? .dark : .light)
            .sheet(item: Binding(get: { loader.diagrams.inspection }, set: { loader.diagrams.inspection = $0 })) { ChatDiagramViewer(inspection: $0) })
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 850, height: 1000),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Corral Chat Media"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = root
        window.orderBack(nil)
        self.window = window
        // Use the same lazy production renderer and then let Observation update
        // the native document/table. No separate web preview is substituted.
        let blocks = ChatMarkdown.diagrams(in: text)
        await loader.diagrams.prepare(text: text, dark: dark)
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectMediaViewer"),
           let block = blocks.first,
           let drawing = ChatDiagramRenderer.shared.cached(host: loader.diagrams.hostID, block: block, dark: dark) {
            loader.diagrams.inspection = ChatDiagramInspection(drawing: drawing, source: block.original)
        }
        try? await Task.sleep(for: .seconds(2))
        let native = document.combinedAttributedText()
        var attachments: [ChatDiagramAttachment] = []
        native.enumerateAttribute(.attachment, in: NSRange(location: 0, length: native.length)) { value, _, _ in
            if let attachment = value as? ChatDiagramAttachment { attachments.append(attachment) }
        }
        let copied = ChatDiagramAttachment.plainText(native, range: NSRange(location: 0, length: native.length)) ?? ""
        var tableCells = 0
        native.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: native.length)) { value, _, _ in
            if let style = value as? NSParagraphStyle, !style.textBlocks.isEmpty { tableCells += 1 }
        }
        var report: [String: Any] = ["attachments": attachments.count, "tableCells": tableCells,
            "sourceCopy": blocks.allSatisfy { copied.contains($0.original) },
            "adjacentText": copied.contains("Between the two drawings"),
            "revision": loader.diagrams.revision(text: text, dark: dark), "dark": dark]
        var renders: [[String: Any]] = []
        for block in blocks {
            if let drawing = ChatDiagramRenderer.shared.cached(host: loader.diagrams.hostID, block: block, dark: dark) {
                renders.append(["type": block.kind.rawValue, "pdfBytes": drawing.pdf.count,
                                "width": drawing.size.width, "height": drawing.size.height])
            }
        }
        report["drawings"] = renders
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectMediaMatrix") {
            let matrix: [(String, ChatDiagramBlock.Kind, String)] = [
                ("sequence", .mermaid, "sequenceDiagram\nAlice->>Bob: Hello\nBob-->>Alice: Done"),
                ("class", .mermaid, "classDiagram\nclass Message\nclass Drawing\nMessage --> Drawing"),
                ("state", .mermaid, "stateDiagram-v2\n[*] --> Loading\nLoading --> Ready\nReady --> [*]"),
                ("er", .mermaid, "erDiagram\nMESSAGE ||--o{ DRAWING : contains"),
                ("mindmap", .mermaid, "mindmap\n  root((中文图表))\n    本地绘制\n    缓存结果"),
                ("pie", .mermaid, "pie title Results\n  \"Ready\" : 8\n  \"Pending\" : 2"),
                ("gantt", .mermaid, "gantt\n  dateFormat YYYY-MM-DD\n  section Work\n  Render :a, 2026-10-26, 1d"),
                ("activity", .plantuml, "@startuml\nstart\n:读取消息;\n:本地绘制;\nstop\n@enduml"),
                ("class", .plantuml, "@startuml\nclass Message\nclass Drawing\nMessage --> Drawing\n@enduml"),
                ("component", .plantuml, "@startuml\n[Client] --> [Renderer]\n@enduml"),
                ("C4", .plantuml, "@startuml\n!include <C4/C4_Container>\nPerson(reader, \"Reader\")\nContainer(client, \"Corral\", \"Native\", \"Reads\")\nRel(reader, client, \"Uses\")\n@enduml")
            ]
            var results: [[String: Any]] = []
            for appearance in [false, true] {
                for (name, kind, source) in matrix {
                    let block = ChatDiagramBlock(kind: kind, source: source, original: source, codeIdentity: nil, progressive: false)
                    let start = ContinuousClock.now
                    let result = await ChatDiagramRenderer.shared.render(host: "media-inspection", block: block, dark: appearance)
                    results.append(["name": name, "kind": kind.rawValue, "dark": appearance,
                                    "rendered": result != nil, "duration": String(describing: start.duration(to: .now))])
                }
            }
            report["matrix"] = results
            let bad = [
                ChatDiagramBlock(kind: .plantuml, source: "@startuml\n!include https://example.com/secret\n@enduml", original: "", codeIdentity: nil, progressive: false),
                ChatDiagramBlock(kind: .mermaid, source: "flowchart invalid !!", original: "", codeIdentity: nil, progressive: false)
            ]
            var rejected = 0
            for block in bad {
                if await ChatDiagramRenderer.shared.render(host: "media-inspection", block: block, dark: false) == nil { rejected += 1 }
            }
            report["rejectedUnsafeOrInvalid"] = rejected
        }
        if let path = ProcessInfo.processInfo.environment["CORRAL_MEDIA_REPORT"],
           let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        print("[chat-media] attachments=\(attachments.count) sourceCopy=\(report["sourceCopy"] ?? false)")
    }

    /// Opt-in fixture inside a real `MacPaneView` with collapsed `Your prompts`
    /// floating bubble, an inline animated 2-frame GIF, and optional open lightbox
    /// (`-CorralInspectGifLightboxOpen`) for visual & frame-delta acceptance.
    private static func inspectGifLightbox(model: AppModel) {
        guard let gifData = makeSampleAnimatedGIF() else { return }
        let sessionKey = "gif-lightbox-inspection"
        let session = SessionSummary(
            key: sessionKey,
            runtime: "pi",
            sessionID: "gif-inspect",
            title: "GIF & Lightbox Acceptance",
            cwd: "/tmp/corral-gif-inspection",
            mtime: Date().timeIntervalSince1970,
            live: false
        )
        let workspace = MacWorkspace()
        workspace.open(sessionKey, sessions: [session], takeKeys: false)
        workspace.setMode(.chat, for: sessionKey)
        workspace.setPromptsCardOpen(false, for: sessionKey)

        let entry = workspace.paneSurfaces.entry(for: sessionKey)
        let store = ConversationStore(sessionKey: sessionKey, client: nil, live: false, hostID: "gif-inspect")
        let gifRef = "https://corral.invalid/demo-animation.gif"
        let messages = [
            RichMessage(seq: 1, role: "user", text: "First prompt for Your prompts card"),
            RichMessage(seq: 2, role: "assistant", text: "Here is an animated GIF inline:\n\n![Animated Demo](\(gifRef))\n\nClick the image to inspect the lightbox."),
            RichMessage(seq: 3, role: "user", text: "Second prompt so Your prompts floating icon stays visible"),
        ]
        if let encoded = try? JSONEncoder().encode(messages),
           let list = try? JSONSerialization.jsonObject(with: encoded),
           let payload = try? JSONSerialization.data(withJSONObject: [
               "messages": list,
               "oldest_seq": 1,
               "newest_seq": 3,
           ]),
           let snapshot = try? JSONDecoder().decode(SessionMessagesResponse.self, from: payload) {
            store.applySnapshot(snapshot)
        }
        entry.store = store

        let loader = ChatImageLoader(client: nil, hostID: "gif-inspect", sessionKey: sessionKey)
        loader.seedDebugAnimatedPreview(gifData, seq: 2, ref: gifRef)
        entry.imageLoaderStorage = loader

        if ProcessInfo.processInfo.arguments.contains("-CorralInspectGifLightboxOpen") {
            let preview = loader.cachedImage(seq: 2, ref: gifRef, tier: .full)
            loader.macLightbox = MacImageLightboxItem(
                pages: [
                    MacImageLightboxPage(
                        key: "2|\(gifRef)",
                        title: "demo-animation.gif",
                        ref: gifRef,
                        initialImage: preview,
                        rawData: gifData
                    )
                ],
                initialIndex: 0
            )
        }

        let offlineModel = AppModel()
        let dark = ProcessInfo.processInfo.arguments.contains("-CorralInspectMediaDark")
        let root = NSHostingView(
            rootView: MacPaneView(session: session, metadataStore: nil, allowsClose: false, retainedStore: store, retainedPaneWidth: 820)
                .environment(offlineModel)
                .environment(workspace)
                .environment(\.colorScheme, dark ? .dark : .light)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 820, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Corral GIF Lightbox Inspection"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = root
        window.orderBack(nil)
        self.window = window
    }

    private static func makeSampleAnimatedGIF() -> Data? {
        let size = NSSize(width: 320, height: 200)
        let colors: [(NSColor, CGFloat)] = [
            (.systemRed, 60),
            (.systemBlue, 200),
        ]
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, "com.compuserve.gif" as CFString, colors.count, nil
        ) else { return nil }
        let gifProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: 0.35,
                kCGImagePropertyGIFUnclampedDelayTime: 0.35,
            ]
        ]
        for (bgColor, circleX) in colors {
            let img = NSImage(size: size)
            img.lockFocus()
            bgColor.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: circleX, y: 60, width: 80, height: 80)).fill()
            img.unlockFocus()
            guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// One pending send on a real `ConversationStore`: its typed text plus the
    /// staged images, as the composer's send now stages them. The host turn has
    /// not landed yet, so the bubble previews its own payloads.
    private static func inspectEcho() {
        let environment = ProcessInfo.processInfo.environment
        let store = ConversationStore(sessionKey: "echo-inspection", client: nil, live: false)
        let payload = environment["CORRAL_ECHO_IMAGE"]
            .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } ?? Data()
        store.enqueueLocalUser(
            "这不对 最新消息早就不是这条报错了",
            commandID: "echo-inspection", reusingSeq: nil, images: [payload]
        )
        let document = MacConversationTextDocument()
        let root = NSHostingView(rootView: ChatView(store: store, runtimeID: "pi")
            .environment(\.macConversationTextDocument, document))
        let window = NSWindow(contentRect: NSRect(x: 140, y: 140, width: 620, height: 520),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Corral Chat Echo"
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.orderBack(nil)
        self.window = window
    }

    private static func inspectCancellation() async {
        let renderer = ChatDiagramRenderer.shared
        let host = "media-cancellation-\(UUID().uuidString)"
        let source = "flowchart LR\nA[Cancelled consumer] --> B[Render on revisit]"
        let text = "Before\n\n```mermaid\n\(source)\n```\n\nAfter"
        guard let block = ChatMarkdown.diagrams(in: text).first else { return }
        let store = ChatDiagramStore(hostID: host)
        // Same task the chat bubble owns: leaving the conversation cancels it.
        let pending = Task { await store.prepare(text: text, dark: false) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !renderer.inspectionHasActiveWork, ContinuousClock.now < deadline { await Task.yield() }
        let admitted = renderer.inspectionHasActiveWork
        pending.cancel()
        await pending.value
        let afterCancel = attachmentCount(store.attributed(text: text, dark: false))
        // Revisiting must render the same source; cancellation is not rejection.
        await store.prepare(text: text, dark: false)
        let afterRevisit = attachmentCount(store.attributed(text: text, dark: false))
        let cached = renderer.cached(host: host, block: block, dark: false)
        renderer.forget(host: host)
        save(["cancelledBeforeReady": admitted && afterCancel == 0, "activeBeforeCancellation": admitted,
              "revisitedSameSource": afterRevisit == 1 && cached != nil,
              "attachmentsAfterCancel": afterCancel, "attachmentsAfterRevisit": afterRevisit,
              "unpairedCacheRemoved": renderer.cached(host: host, block: block, dark: false) == nil])
    }

    private static func attachmentCount(_ text: AttributedString) -> Int {
        let native = NSAttributedString(text)
        var count = 0
        native.enumerateAttribute(.attachment, in: NSRange(location: 0, length: native.length)) { value, _, _ in
            if value is ChatDiagramAttachment { count += 1 }
        }
        return count
    }

    private static func inspectLive(model: AppModel) async {
        for _ in 0..<150 where model.client?.supportsMediaImage != true {
            try? await Task.sleep(for: .milliseconds(200))
        }
        var report: [String: Any] = ["connected": model.client?.supportsMediaImage == true]
        defer { save(report) }
        guard let client = model.client, client.supportsMediaImage,
              let key = ProcessInfo.processInfo.environment["CORRAL_MEDIA_SESSION"] else { return }
        do {
            // The handoff session's cited image can sit far beyond the newest
            // page; walk older pages until a message cites one.
            let (snapshot, page) = try await attachmentPage(client: client, key: key)
            let host = model.connectedHostID ?? model.selectedHost?.hostID ?? ""
            let loader = ChatImageLoader(client: client, hostID: host, sessionKey: key)
            let store = ConversationStore(sessionKey: key, client: client, live: true)
            var loaded = 0
            for message in page {
                for reference in citations(in: message) {
                    if case .image = await loader.load(seq: message.seq, ref: reference.ref, tier: loader.inlineTier()) { loaded += 1 }
                }
            }
            // Show the actual cited-image message plus the turn that follows it,
            // so the acceptance capture covers the real conversation surface.
            // Prefer the human turn a phone send produced: its images are the
            // host's pasted paths, which is the case that used to show three
            // bubbles and a temp path.
            let imageMessage = page.last {
                $0.role.lowercased() == "user" && !HostPasteAttachment.paths(in: $0.text).isEmpty
            } ?? page.last { !citations(in: $0).isEmpty }
            let visible = imageMessage.map { message in
                let tail = page.drop { $0.seq < message.seq }
                return Array(tail.prefix(3))
            } ?? page
            store.applySnapshot(filteredSnapshot(visible, like: snapshot) ?? snapshot)
            report["imagesLoaded"] = loaded
            report["messages"] = snapshot.messages.count
            report["shownImageSeq"] = imageMessage?.seq ?? -1
            report["shownBody"] = imageMessage.map { ConversationMessageMerge.displayBody($0) } ?? ""
            let document = MacConversationTextDocument()
            let root = NSHostingView(rootView: ChatView(store: store, runtimeID: "pi")
                .environment(model).environment(\.chatImageLoader, loader)
                .environment(\.macConversationTextDocument, document))
            let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 950, height: 1000),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Corral Chat Media"
            window.isReleasedWhenClosed = false
            window.contentView = root
            window.orderBack(nil)
            self.window = window
            try? await Task.sleep(for: .seconds(2))
            var imageCount = 0
            let native = document.combinedAttributedText()
            native.enumerateAttribute(.attachment, in: NSRange(location: 0, length: native.length)) { value, range, _ in
                if let image = value as? ChatImageAttachment {
                    imageCount += 1
                    report["imageAttachment"] = ["range": NSStringFromRange(range), "bounds": NSStringFromRect(image.bounds), "placeholder": image.isPlaceholder]
                }
            }
            report["imageCount"] = imageCount
        } catch { report["failed"] = true }
    }

    /// Newest page first, then older pages via `before_seq`: a long session
    /// keeps its cited images far from the tail.
    private static func attachmentPage(
        client: RemoteClient, key: String
    ) async throws -> (SessionMessagesResponse, [RichMessage]) {
        var newest = try await client.call(
            WireProtocol.mSessionMessages, params: ["key": key, "limit": 400],
            as: SessionMessagesResponse.self
        )
        var page = newest.messages
        for _ in 0..<40 {
            if page.contains(where: isUserPaste) || page.isEmpty { break }
            let oldest = page.map(\.seq).min() ?? 0
            guard oldest > 1 else { break }
            newest = try await client.call(
                WireProtocol.mSessionMessages,
                params: ["key": key, "limit": 400, "before_seq": oldest],
                as: SessionMessagesResponse.self
            )
            let older = newest.messages.filter { $0.seq < oldest }
            guard !older.isEmpty else { break }
            page = older + page
        }
        return (newest, page)
    }

    /// A human turn that carries host-pasted image paths (`input.image`).
    private static func isUserPaste(_ message: RichMessage) -> Bool {
        message.role.lowercased() == "user"
            && !HostPasteAttachment.paths(in: message.text).isEmpty
    }

    /// Images a message cites, including the host's pasted attachment paths
    /// (`input.image` pastes a saved path into the agent composer).
    private static func citations(in message: RichMessage) -> [ChatImageReference] {
        let parsed = ChatImageReference.references(in: message.text)
        let known = Set(parsed.map(\.ref))
        let pasted = HostPasteAttachment.paths(in: message.text)
            .filter { !known.contains($0) }
            .map { ChatImageReference(ref: $0, kind: .mention, alt: nil) }
        return parsed + pasted
    }

    private static func filteredSnapshot(_ messages: [RichMessage], like base: SessionMessagesResponse) -> SessionMessagesResponse? {
        guard let encoded = try? JSONEncoder().encode(messages),
              let list = try? JSONSerialization.jsonObject(with: encoded) else { return nil }
        let payload: [String: Any] = [
            "messages": list,
            "oldest_seq": messages.map(\.seq).min() ?? 0,
            "newest_seq": messages.map(\.seq).max() ?? 0,
            "version": base.version, "kind": base.kind, "has_more": false,
            "resume": base.resume, "generation": base.generation,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return try? JSONDecoder().decode(SessionMessagesResponse.self, from: data)
    }

    private static func save(_ report: [String: Any]) {
        if let path = ProcessInfo.processInfo.environment["CORRAL_MEDIA_REPORT"],
           let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}
#endif
