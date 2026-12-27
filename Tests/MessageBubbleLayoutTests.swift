#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import Corral

@MainActor
final class MessageBubbleLayoutTests: XCTestCase {
    func testInjectedDetailInitializesImagesAndRestoresDraft() async throws {
        try await withInjectedDetail { host, model, session, store in
            let images = Self.imageAttachments(in: host.view)
            XCTAssertEqual(images.count, 5, "Mount the detail, not ChatView with a manually injected loader")
            XCTAssertTrue(images.allSatisfy { !$0.isPlaceholder }, "Cached previews must become real attachments")
            let composer = try XCTUnwrap(Self.descendants(of: host.view).compactMap { $0 as? UITextView }.first { $0.isEditable })
            XCTAssertEqual(composer.text, "Saved detail draft")
            composer.text = "Edited detail draft"
            composer.delegate?.textViewDidChange?(composer)
            try await Task.sleep(for: .milliseconds(50))
            host.rootView = Self.detailRoot(model: model, session: session, store: store)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(composer.text, "Edited detail draft", "Repeated preparation must not restore over current input")
            XCTAssertEqual(Self.imageAttachments(in: host.view).count, 5)
            XCTAssertEqual(store.messages.count, 1, "Preparing local collaborators must not replace or restart the injected store")
        }
    }

    func testInjectedDetailReplacementDoesNotRetainPreviousImagesOrDraft() async throws {
        try await withInjectedDetail { host, model, session, _ in
            let replacementSession = SessionSummary(key: "claude:replacement-\(UUID().uuidString)", runtime: "claude", title: "Replacement")
            let replacement = ConversationStore(sessionKey: replacementSession.key, client: nil, live: false)
            try Self.applyDetailMessage("Replacement text without images", to: replacement)
            let hostID = try XCTUnwrap(model.selectedHost?.hostID)
            ComposerDraftStore.save(hostID: hostID, sessionKey: replacementSession.key, text: "Replacement draft")
            host.rootView = Self.detailRoot(model: model, session: replacementSession, store: replacement)
            // Native navigation retains outgoing views during replacement.
            // Wait for the new content, not an assumed animation duration.
            let deadline = Date().addingTimeInterval(3)
            repeat {
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                let composers = Self.descendants(of: host.view).compactMap { $0 as? UITextView }.filter { $0.isEditable }
                if Self.imageAttachments(in: host.view).isEmpty, composers.contains(where: { $0.text == "Replacement draft" }) { break }
                try await Task.sleep(for: .milliseconds(20))
            } while Date() < deadline
            XCTAssertTrue(Self.imageAttachments(in: host.view).isEmpty)
            let composer = try XCTUnwrap(Self.descendants(of: host.view).compactMap { $0 as? UITextView }.first { $0.isEditable })
            XCTAssertEqual(composer.text, "Replacement draft")
            XCTAssertNotEqual(replacementSession.key, session.key)
            XCTAssertEqual(replacement.messages.first?.text, "Replacement text without images")
        }
    }

    /// Seed only the shared bitmap cache. The mounted production detail must
    /// create its own loader; injecting one into the view would hide this bug.
    private func withInjectedDetail(
        _ verify: (UIHostingController<AnyView>, AppModel, SessionSummary, ConversationStore) async throws -> Void
    ) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let savedHostDirectory = HostStore.directoryOverride
        let savedDraftDirectory = ComposerDraftStore.directoryOverride
        let savedHosts = HostStore.shared.hosts
        HostStore.directoryOverride = folder
        ComposerDraftStore.directoryOverride = folder
        let fixtureHost = HostInfo(hostID: "detail-fixture-\(UUID().uuidString)", name: "Fixture", publicKeyHex: String(repeating: "0", count: 64))
        HostStore.shared.replaceAllForTesting([fixtureHost])
        defer {
            HostStore.shared.replaceAllForTesting(savedHosts)
            HostStore.directoryOverride = savedHostDirectory
            ComposerDraftStore.directoryOverride = savedDraftDirectory
            try? FileManager.default.removeItem(at: folder)
        }
        let model = AppModel()
        let session = SessionSummary(key: "claude:detail-\(UUID().uuidString)", runtime: "claude", title: "Image detail")
        let store = ConversationStore(sessionKey: session.key, client: nil, live: false)
        let seed = ChatImageLoader(client: nil, hostID: fixtureHost.hostID, sessionKey: session.key)
        seed.localPreview = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 100)).image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 180, height: 100))
        }
        let refs = (1...5).map { "corral-preview://detail-\($0).png" }
        for ref in refs { _ = await seed.load(seq: 1, ref: ref, tier: seed.inlineTier()) }
        let text = refs.enumerated().map { "Before \($0.offset)\n\n![Image \($0.offset)](\($0.element))\n\nAfter \($0.offset)" }.joined(separator: "\n\n")
        try Self.applyDetailMessage(text, to: store)
        ComposerDraftStore.save(hostID: fixtureHost.hostID, sessionKey: session.key, text: "Saved detail draft")
        let host = UIHostingController(rootView: Self.detailRoot(model: model, session: session, store: store))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let deadline = Date().addingTimeInterval(3)
        repeat {
            host.view.layoutIfNeeded()
            if Self.imageAttachments(in: host.view).count == 5 { break }
            try await Task.sleep(for: .milliseconds(20))
        } while Date() < deadline
        try await verify(host, model, session, store)
    }

    private static func detailRoot(model: AppModel, session: SessionSummary, store: ConversationStore) -> AnyView {
        AnyView(SessionDetailView(session: session, injectedStore: store)
            .id(ObjectIdentifier(store))
            .environment(model))
    }

    private static func applyDetailMessage(_ text: String, to store: ConversationStore) throws {
        let messages = [RichMessage(seq: 1, role: "assistant", text: text)]
        let list = try JSONSerialization.jsonObject(with: JSONEncoder().encode(messages))
        let data = try JSONSerialization.data(withJSONObject: ["messages": list, "oldest_seq": 1, "newest_seq": 1])
        store.applySnapshot(try JSONDecoder().decode(SessionMessagesResponse.self, from: data))
    }

    private static func imageAttachments(in view: UIView) -> [ChatImageAttachment] {
        descendants(of: view).compactMap { $0 as? UITextView }.flatMap { textView in
            var images: [ChatImageAttachment] = []
            let text = textView.attributedText ?? NSAttributedString()
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if let image = value as? ChatImageAttachment { images.append(image) }
            }
            return images
        }
    }

    func testCappedMediaTextKeepsItsOffsetAcrossUnchangedRefreshes() async throws {
        let loader = ChatImageLoader(client: nil, hostID: "scroll-fixture", sessionKey: "fixture")
        loader.localPreview = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        }
        let ref = "corral-preview://scroll.png"
        _ = await loader.load(seq: 1, ref: ref, tier: loader.inlineTier())
        let paragraph = "### Reading position 中文\n\nThis is a long message with **formatted text**, links and native selection.\n\n"
        var source = String(repeating: paragraph, count: 18) + "![Inline preview](\(ref))\n\n" + String(repeating: paragraph, count: 18)
        func content() -> SelectableAttributedText {
            SelectableAttributedText(attributed: loader.rendered(text: source, dark: false, seq: 1), maxHeight: 280)
        }
        let host = UIHostingController(rootView: content())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 340, height: 500))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let size = host.sizeThatFits(in: CGSize(width: 320, height: 2000))
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.layoutIfNeeded()
        let view = try XCTUnwrap(Self.descendants(of: host.view).compactMap { $0 as? UITextView }.first)
        for _ in 0..<30 where !view.isScrollEnabled { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(view.isScrollEnabled)
        XCTAssertNil(view.textLayoutManager, "Capped text must share its exact TextKit 1 sizing engine")
        XCTAssertLessThanOrEqual(view.bounds.height, 281)
        view.layoutIfNeeded()
        view.setContentOffset(CGPoint(x: 0, y: 440), animated: false)
        let before = view.contentOffset.y
        let height = view.contentSize.height
        for _ in 0..<6 {
            host.rootView = content()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(view.contentOffset.y, before, accuracy: 1, "Unchanged media refresh jumped the inner viewport")
            XCTAssertEqual(view.contentSize.height, height, accuracy: 1, "Unchanged media refresh changed the inner scroll range")
        }
        for step in (0...24).map({ $0 * 30 }) + (0...24).reversed().map({ $0 * 30 }) {
            view.setContentOffset(CGPoint(x: 0, y: step), animated: false)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
            XCTAssertEqual(view.contentOffset.y, CGFloat(step), accuracy: 1, "Up/down native scrolling jumped")
            XCTAssertEqual(view.contentSize.height, height, accuracy: 1, "Scrolling changed the native scroll range")
        }
        view.setContentOffset(CGPoint(x: 0, y: height * 0.7), animated: false)
        let layout = view.layoutManager
        let glyph = layout.glyphIndex(for: CGPoint(x: 0, y: view.contentOffset.y), in: view.textContainer)
        let character = layout.characterIndexForGlyph(at: glyph)
        let oldRect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer)
        let oldRelativeY = oldRect.minY - view.contentOffset.y
        loader.localPreview = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 1200)).image { context in
            UIColor.systemBlue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 1200))
        }
        let larger = "corral-preview://larger.png"
        _ = await loader.load(seq: 1, ref: larger, tier: loader.inlineTier())
        source = source.replacingOccurrences(of: ref, with: larger)
        host.rootView = content()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(40))
        let newGlyph = layout.glyphRange(forCharacterRange: NSRange(location: character, length: 1), actualCharacterRange: nil)
        let newRect = layout.boundingRect(forGlyphRange: newGlyph, in: view.textContainer)
        XCTAssertEqual(newRect.minY - view.contentOffset.y, oldRelativeY, accuracy: 1, "Image reflow displaced the visible reading anchor")
    }

    func testMediaPresentationEqualityKeepsActualAttributeChanges() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40)).image { _ in UIColor.systemGreen.setFill() }
        func value(ref: String = "image.png", foreground: UIColor = .label) -> AttributedString {
            let text = NSMutableAttributedString(string: "Before\n", attributes: [.foregroundColor: foreground])
            text.append(NSAttributedString(attachment: ChatImageAttachment(ref: ref, alt: "Image", image: image, displayScale: 1, open: {})))
            return AttributedString(text)
        }
        XCTAssertTrue(ChatTextPresentation.matches(value(), value()))
        XCTAssertFalse(ChatTextPresentation.matches(value(), value(ref: "other.png")))
        XCTAssertFalse(ChatTextPresentation.matches(value(), value(foreground: .systemRed)))
    }

    func testMarkdownImageLinksRenderInlineAfterParagraphWithoutBottomPileAndPreserveBubbleCap() async throws {
        let homeRef = "file:///tmp/corral-test/beautified-home-light.png"
        let failureRef = "file:///tmp/corral-test/beautified-failure-dark.png"
        let iconRef = "file:///tmp/corral-test/AppIcon-1024.png"
        let markdown = """
        已完成视觉与交互重构验证，对照如下：

        | 场景 | 截图 | 说明 |
        |---|---|---|
        | 主页浅色 | [beautified-home-light.png](\(homeRef)) | 暖白工艺画布 |
        | 失败深色 | [beautified-failure-dark.png](\(failureRef)) | 中文诊断文案 |

        默认系统蓝与经典图标 ([AppIcon-1024.png](\(iconRef))) 毫无呼应；解锁页更是空旷。

        **重设计思路**：
        - 去掉多余的复数列表外壳。
        """

        let refs = ChatImageReference.references(in: markdown)
        XCTAssertEqual(refs.filter { $0.kind == .explicit }.count, 3)
        XCTAssertTrue(refs.filter { $0.kind == .mention }.isEmpty)

        func makeShot(size: CGSize, bg: UIColor, accent: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: size).image { ctx in
                bg.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                accent.setFill()
                ctx.fill(CGRect(x: 24, y: 24, width: size.width - 48, height: 64))
            }
        }

        let loader = ChatImageLoader(client: nil, hostID: "inline-link-test", sessionKey: "s-inline")
        loader.seedDebugPreview(makeShot(size: CGSize(width: 400, height: 860), bg: .systemGray6, accent: .systemOrange), seq: 1, ref: homeRef)
        loader.seedDebugPreview(makeShot(size: CGSize(width: 400, height: 860), bg: .darkGray, accent: .systemTeal), seq: 1, ref: failureRef)
        loader.seedDebugPreview(makeShot(size: CGSize(width: 512, height: 512), bg: .systemBrown, accent: .systemYellow), seq: 1, ref: iconRef)

        let renderedNS = NSAttributedString(loader.rendered(text: markdown, dark: false, seq: 1))
        var preAttachments: [ChatImageAttachment] = []
        var attachmentLocations: [Int] = []
        renderedNS.enumerateAttribute(.attachment, in: NSRange(location: 0, length: renderedNS.length)) { value, range, _ in
            if let attachment = value as? ChatImageAttachment {
                preAttachments.append(attachment)
                attachmentLocations.append(range.location)
            }
        }
        XCTAssertEqual(preAttachments.count, 3, "Expected all 3 Markdown image links to render as inline attachments")
        XCTAssertTrue(preAttachments.allSatisfy { $0.image != nil })
        XCTAssertTrue(preAttachments.allSatisfy { $0.bounds.height > 40 && $0.bounds.height <= 280 })

        let plain = renderedNS.string as NSString
        let splitGuard = plain.range(of: "AppIcon-1024.png)")
        let afterProse = plain.range(of: "毫无呼应；解锁页更是空旷。")
        let nextHeading = plain.range(of: "重设计思路")
        XCTAssertNotEqual(splitGuard.location, NSNotFound)
        XCTAssertNotEqual(afterProse.location, NSNotFound)
        XCTAssertNotEqual(nextHeading.location, NSNotFound)
        XCTAssertEqual(NSMaxRange(splitGuard) + 1, afterProse.location, "Mid-sentence prose after image link must stay contiguous")
        XCTAssertGreaterThan(attachmentLocations[2], afterProse.location)
        XCTAssertLessThan(attachmentLocations[2], nextHeading.location)

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        defer { previousWindow?.makeKeyAndVisible() }

        let message = RichMessage(seq: 1, role: "assistant", text: markdown)

        let cappedHost = UIHostingController(
            rootView: MessageBubbleView(message: message)
                .environment(\.chatImageLoader, loader)
                .frame(width: 358, alignment: .leading)
                .background(Color(uiColor: .systemGroupedBackground))
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1400)
        window.rootViewController = cappedHost
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let cappedSize = cappedHost.sizeThatFits(in: CGSize(width: 358, height: 2000))
        let liveCap = MessageBubbleLayout.maxTextHeight() + MessageBubbleLayout.bubbleVerticalPadding
        XCTAssertLessThanOrEqual(cappedSize.height, liveCap + 2, "Inlined images must respect the 50% screen height bubble cap")

        cappedHost.view.frame = CGRect(origin: .zero, size: CGSize(width: 358, height: cappedSize.height))
        cappedHost.view.setNeedsLayout()
        cappedHost.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        cappedHost.view.layoutIfNeeded()

        let cappedTV = try XCTUnwrap(Self.descendants(of: cappedHost.view).compactMap { $0 as? UITextView }.first)
        var mountedAttachments: [ChatImageAttachment] = []
        cappedTV.attributedText.enumerateAttribute(.attachment, in: NSRange(location: 0, length: cappedTV.attributedText.length)) { value, _, _ in
            if let attachment = value as? ChatImageAttachment {
                mountedAttachments.append(attachment)
            }
        }
        XCTAssertEqual(mountedAttachments.count, 3)

        let fullHost = UIHostingController(
            rootView: MessageBubbleView(message: message, bubbleTextCap: nil)
                .environment(\.chatImageLoader, loader)
                .frame(width: 358, alignment: .leading)
                .padding(8)
                .background(Color(uiColor: .systemGroupedBackground))
        )
        window.rootViewController = fullHost
        let fullSize = fullHost.sizeThatFits(in: CGSize(width: 374, height: 3000))
        fullHost.view.frame = CGRect(origin: .zero, size: CGSize(width: 374, height: fullSize.height))
        fullHost.view.setNeedsLayout()
        fullHost.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        fullHost.view.layoutIfNeeded()

        let fullImage = UIGraphicsImageRenderer(size: fullHost.view.bounds.size).image { _ in
            fullHost.view.drawHierarchy(in: fullHost.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: fullImage)
        attachment.name = "inline-markdown-image-links-bubble"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSameCharactersUpdateNativeLinkAttributes() throws {
        let text = "Unchanged words with new link"
        let host = UIHostingController(rootView: SelectableAttributedText(attributed: AttributedString(text)))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        var linked = AttributedString(text)
        linked.link = URL(string: "https://example.com/updated")
        host.rootView = SelectableAttributedText(attributed: linked)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let textView = try XCTUnwrap(Self.descendants(of: host.view).compactMap { $0 as? UITextView }.first)
        XCTAssertNotNil(textView.attributedText.attribute(.link, at: 0, effectiveRange: nil))
    }

    func testIndentedTextFitsItsFinalHuggingWidth() throws {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = 40
        paragraph.headIndent = 40
        let native = NSAttributedString(string: String(repeating: "Some 中文 words with wrapping. ", count: 12),
                                        attributes: [.paragraphStyle: paragraph])
        let text = try AttributedString(native, including: \.uiKit)
        let host = UIHostingController(rootView: SelectableAttributedText(attributed: text))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 220, height: 2000))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let size = host.sizeThatFits(in: CGSize(width: 220, height: 2000))
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.layoutIfNeeded()
        let textView = try XCTUnwrap(Self.descendants(of: host.view).compactMap { $0 as? UITextView }.first)
        let drawn = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertEqual(textView.bounds.height, drawn.height, accuracy: 1)
    }

    func testAssistantBubbleFillsContentWidthNotFixed300() {
        let text = String(repeating: "这段助手回复应该铺满内容区，左右只留对话页边距。", count: 6)
        let host = UIHostingController(
            rootView: MessageBubbleView(message: RichMessage(seq: 1, role: "assistant", text: text))
        )
        let contentWidth: CGFloat = 358
        let size = host.sizeThatFits(in: CGSize(width: contentWidth, height: 2000))
        XCTAssertEqual(
            size.width,
            contentWidth,
            accuracy: 1,
            "助手气泡应铺满内容区，而不是卡在固定窄宽"
        )
        XCTAssertGreaterThan(size.width, 300)
    }

    func testLongMessageBubbleTallerThanSingleLine() {
        let text = String(repeating: "多行消息必须完整换行显示，不能只剩一行。", count: 6)
        let host = UIHostingController(
            rootView: MessageBubbleView(message: RichMessage(seq: 2, role: "assistant", text: text))
        )
        let size = host.sizeThatFits(in: CGSize(width: 358, height: 4000))
        // One body line + vertical padding is well under ~50pt; wrapped copy is taller.
        XCTAssertGreaterThan(
            size.height,
            56,
            "SelectableAttributedText must size to wrapped height inside ScrollView parents"
        )
    }

    func testShortSelectableTextHugsContentWidth() {
        let host = UIHostingController(
            rootView: SelectableAttributedText(
                attributed: AttributedString("ok"),
                foreground: .white,
                tint: .white,
                fontStyle: .bubbleBody
            )
        )
        let size = host.sizeThatFits(in: CGSize(width: 358, height: 2000))
        XCTAssertLessThan(
            size.width,
            80,
            "短文案应按内容收紧，sizeThatFits 不得直接回传提议宽度"
        )
    }

    func testShortUserBubbleHugsInsteadOfStretchingRow() {
        // Regression: wrapping bubble text in GeometryReader + maxWidth infinity
        // stretched "可以" across the conversation row like a full-width button.
        // MessageBubbleView's HStack includes a leading Spacer, so the *row* is
        // full width by design — assert on the text view and overall height.
        let textHost = UIHostingController(
            rootView: SelectableAttributedText(
                attributed: AttributedString("可以"),
                foreground: .white,
                tint: .white,
                fontStyle: .bubbleBody,
                maxHeight: MessageBubbleLayout.maxTextHeight(screenHeight: 852)
            )
        )
        let textSize = textHost.sizeThatFits(in: CGSize(width: 358, height: 2000))
        XCTAssertLessThan(
            textSize.width,
            80,
            "短用户文案必须按内容收紧，不得回传提议宽度"
        )
        XCTAssertLessThan(textSize.height, 48, "短文案高度应贴近一行")

        let rowHost = UIHostingController(
            rootView: MessageBubbleView(message: RichMessage(seq: 3, role: "user", text: "可以"))
        )
        let rowSize = rowHost.sizeThatFits(in: CGSize(width: 358, height: 2000))
        XCTAssertLessThan(rowSize.height, 80, "短用户气泡行高不得被 GeometryReader 撑高")
    }

    /// The bubble frame must match the text view's own layout. A taller frame
    /// shows as a blank band under the reply (2026-10-05 Mac defect, where
    /// `boundingRect` sizing ran ahead of the drawn layout on long Markdown).
    func testBubbleFrameMatchesTextLayoutForMarkdownReplies() throws {
        let reply = """
        **修复**：列表数据本身保证不重复，侧栏分组时每个会话只归第一个认领它的组；之前缓存在本机的旧列表读出时也会先去重。
        - **Mac**：已修复，0.3.4 已装到"应用程序"，连接正常，分组显示正确。
        - **iPhone**：手机和 Mac 共用这部分代码，同一处修复覆盖两端（[装包页](https://example.com/a/corral)）。
        - **终端界面**：不受影响。开发机加会话进组时会把它从其他组移走、去掉重复成员。

        参考：[Apple 开发者论坛：列表里多个可展开组同时移动时行错位](https://developer.apple.com/forums/thread/742008)
        """
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 430, height: 2400))
        for width in stride(from: CGFloat(240), through: 420, by: 7) {
            let host = UIHostingController(rootView: SelectableAttributedText(
                attributed: ChatMarkdown.attributed(reply), fontStyle: .bubbleBody
            ))
            window.rootViewController = host
            window.isHidden = false
            let size = host.sizeThatFits(in: CGSize(width: width, height: 2400))
            host.view.frame = CGRect(origin: .zero, size: CGSize(width: width, height: size.height))
            host.view.layoutIfNeeded()
            let textView = try XCTUnwrap(Self.descendants(of: host.view).compactMap { $0 as? UITextView }.first)
            let drawn = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)).height
            XCTAssertEqual(textView.bounds.height, drawn, accuracy: 2, "Bubble frame must match drawn text at width \(width)")
        }
        window.isHidden = true
    }

    private static func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    func testOverlongBubbleCapsAtFiftyPercentScreenHeight() {
        let text = String(repeating: "超长消息应在气泡内滚动，而不是占满整条时间线。\n", count: 120)
        let host = UIHostingController(
            rootView: MessageBubbleView(message: RichMessage(seq: 4, role: "assistant", text: text))
        )
        let screenHeight: CGFloat = 852
        let size = host.sizeThatFits(in: CGSize(width: 358, height: 20_000))
        // Production uses the live screen; sizeThatFits here still applies that same
        // live cap. Assert against the live screen so the test matches runtime.
        let liveCap = MessageBubbleLayout.maxTextHeight() + MessageBubbleLayout.bubbleVerticalPadding
        XCTAssertLessThanOrEqual(
            size.height,
            liveCap + 2,
            "超长气泡高度不得超过屏高 50%（含气泡上下内边距）"
        )
        XCTAssertGreaterThan(size.height, 100, "封顶后仍应保留可读高度")
        XCTAssertEqual(
            MessageBubbleLayout.maxTextHeight(screenHeight: screenHeight),
            max(screenHeight * 0.5 - 24, 44),
            accuracy: 0.5
        )
    }

    func testAssistantBubbleContrastsGroupedPageInLightMode() {
        // Chat page uses Pine Slate PageCanvas and assistant bubbles use ElevatedCanvas.
        // Verify they remain visually distinct in both light and dark appearances.
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let page = UIColor(Palette.pageCanvas).resolvedColor(with: traits)
            let bubble = UIColor(Palette.assistantBubble).resolvedColor(with: traits)
            XCTAssertNotEqual(
                bubble.cgColor,
                page.cgColor,
                "Assistant bubble must contrast the chat page in \(style == .dark ? "dark" : "light") mode"
            )
        }
    }

    func testUserMultiLineBubbleStaysInsideScrollContentMargins() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        defer { previousWindow?.makeKeyAndVisible() }

        let userText = "移动端给 antigravity 发消息没有 steering 而是 follow up 好像需要多按个 alt+m 的快捷键才会 steering"
        let assistantText = "已通过全部 3425 项 CLI CI 测试（0 失败）且 iOS Debug 无新增编译警告，正在截取 MarkdownFileViewer 模拟器浅色/深色画面。"
        let host = UIHostingController(
            rootView: ChatScrollView(
                scrollToLatestRequest: 0,
                latestID: "user",
                scrollToMessageID: .constant(nil)
            ) {
                EmptyView()
            } content: {
                MessageBubbleView(message: RichMessage(seq: 1, role: "assistant", text: assistantText))
                    .id("assistant")
                MessageBubbleView(message: RichMessage(seq: -1, role: "user", text: userText, delivery: .pending))
                    .id("user")
            }
            .frame(width: 390, height: 844)
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        host.view.layoutIfNeeded()

        let textViews = Self.descendants(of: host.view).compactMap { $0 as? UITextView }
        XCTAssertEqual(textViews.count, 2)
        let assistantTV = try XCTUnwrap(textViews.first { $0.text.contains("3425") })
        let userTV = try XCTUnwrap(textViews.first { $0.text.contains("steering") })
        let assistantRect = assistantTV.convert(assistantTV.bounds, to: host.view)
        let userRect = userTV.convert(userTV.bounds, to: host.view)
        XCTAssertEqual(userTV.contentInsetAdjustmentBehavior, .never)
        XCTAssertFalse(userTV.adjustsFontForContentSizeCategory)

        for scale in [CGFloat(0.85), 0.92, 1.0, 1.15, 1.3] {
            for width in stride(from: CGFloat(240), through: 440, by: 20) {
                let dHost = UIHostingController(
                    rootView: MessageBubbleView(
                        message: RichMessage(seq: -1, role: "user", text: userText, delivery: .pending),
                        sessionTextScale: scale
                    )
                    .environment(\.sessionTextScale, scale)
                    .frame(width: width - 32)
                )
                let dWin = UIWindow(windowScene: scene)
                dWin.frame = CGRect(x: 0, y: 0, width: width, height: 844)
                dWin.rootViewController = dHost
                dWin.isHidden = false
                dHost.view.layoutIfNeeded()
                let tv = try XCTUnwrap(Self.descendants(of: dHost.view).compactMap { $0 as? UITextView }.first)
                let drawn = tv.sizeThatFits(CGSize(width: tv.bounds.width, height: .greatestFiniteMagnitude))
                let usedR = tv.layoutManager.usedRect(for: tv.textContainer)
                XCTAssertLessThanOrEqual(
                    tv.bounds.width - ceil(usedR.maxX),
                    2,
                    "Extra horizontal padding inside user bubble at scale=\(scale) width=\(width): bounds=\(tv.bounds) used=\(usedR)"
                )
                XCTAssertEqual(
                    tv.bounds.height,
                    ceil(drawn.height),
                    accuracy: 2,
                    "Vertical padding/clipping mismatch at scale=\(scale) width=\(width): bounds=\(tv.bounds) drawn=\(drawn)"
                )
                dWin.isHidden = true
            }
        }

        // Also test mounted SessionDetailView at 393pt width with an assistant + user message.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let savedHostDir = HostStore.directoryOverride
        let savedDraftDir = ComposerDraftStore.directoryOverride
        let savedHosts = HostStore.shared.hosts
        HostStore.directoryOverride = folder
        ComposerDraftStore.directoryOverride = folder
        defer {
            HostStore.shared.replaceAllForTesting(savedHosts)
            HostStore.directoryOverride = savedHostDir
            ComposerDraftStore.directoryOverride = savedDraftDir
            try? FileManager.default.removeItem(at: folder)
        }
        let fixtureHost = HostInfo(hostID: "bubble-host-\(UUID().uuidString)", name: "Fixture", publicKeyHex: String(repeating: "0", count: 64))
        HostStore.shared.replaceAllForTesting([fixtureHost])
        let appModel = AppModel()
        let detailSession = SessionSummary(key: "antigravity:bubble-repro", runtime: "antigravity", title: "Repro")
        let detailStore = ConversationStore(sessionKey: detailSession.key, client: nil, live: false)
        try Self.applyDetailMessage(assistantText, to: detailStore)
        let detailHost = UIHostingController(rootView: Self.detailRoot(model: appModel, session: detailSession, store: detailStore))
        let detailWin = UIWindow(windowScene: scene)
        detailWin.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        detailWin.rootViewController = detailHost
        detailWin.makeKeyAndVisible()
        defer { detailWin.isHidden = true }
        detailHost.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        detailStore.enqueueLocalUser(userText)
        detailHost.view.setNeedsLayout()
        detailHost.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        detailHost.view.layoutIfNeeded()
        let dUserTV = try XCTUnwrap(Self.descendants(of: detailHost.view).compactMap { $0 as? UITextView }.first(where: { $0.text.contains("steering") }))
        let dUsed = dUserTV.layoutManager.usedRect(for: dUserTV.textContainer)
        let dDrawn = dUserTV.sizeThatFits(CGSize(width: dUserTV.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertLessThanOrEqual(dUserTV.bounds.width - ceil(dUsed.maxX), 2)
        XCTAssertEqual(dUserTV.bounds.height, ceil(dDrawn.height), accuracy: 2)

        // User bubble has horizontal padding Space.base inside its background, so the
        // text's trailing edge must sit inside the scroll content column (12..370 -> 354).
        let bubbleContentTrailingEdge = assistantRect.minX - Space.base + (390 - Space.base * 2) - Space.base
        XCTAssertLessThanOrEqual(
            userRect.maxX,
            bubbleContentTrailingEdge + 2,
            "User bubble text overflowed trailing margin: userRect=\(userRect) maxAllowed=\(bubbleContentTrailingEdge)"
        )
    }

    func testLowerTierDiskCacheFallbackRendersInlineImageWhenHigherTierMissing() {
        let loader = ChatImageLoader(
            client: nil,
            hostID: "tier-fallback-\(UUID().uuidString)",
            sessionKey: "pi:b6cd8f6f"
        )
        let ref = "/tmp/coco.dFxR9g/coco-studio.png"
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 90)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
        }
        guard let png = image.pngData() else {
            return XCTFail("Failed to encode fixture PNG")
        }
        loader.seedDebugDiskOnlyPreview(png, seq: 45, ref: ref, tier: .medium)
        defer { loader.removeDebugDiskPreview(seq: 45, ref: ref, tier: .medium) }

        // Strict >= .high lookup stays nil so LAN can still upgrade when online.
        XCTAssertNil(loader.cachedImage(seq: 45, ref: ref, tier: .high))
        // Fallback lookup returns the valid lower-tier disk preview.
        XCTAssertNotNil(loader.bestCachedImage(seq: 45, ref: ref, preferredTier: .high))

        // Even if the higher tier was previously marked failed/missing, the valid
        // lower-tier cached preview still renders inline instead of bare alt text.
        loader.seedDebugNegativeState(seq: 45, ref: ref, tier: .high)
        let rendered = loader.rendered(text: "直接看图。\n\n![Coco 新版](\(ref))", dark: false, seq: 45)
        let ns = NSAttributedString(rendered)
        var attachments: [ChatImageAttachment] = []
        ns.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if let att = value as? ChatImageAttachment { attachments.append(att) }
        }
        XCTAssertEqual(attachments.count, 1)
        XCTAssertFalse(attachments[0].isPlaceholder, "Lower-tier disk copy must render as a real inline image")
    }

    func testSameInstanceClientReconnectClearsStaleFailuresAndBumpsGeneration() {
        let client = RemoteClient(
            devicePrivateKey: Data(repeating: 0x22, count: 32),
            addressDiscovery: { _ in [] }
        )
        defer { client.disconnect() }

        let sameHostID = "same-client-\(UUID().uuidString)"
        let loader = ChatImageLoader(
            client: client,
            hostID: sameHostID,
            sessionKey: "pi:reconnect-test"
        )
        let ref = "/tmp/coco.dFxR9g/coco-materials.png"
        loader.seedDebugNegativeState(seq: 49, ref: ref, tier: .medium)
        XCTAssertTrue(loader.hasDebugNegativeState(seq: 49, ref: ref, tier: .medium))

        let initialClientGen = loader.clientGeneration
        let initialRev = loader.revision

        // Simulate in-place hello handshake succeeding on the SAME RemoteClient instance and host.
        client.supportsMediaImage = true
        client.connectionGeneration &+= 1
        loader.bind(client: client, hostID: sameHostID)

        XCTAssertGreaterThan(loader.clientGeneration, initialClientGen)
        XCTAssertGreaterThan(loader.revision, initialRev)
        XCTAssertFalse(
            loader.hasDebugNegativeState(seq: 49, ref: ref, tier: .medium),
            "In-place reconnect must clear stale missing/failedRefs entries"
        )
    }

    func testCocoSpacePaddedAndStandardMarkdownImagesRenderInlineAttachments() async throws {
        let loader = ChatImageLoader(
            client: nil,
            hostID: "coco-markdown-\(UUID().uuidString)",
            sessionKey: "pi:b6cd8f6f"
        )
        let preview = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 100)).image { ctx in
            UIColor.systemBrown.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        }
        loader.seedDebugPreview(preview, seq: 18, ref: "/tmp/coco.dFxR9g/coco-whole.png")
        loader.seedDebugPreview(preview, seq: 45, ref: "/tmp/coco.dFxR9g/coco-studio.png")
        defer {
            for tier in ChatImageTier.allCases {
                loader.removeDebugDiskPreview(seq: 18, ref: "/tmp/coco.dFxR9g/coco-whole.png", tier: tier)
                loader.removeDebugDiskPreview(seq: 45, ref: "/tmp/coco.dFxR9g/coco-studio.png", tier: tier)
            }
        }

        let cases: [(seq: Int, alt: String, markdown: String)] = [
            (45, "Coco 新版", "直接看图。\n\n![Coco 新版](/tmp/coco.dFxR9g/coco-studio.png)"),
            (18, "Coco", "一颗完整的小椰子。\n\n![Coco]( /tmp/coco.dFxR9g/coco-whole.png )"),
        ]
        for item in cases {
            let rendered = loader.rendered(text: item.markdown, dark: false, seq: item.seq)
            let ns = NSAttributedString(rendered)
            var attachments: [ChatImageAttachment] = []
            ns.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
                if let att = value as? ChatImageAttachment { attachments.append(att) }
            }
            XCTAssertEqual(attachments.count, 1, "Expected inline attachment for \(item.markdown)")
            XCTAssertEqual(attachments.first?.alt, item.alt)
            XCTAssertEqual(attachments.first?.isPlaceholder, false)
        }
    }

    func testInlineImageLinkMatchingEmbeddedMarkdownImageDoesNotDuplicateAttachment() {
        let loader = ChatImageLoader(
            client: nil,
            hostID: "dedup-inline-\(UUID().uuidString)",
            sessionKey: "antigravity:test"
        )
        let preview = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 800)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 800))
        }
        let path = "/tmp/corral-dedup/compare-1.jpg"
        let fileURL = "file:///tmp/corral-dedup/compare-1.jpg"
        loader.seedDebugPreview(preview, seq: 11, ref: path)
        loader.seedDebugPreview(preview, seq: 11, ref: fileURL)
        defer {
            for tier in ChatImageTier.allCases {
                loader.removeDebugDiskPreview(seq: 11, ref: path, tier: tier)
                loader.removeDebugDiskPreview(seq: 11, ref: fileURL, tier: tier)
            }
        }

        let markdown = """
        ![改前 vs 改后](\(path))

        点击看原图：[compare-1.jpg](\(fileURL))
        """
        let rendered = loader.rendered(text: markdown, dark: true, seq: 11)
        let ns = NSAttributedString(rendered)
        var attachments: [ChatImageAttachment] = []
        var linkURLs: [URL] = []
        ns.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if let att = value as? ChatImageAttachment { attachments.append(att) }
        }
        ns.enumerateAttribute(.link, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if let url = value as? URL { linkURLs.append(url) }
        }
        XCTAssertEqual(attachments.count, 1, "Duplicate file:// link for an already-embedded Markdown image must not render a second attachment")
        XCTAssertTrue(linkURLs.contains(where: { $0.absoluteString == fileURL }), "The original clickable link must remain intact")
    }

    func testChatImageAttachmentCachesDisplayScaledRasterForBounds() throws {
        ChatImageAttachment.purgeScaledCache()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let large = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 1200), format: format).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        }
        let attachment = ChatImageAttachment(
            ref: "/tmp/board-1.jpg",
            alt: "Board",
            image: large,
            displayScale: 2,
            open: {}
        )
        let bounds = CGRect(x: 0, y: 0, width: 373, height: 280)
        let first = try XCTUnwrap(attachment.image(forBounds: bounds, textContainer: nil, characterIndex: 0))
        let second = try XCTUnwrap(attachment.image(forBounds: bounds, textContainer: nil, characterIndex: 0))
        XCTAssertTrue(first === second, "Repeated tile redraws must hit the scaled bitmap cache")
        XCTAssertEqual(first.scale, 2, accuracy: 0.01)
        XCTAssertEqual(first.cgImage?.width, 746)
        XCTAssertEqual(first.cgImage?.height, 560)
    }

    func testCappedBubbleAvoidsOffscreenLayerMaskWhenUsingExternalEdgeFades() async throws {
        let paragraph = "Scroll performance regression paragraph with enough lines to overflow the half-screen bubble cap cleanly.\n\n"
        let longText = String(repeating: paragraph, count: 24)
        let message = RichMessage(seq: 7, role: "assistant", text: longText)
        let host = UIHostingController(
            rootView: MessageBubbleView(message: message, bubbleTextCap: 240)
                .frame(width: 360, alignment: .leading)
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 320)
        host.view.layoutIfNeeded()
        let textView = try XCTUnwrap(Self.descendants(of: host.view).compactMap { $0 as? UITextView }.first)
        for _ in 0..<30 where !textView.isScrollEnabled {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(textView.isScrollEnabled)
        textView.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        textView.layoutIfNeeded()
        XCTAssertNil(textView.layer.mask, "Capped MessageBubbleView text must use external fade overlays instead of offscreen CALayer.mask")
    }

    func testLightboxFullTierFetchInvalidatesRenderedCacheAndHealsInlinePlaceholder() async throws {
        let png = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120)).image { ctx in
                UIColor.systemBlue.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
            }.pngData()
        )
        let ref = "tmp/activity-acceptance/lock-screen.png"
        let markdown = "![锁屏实时活动](\(ref))"
        struct SimulatedTimeout: Error {}

        let loader = ChatImageLoader(
            client: nil,
            hostID: "ios-lightbox-backfill-\(UUID().uuidString)",
            sessionKey: "pi:c4bb7e01",
            fetcher: { _, _, tier in
                if tier != .full { throw SimulatedTimeout() }
                return .init(data: png, mime: "image/png", hostFlaggedAnimated: false)
            },
            retryDelays: [30.0]
        )
        defer {
            for tier in ChatImageTier.allCases {
                loader.removeDebugDiskPreview(seq: 190, ref: ref, tier: tier)
            }
        }

        let initial = NSAttributedString(loader.rendered(text: markdown, dark: false, seq: 190))
        var initialAtts: [ChatImageAttachment] = []
        initial.enumerateAttribute(.attachment, in: NSRange(location: 0, length: initial.length)) { val, _, _ in
            if let att = val as? ChatImageAttachment { initialAtts.append(att) }
        }
        XCTAssertEqual(initialAtts.count, 1)
        XCTAssertTrue(initialAtts[0].isPlaceholder)

        _ = await loader.load(seq: 190, ref: ref, tier: loader.inlineTier())
        let revBefore = loader.revision
        let fullURL = await loader.fullImageFile(seq: 190, ref: ref, name: "锁屏实时活动")
        XCTAssertNotNil(fullURL)
        XCTAssertGreaterThan(loader.revision, revBefore)

        let healed = NSAttributedString(loader.rendered(text: markdown, dark: false, seq: 190))
        var healedAtts: [ChatImageAttachment] = []
        healed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: healed.length)) { val, _, _ in
            if let att = val as? ChatImageAttachment { healedAtts.append(att) }
        }
        XCTAssertEqual(healedAtts.count, 1)
        XCTAssertFalse(healedAtts[0].isPlaceholder, "Full-tier fetch must invalidate renderedCache and heal inline placeholder")
    }

    func testTransientImageFailureAutoRetriesWithoutReconnect() async throws {
        let png = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100)).image { ctx in
                UIColor.systemGreen.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
            }.pngData()
        )
        let ref = "tmp/activity-acceptance/island.png"
        let markdown = "![灵动岛](\(ref))"
        struct SimulatedTimeout: Error {}
        @MainActor final class Counter { var count = 0 }
        let attempts = Counter()

        let loader = ChatImageLoader(
            client: nil,
            hostID: "ios-retry-\(UUID().uuidString)",
            sessionKey: "pi:c4bb7e01",
            fetcher: { _, _, _ in
                attempts.count += 1
                if attempts.count == 1 { throw SimulatedTimeout() }
                return .init(data: png, mime: "image/png", hostFlaggedAnimated: false)
            },
            retryDelays: [0.03, 0.06]
        )
        defer {
            for tier in ChatImageTier.allCases {
                loader.removeDebugDiskPreview(seq: 190, ref: ref, tier: tier)
            }
        }

        _ = loader.rendered(text: markdown, dark: false, seq: 190)
        for _ in 0..<80 {
            let ns = NSAttributedString(loader.rendered(text: markdown, dark: false, seq: 190))
            var healed = false
            ns.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ns.length)) { val, _, _ in
                if let att = val as? ChatImageAttachment, !att.isPlaceholder { healed = true }
            }
            if healed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThanOrEqual(attempts.count, 2)
        let finalNS = NSAttributedString(loader.rendered(text: markdown, dark: false, seq: 190))
        var finalAtts: [ChatImageAttachment] = []
        finalNS.enumerateAttribute(.attachment, in: NSRange(location: 0, length: finalNS.length)) { val, _, _ in
            if let att = val as? ChatImageAttachment { finalAtts.append(att) }
        }
        XCTAssertEqual(finalAtts.count, 1)
        XCTAssertFalse(finalAtts[0].isPlaceholder)
    }
}
#endif
