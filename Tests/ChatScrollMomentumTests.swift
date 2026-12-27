#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import Corral

/// Exercise the current SwiftUI scrolling surface, rather than the removed
/// UIKit interruption helper. Physical one-tap deceleration remains a separate check.
@MainActor
final class ChatScrollMomentumTests: XCTestCase {
    @Observable final class Fixture {
        var first = 40
        var last = 79
        var request = 0
        var target: String?
        var earlierPage: (() async -> Bool)?
    }

    func testPrependingPreservesReadingPositionAndLatestRemainsReachable() async throws {
        let fixture = Fixture()
        let (window, close) = try showTimeline(fixture)
        defer { close() }
        let scroll = try await waitForLatest(in: window)
        fixture.target = "message-45"
        // Outlast the jump: glide plus its final settle (~0.55 s).
        try await Task.sleep(for: .milliseconds(1200))
        let before = scroll.contentOffset.y
        fixture.first = 20
        try await Task.sleep(for: .milliseconds(700))
        // Every prepended row is 80 points + the production stack's 4-point gap.
        XCTAssertEqual(scroll.contentOffset.y - before, 20 * 84, accuracy: 8)
        fixture.request += 1
        try await Task.sleep(for: .milliseconds(700))
        let remaining = scroll.contentSize.height + scroll.adjustedContentInset.bottom
            - scroll.contentOffset.y - scroll.bounds.height
        XCTAssertLessThanOrEqual(abs(remaining), 25)
    }

    func testNativeScrollToTopStaysInHistoryWhenMessagesArrive() async throws {
        let fixture = Fixture()
        let (window, close) = try showTimeline(fixture)
        defer { close() }
        let scroll = try await waitForLatest(in: window)
        capture(window, named: "Latest before native scroll")
        let top = -scroll.adjustedContentInset.top
        let latest = scroll.contentOffset.y
        XCTAssertTrue(scroll.scrollsToTop)
        XCTAssertGreaterThan(latest - top, scroll.bounds.height)

        try requestStatusBarScroll(on: scroll)
        fixture.last += 1
        try await waitForScroll { abs(scroll.contentOffset.y - top) <= 8 }
        fixture.last += 1
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(scroll.contentOffset.y, top, accuracy: 8, "New messages displaced the oldest visible row")
        capture(window, named: "History after two live messages")

        fixture.request += 1
        try await waitForScroll { self.distanceFromBottom(scroll) <= 25 }
        capture(window, named: "Latest after explicit return")
    }

    func testEarlierPageKeepsTheRowReachedByNativeScrollToTop() async throws {
        let fixture = Fixture()
        var reply: CheckedContinuation<Bool, Never>?
        fixture.earlierPage = {
            await withCheckedContinuation { reply = $0 }
        }
        defer { reply?.resume(returning: false); fixture.earlierPage = nil }
        let (window, close) = try showTimeline(fixture)
        defer { close() }
        let scroll = try await waitForLatest(in: window)
        let top = -scroll.adjustedContentInset.top
        try requestStatusBarScroll(on: scroll)
        try await waitForScroll { reply != nil && abs(scroll.contentOffset.y - top) <= 8 }
        let topBeforePrepend = scroll.contentOffset.y
        fixture.first -= 20
        fixture.earlierPage = nil
        reply?.resume(returning: true)
        reply = nil
        try await waitForScroll { abs(scroll.contentOffset.y - topBeforePrepend - 20 * 84) <= 8 }
        capture(window, named: "Same reading row after loading older messages")
    }

    func testStatusBarBridgePreservesExistingDelegate() throws {
        let timeline = UIScrollView()
        let original = ScrollDelegate()
        timeline.delegate = original
        let attachment = ChatPinchAnchorView()
        var requests = 0
        attachment.onScrollToTop = { requests += 1 }
        timeline.addSubview(attachment)
        let delegate = try XCTUnwrap(timeline.delegate)
        original.didScroll = false
        delegate.scrollViewDidScroll?(timeline)
        XCTAssertTrue(original.didScroll)
        XCTAssertFalse(
            delegate.responds(to: #selector(UIScrollViewDelegate.viewForZooming(in:))),
            "Delegate wrapper must not advertise scroll-view zooming when the underlying delegate does not"
        )
        XCTAssertEqual(delegate.scrollViewShouldScrollToTop?(timeline), false)
        XCTAssertEqual(requests, 0, "The original delegate can veto the status-bar scroll")
        original.allowsScrollToTop = true
        XCTAssertEqual(delegate.scrollViewShouldScrollToTop?(timeline), false)
        XCTAssertEqual(requests, 1)
        attachment.removeFromSuperview()
        XCTAssertTrue(timeline.delegate === original)
    }

    private final class ScrollDelegate: NSObject, UIScrollViewDelegate {
        var didScroll = false
        var allowsScrollToTop = false

        func scrollViewDidScroll(_ scrollView: UIScrollView) { didScroll = true }
        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool { allowsScrollToTop }
    }

    private func requestStatusBarScroll(on scroll: UIScrollView) throws {
        // Exercise the callback UIKit sends to the mounted timeline. This
        // reaches the real delegate and SwiftUI position without a device tap.
        let useSeparateUIKitAnimation = try XCTUnwrap(scroll.delegate?.scrollViewShouldScrollToTop?(scroll))
        XCTAssertFalse(useSeparateUIKitAnimation)
    }

    private func showTimeline(_ fixture: Fixture) throws -> (UIWindow, @MainActor () -> Void) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: FixtureView(fixture: fixture))
        window.makeKeyAndVisible()
        return (window, {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        })
    }

    private func waitForLatest(in window: UIWindow) async throws -> UIScrollView {
        try await waitForScroll {
            guard let scroll = self.timeline(in: window) else { return false }
            return scroll.contentSize.height > scroll.bounds.height && self.distanceFromBottom(scroll) <= 25
        }
        return try XCTUnwrap(timeline(in: window))
    }

    private func capture(_ window: UIWindow, named name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitForScroll(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Timeline did not reach the requested position", file: file, line: line)
    }

    private func timeline(in window: UIWindow) -> UIScrollView? {
        descendants(window).compactMap { $0 as? UIScrollView }.max { $0.bounds.height < $1.bounds.height }
    }

    private func distanceFromBottom(_ scroll: UIScrollView) -> CGFloat {
        abs(scroll.contentSize.height + scroll.adjustedContentInset.bottom
            - scroll.contentOffset.y - scroll.bounds.height)
    }

    struct FixtureView: View {
        @Bindable var fixture: Fixture
        var body: some View {
            ChatScrollView(scrollToLatestRequest: fixture.request,
                           latestID: "message-\(fixture.last)", scrollToMessageID: $fixture.target,
                           onPullToLoadEarlier: fixture.earlierPage,
                           header: { EmptyView() }) {
                ForEach(fixture.first...fixture.last, id: \.self) { index in
                    Text("Message \(index)").frame(maxWidth: .infinity).frame(height: 80)
                        .id("message-\(index)")
                }
            }
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }
}
#endif
