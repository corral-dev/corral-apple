#if os(iOS)
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import Corral

@Observable @MainActor private final class UserPromptsFixture {
    var prompts: [RichMessage] = []
}

private struct UserPromptsFixtureView: View {
    let fixture: UserPromptsFixture
    var body: some View { UserPromptsView(prompts: fixture.prompts) }
}

@MainActor
final class UserPromptsLayoutTests: XCTestCase {
    func testLongSheetShowsLatestOnOpenAndAfterAppend() async throws {
        let fixture = UserPromptsFixture()
        fixture.prompts = messages(0..<40)
        let (window, previous) = try mount(fixture)
        defer { unmount(window, previous: previous) }
        let scroll = try await promptScroll(in: window)
        try await settle()
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height + 100)
        assertAtBottom(scroll, "opening the sheet")
        let openedText = try recordWindow(window, name: "prompt-list-open")
        XCTAssertTrue(openedText.contains("Prompt 39"),
                      "The newest prompt must be drawn. Recognized: \(openedText)")

        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        try await settle()
        XCTAssertGreaterThan(bottomOffset(scroll) - scroll.contentOffset.y, 100)
        // The server replacing a local-echo identity is not a new prompt.
        fixture.prompts[39] = RichMessage(seq: 1_000, role: "user", text: fixture.prompts[39].text)
        try await settle()
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 2)

        fixture.prompts.append(RichMessage(seq: 1_001, role: "user", text: "Newest prompt 40"))
        try await settle()
        assertAtBottom(scroll, "appending a prompt after reading history")
        let appendedText = try recordWindow(window, name: "prompt-list-appended")
        XCTAssertTrue(appendedText.contains("Newest prompt 40"),
                      "The appended prompt must be drawn. Recognized: \(appendedText)")
    }

    func testShortSheetRemainsTopAligned() async throws {
        let fixture = UserPromptsFixture()
        fixture.prompts = messages(0..<2)
        let (window, previous) = try mount(fixture)
        defer { unmount(window, previous: previous) }
        let scroll = try await promptScroll(in: window)
        try await settle()
        XCTAssertLessThan(scroll.contentSize.height, scroll.bounds.height)
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 2)
    }

    private func messages(_ range: Range<Int>) -> [RichMessage] {
        range.map { index in
            RichMessage(seq: index, role: "user", text: "Prompt \(index) "
                + String(repeating: "中文 text that wraps in the card. ", count: index % 4 + 1))
        }
    }

    private func mount(_ fixture: UserPromptsFixture) throws -> (UIWindow, UIWindow?) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: UserPromptsFixtureView(fixture: fixture))
        window.makeKeyAndVisible()
        return (window, previous)
    }

    private func unmount(_ window: UIWindow, previous: UIWindow?) {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKeyAndVisible()
    }

    private func promptScroll(in window: UIWindow) async throws -> UIScrollView {
        for _ in 0..<100 {
            if let scroll = descendants(window).compactMap({ $0 as? UIScrollView })
                .filter({ !($0 is UITextView) && $0.contentSize.height > 0 })
                .max(by: { $0.contentSize.height < $1.contentSize.height }) {
                return scroll
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        return try XCTUnwrap(nil as UIScrollView?, "Prompt scroll view did not mount")
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func bottomOffset(_ scroll: UIScrollView) -> CGFloat {
        max(-scroll.adjustedContentInset.top,
            scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
    }

    private func assertAtBottom(_ scroll: UIScrollView, _ stage: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(scroll.contentOffset.y, bottomOffset(scroll), accuracy: 2,
                       "\(stage) must reveal the final prompt", file: file, line: line)
    }

    private func recordWindow(_ window: UIWindow, name: String) throws -> String {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // SwiftUI rows are not exposed as UILabels or UIView identifiers. OCR
        // checks the actual rendered pixels and detects an empty lazy viewport.
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        let cgImage = try XCTUnwrap(image.cgImage)
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(600)) }
}
#endif
