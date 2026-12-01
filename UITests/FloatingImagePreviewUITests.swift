import XCTest

nonisolated final class FloatingImagePreviewUITests: XCTestCase {
    @MainActor
    private func runPullDownAndCloseScenario(dark: Bool) throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectDraftImage",
            "-CorralInspectDraftImageOpen",
            dark ? "-CorralInspectDark" : "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let closeButton = app.buttons["image.preview.close"].firstMatch
        let shareButton = app.buttons["image.preview.share"].firstMatch
        XCTAssertTrue(closeButton.waitForExistence(timeout: 10), "Floating close button should appear")
        XCTAssertTrue(shareButton.waitForExistence(timeout: 5), "Floating share button should appear")
        XCTAssertGreaterThanOrEqual(closeButton.frame.width, 44)
        XCTAssertGreaterThanOrEqual(closeButton.frame.height, 44)

        let openedScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        openedScreenshot.name = dark ? "floating-image-opened-dark" : "floating-image-opened-light"
        openedScreenshot.lifetime = .keepAlways
        add(openedScreenshot)

        // Pull down directly on the image to dismiss the floating preview.
        let dragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        dragStart.press(forDuration: 0.02, thenDragTo: dragEnd)

        XCTAssertTrue(
            closeButton.waitForNonExistence(timeout: 4),
            "Pulling down on the image should dismiss the floating preview"
        )

        let dismissedScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        dismissedScreenshot.name = dark ? "floating-image-dismissed-dark" : "floating-image-dismissed-light"
        dismissedScreenshot.lifetime = .keepAlways
        add(dismissedScreenshot)

        // Reopen from the composer thumbnail and verify the visible close button works too.
        let thumb = app.buttons["composer.image.0"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 5), "Composer thumbnail should still be interactive")
        thumb.tap()
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Reopened floating preview should appear")
        closeButton.tap()
        XCTAssertTrue(closeButton.waitForNonExistence(timeout: 4), "Close button should dismiss preview")
    }

    @MainActor
    func testLightFloatingImagePullDownToDismissAndReopenClose() throws {
        try runPullDownAndCloseScenario(dark: false)
    }

    @MainActor
    func testDarkFloatingImagePullDownToDismissAndReopenClose() throws {
        try runPullDownAndCloseScenario(dark: true)
    }

    @MainActor
    func testSwipeLeftAndRightAcrossMultipleImagesThenPullDownToDismiss() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectDraftImage",
            "-CorralInspectDraftMultiImage",
            "-CorralInspectDraftImageOpen",
            "-CorralInspectDark",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let closeButton = app.buttons["image.preview.close"].firstMatch
        let pageBadge = app.staticTexts["image.preview.page"].firstMatch
        XCTAssertTrue(closeButton.waitForExistence(timeout: 10), "Floating close button should appear")
        XCTAssertTrue(pageBadge.waitForExistence(timeout: 5), "Page badge should appear for multi-image gallery")
        XCTAssertEqual(pageBadge.label, "1 / 3")

        let page1Shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        page1Shot.name = "floating-gallery-page-1"
        page1Shot.lifetime = .keepAlways
        add(page1Shot)

        // Swipe left to advance to image 2 / 3.
        let gallery = app.collectionViews["image.preview.gallery"].firstMatch
        XCTAssertTrue(gallery.waitForExistence(timeout: 5), "Gallery collection view should appear")
        gallery.swipeLeft()

        let page2Predicate = NSPredicate(format: "label == '2 / 3'")
        expectation(for: page2Predicate, evaluatedWith: pageBadge)
        waitForExpectations(timeout: 4)
        Thread.sleep(forTimeInterval: 0.45)

        let page2Shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        page2Shot.name = "floating-gallery-page-2"
        page2Shot.lifetime = .keepAlways
        add(page2Shot)

        // Swipe left again to advance to image 3 / 3.
        gallery.swipeLeft()
        let page3Predicate = NSPredicate(format: "label == '3 / 3'")
        expectation(for: page3Predicate, evaluatedWith: pageBadge)
        waitForExpectations(timeout: 4)
        Thread.sleep(forTimeInterval: 0.45)

        let page3Shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        page3Shot.name = "floating-gallery-page-3"
        page3Shot.lifetime = .keepAlways
        add(page3Shot)

        // Swipe right to go back to 2 / 3.
        gallery.swipeRight()
        expectation(for: page2Predicate, evaluatedWith: pageBadge)
        waitForExpectations(timeout: 4)
        Thread.sleep(forTimeInterval: 0.45)

        // Pull down directly from page 2 to dismiss the gallery.
        let dragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        dragStart.press(forDuration: 0.02, thenDragTo: dragEnd)

        XCTAssertTrue(
            closeButton.waitForNonExistence(timeout: 4),
            "Pulling down after horizontal paging should dismiss the floating gallery"
        )
    }
}
