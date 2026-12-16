import XCTest

/// Hermetic offline geometry regression suite for iOS session list headers and
/// composer model picker popovers. Runs without a live host or network pairing.
nonisolated final class IOSLayoutContractUITests: XCTestCase {
    private struct RectBox: Decodable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var maxX: Double { x + width }
        var maxY: Double { y + height }
        var midY: Double { y + height / 2.0 }
    }

    private struct LayoutReport: Decodable {
        let divider: RectBox?
        let sections: [String: [String: RectBox]]
    }

    @MainActor private func readLayoutReport(_ app: XCUIApplication) throws -> LayoutReport {
        let probe = app.staticTexts["inspection.geometry_json"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 8), "inspection.geometry_json probe missing")
        let raw = (probe.value as? String) ?? ""
        let data = try XCTUnwrap(raw.data(using: .utf8), "Invalid UTF-8 geometry JSON")
        return try JSONDecoder().decode(LayoutReport.self, from: data)
    }

    @MainActor private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testSmartSectionHeaderTrailingCountAndStickyVerticalCentering() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectSessionListLayout",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let list = app.collectionViews["inspection.session_list"].firstMatch
        let listExists = list.waitForExistence(timeout: 8) || app.collectionViews.firstMatch.waitForExistence(timeout: 4)
        XCTAssertTrue(listExists, "Session list fixture did not appear")
        Thread.sleep(forTimeInterval: 0.6)

        let windowWidth = Double(app.windows.firstMatch.frame.width)
        let initial = try readLayoutReport(app)
        attachScreenshot(app, name: "section-headers-initial")

        // Verify trailing count placement next to disclosure chevron on both long and short headers.
        for sectionID in ["smart-long", "smart-short"] {
            let parts = try XCTUnwrap(initial.sections[sectionID], "Missing geometry for \(sectionID)")
            let title = try XCTUnwrap(parts["title"], "\(sectionID): missing title rect")
            let count = try XCTUnwrap(parts["count"], "\(sectionID): missing count rect")
            let chevron = try XCTUnwrap(parts["chevron"], "\(sectionID): missing chevron rect")
            let bar = try XCTUnwrap(parts["bar"], "\(sectionID): missing bar rect")
            let cell = try XCTUnwrap(parts["cell"], "\(sectionID): missing cell rect")

            XCTAssertGreaterThan(
                count.x, title.maxX,
                "\(sectionID): count must sit to the right of title (title.maxX=\(title.maxX), count.x=\(count.x))"
            )
            let countToChevronGap = chevron.x - count.maxX
            XCTAssertGreaterThanOrEqual(
                countToChevronGap, 2.0,
                "\(sectionID): count overlaps chevron (gap=\(countToChevronGap))"
            )
            XCTAssertLessThanOrEqual(
                countToChevronGap, 12.0,
                "\(sectionID): count drifted away from chevron (gap=\(countToChevronGap))"
            )
            XCTAssertLessThanOrEqual(
                chevron.maxX, windowWidth,
                "\(sectionID): chevron clipped past window edge (\(chevron.maxX) > \(windowWidth))"
            )
            XCTAssertLessThanOrEqual(
                title.height, 24.0,
                "\(sectionID): title wrapped to multiple lines (height=\(title.height))"
            )
            XCTAssertLessThanOrEqual(
                abs(title.midY - count.midY), 2.5,
                "\(sectionID): count not vertically aligned with title (title.midY=\(title.midY), count.midY=\(count.midY))"
            )
            XCTAssertLessThanOrEqual(
                abs(title.midY - chevron.midY), 3.5,
                "\(sectionID): chevron not vertically aligned with title (title.midY=\(title.midY), chevron.midY=\(chevron.midY))"
            )
            let initTopGap = bar.y - cell.y
            let initBottomGap = cell.maxY - bar.maxY
            XCTAssertLessThanOrEqual(
                abs(initTopGap - initBottomGap), 2.0,
                "\(sectionID): inline header content not vertically centered in cell (topGap=\(initTopGap), bottomGap=\(initBottomGap))"
            )
        }

        // Scroll slightly so the first section header pins as a sticky header right below the top Divider.
        let scrollTarget = list.exists ? list : app.collectionViews.firstMatch
        let start = scrollTarget.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        let end = scrollTarget.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        start.press(forDuration: 0.05, thenDragTo: end)
        Thread.sleep(forTimeInterval: 0.8)

        let scrolled = try readLayoutReport(app)
        attachScreenshot(app, name: "section-headers-sticky")

        let divider = try XCTUnwrap(scrolled.divider, "Missing top divider rect")
        let sticky = try XCTUnwrap(scrolled.sections["smart-long"], "Missing sticky smart-long geometry")
        let stickyCell = try XCTUnwrap(sticky["cell"], "Missing sticky cell rect")
        let stickyBar = try XCTUnwrap(sticky["bar"], "Missing sticky bar rect")
        let stickyTitle = try XCTUnwrap(sticky["title"], "Missing sticky title rect")

        XCTAssertLessThanOrEqual(
            abs(stickyCell.y - divider.maxY), 4.0,
            "Expected smart-long to pin right below top divider (cell.y=\(stickyCell.y), divider.maxY=\(divider.maxY))"
        )
        let stickyTopGap = stickyBar.y - stickyCell.y
        let stickyBottomGap = stickyCell.maxY - stickyBar.maxY
        XCTAssertLessThanOrEqual(
            abs(stickyTopGap - stickyBottomGap), 2.0,
            "Sticky section header bar not vertically centered (topGap=\(stickyTopGap), bottomGap=\(stickyBottomGap))"
        )
        let titleTopGap = stickyTitle.y - stickyCell.y
        let titleBottomGap = stickyCell.maxY - stickyTitle.maxY
        XCTAssertLessThanOrEqual(
            abs(titleTopGap - titleBottomGap), 2.5,
            "Sticky section header title not vertically centered (topGap=\(titleTopGap), bottomGap=\(titleBottomGap))"
        )
    }

    @MainActor func testComposerModelPopoverOpensUpwardAboveKeyboardObstacle() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectComposerPopover",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let input = app.descendants(matching: .any)["composer.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8), "composer.input not found")

        let obstacle = app.descendants(matching: .any)["inspection.keyboard_obstacle"].firstMatch
        XCTAssertTrue(obstacle.waitForExistence(timeout: 5), "Simulated keyboard obstacle not found")
        XCTAssertGreaterThanOrEqual(obstacle.frame.height, 220, "Keyboard obstacle height unexpectedly small")

        let modelBtn = app.descendants(matching: .any)["composer.model_label"].firstMatch
        XCTAssertTrue(modelBtn.waitForExistence(timeout: 8), "composer.model_label not found")
        let btnFrame = modelBtn.frame
        let obstacleFrame = obstacle.frame
        XCTAssertLessThanOrEqual(
            btnFrame.maxY, obstacleFrame.minY + 20,
            "Composer model button should sit above keyboard obstacle"
        )

        let voiceBtn = app.descendants(matching: .any)["composer.voice"].firstMatch
        XCTAssertTrue(voiceBtn.waitForExistence(timeout: 5), "composer.voice not found")
        let sendBtn = app.descendants(matching: .any)["composer.send"].firstMatch
        XCTAssertTrue(sendBtn.waitForExistence(timeout: 5), "composer.send not found")
        attachScreenshot(app, name: "composer-bar-spacing")

        let voiceFrame = voiceBtn.frame
        let sendFrame = sendBtn.frame
        let visualGap = sendFrame.minX - voiceFrame.maxX
        let centerPitch = sendFrame.midX - voiceFrame.midX
        XCTAssertGreaterThanOrEqual(
            centerPitch, 43.0,
            "Voice and send buttons are too crowded (centerPitch=\(centerPitch), voice=\(voiceFrame), send=\(sendFrame))"
        )
        XCTAssertLessThanOrEqual(
            centerPitch, 52.0,
            "Voice and send buttons drifted too far apart (centerPitch=\(centerPitch), voice=\(voiceFrame), send=\(sendFrame))"
        )
        XCTAssertGreaterThanOrEqual(
            visualGap, 0.0,
            "Voice and send button frames overlap (gap=\(visualGap), voice=\(voiceFrame), send=\(sendFrame))"
        )
        XCTAssertLessThanOrEqual(
            abs(voiceFrame.midY - sendFrame.midY), 2.0,
            "Voice and send buttons not vertically aligned (voice=\(voiceFrame), send=\(sendFrame))"
        )

        modelBtn.tap()

        let popover = app.descendants(matching: .any)["composer.model_picker.popover"].firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "composer.model_picker.popover did not appear")
        Thread.sleep(forTimeInterval: 0.4)
        attachScreenshot(app, name: "composer-model-popover-upward")

        let popFrame = popover.frame
        let windowFrame = app.windows.firstMatch.frame

        XCTAssertLessThanOrEqual(
            popFrame.maxY, btnFrame.minY + 4,
            "Model picker popover must open UPWARD above composer.model_label (popFrame=\(popFrame), btnFrame=\(btnFrame))"
        )
        XCTAssertLessThanOrEqual(
            popFrame.maxY, obstacleFrame.minY,
            "Model picker popover overlapped the keyboard zone (popFrame.maxY=\(popFrame.maxY), keyboard.minY=\(obstacleFrame.minY))"
        )
        XCTAssertGreaterThanOrEqual(
            popFrame.minY, 44,
            "Model picker popover clipped into the top status bar (popFrame.minY=\(popFrame.minY))"
        )
        XCTAssertLessThanOrEqual(
            popFrame.height, 290,
            "iOS model picker popover exceeded height cap (height=\(popFrame.height))"
        )
        XCTAssertGreaterThanOrEqual(popFrame.minX, 0, "Popover clipped past leading edge")
        XCTAssertLessThanOrEqual(popFrame.maxX, windowFrame.width + 1, "Popover clipped past trailing edge")
    }

    @MainActor func testComposerCompletionPopupFloatsAboveComposerAndSelectsItem() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectComposerCompletions",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let popup = app.descendants(matching: .any)["composer.completion_popup"].firstMatch
        XCTAssertTrue(popup.waitForExistence(timeout: 8), "composer.completion_popup not found")
        let surface = app.descendants(matching: .any)["composer.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 5), "composer.surface not found")
        let obstacle = app.descendants(matching: .any)["inspection.keyboard_obstacle"].firstMatch
        XCTAssertTrue(obstacle.waitForExistence(timeout: 5), "Simulated keyboard obstacle not found")

        let popFrame = popup.frame
        let surfaceFrame = surface.frame
        let obstacleFrame = obstacle.frame
        let windowFrame = app.windows.firstMatch.frame

        attachScreenshot(app, name: "composer-completion-popup")

        XCTAssertLessThanOrEqual(
            popFrame.maxY, surfaceFrame.minY + 4,
            "Completion popup must float strictly above composer.surface (pop=\(popFrame), surface=\(surfaceFrame))"
        )
        XCTAssertLessThanOrEqual(
            popFrame.maxY, obstacleFrame.minY,
            "Completion popup must remain above keyboard obstacle"
        )
        XCTAssertGreaterThanOrEqual(popFrame.minY, 44, "Completion popup clipped behind status bar")
        XCTAssertGreaterThanOrEqual(popFrame.minX, 0, "Completion popup clipped past leading edge")
        XCTAssertLessThanOrEqual(popFrame.maxX, windowFrame.width + 1, "Completion popup clipped past trailing edge")

        // Tap the first skill item and verify selection closes the popup and inserts `/skill:audit`.
        let auditRow = app.buttons.matching(NSPredicate(format: "label CONTAINS 'audit'")).firstMatch
        XCTAssertTrue(auditRow.waitForExistence(timeout: 3), "Expected /audit completion row")
        auditRow.tap()
        XCTAssertTrue(popup.waitForNonExistence(timeout: 3), "Completion popup should dismiss on selection")
        XCTAssertEqual(obstacle.value as? String, "/skill:audit", "Selecting skill row should propagate /skill:audit")
    }

    @MainActor func testTerminalShortcutStripFitsAboveKeyboardObstacle() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectTerminalStrip",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let obstacle = app.descendants(matching: .any)["inspection.keyboard_obstacle"].firstMatch
        XCTAssertTrue(obstacle.waitForExistence(timeout: 8), "Simulated keyboard obstacle not found")
        let obstacleFrame = obstacle.frame
        let windowFrame = app.windows.firstMatch.frame

        let esc = app.buttons["Escape"].firstMatch
        let ctrl = app.buttons["Control"].firstMatch
        XCTAssertTrue(esc.waitForExistence(timeout: 5), "Terminal Escape key missing")
        XCTAssertTrue(ctrl.waitForExistence(timeout: 5), "Terminal Control key missing")
        XCTAssertFalse(
            app.buttons["terminal.shortcut.mic"].exists,
            "Mobile Agent TUI shortcut strip must not expose a microphone key"
        )
        XCTAssertFalse(
            app.buttons["terminal.voice.trigger"].exists,
            "Mobile Agent TUI must not expose a floating voice input trigger"
        )

        attachScreenshot(app, name: "terminal-shortcut-strip")

        for keyBtn in [esc, ctrl] {
            let f = keyBtn.frame
            XCTAssertTrue(keyBtn.isHittable, "Terminal key \(keyBtn.label) is not hittable")
            XCTAssertGreaterThanOrEqual(f.minX, 0, "Terminal key clipped on leading edge: \(f)")
            XCTAssertLessThanOrEqual(f.maxX, windowFrame.width + 1, "Terminal key clipped on trailing edge: \(f)")
            XCTAssertLessThanOrEqual(f.maxY, obstacleFrame.minY + 4, "Terminal key overlapped keyboard zone: \(f)")
            XCTAssertGreaterThanOrEqual(f.height, 30, "Terminal key touch height too small: \(f.height)")
        }
    }

    @MainActor func testSettingsTextSizeViewRendersPreviewsAndHittableSlider() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectSettingsTextSize",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let slider = app.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 8), "Session text size slider missing")
        let windowFrame = app.windows.firstMatch.frame
        let sliderFrame = slider.frame

        attachScreenshot(app, name: "settings-text-size")

        XCTAssertTrue(slider.isHittable, "Text size slider must be hittable")
        XCTAssertGreaterThanOrEqual(sliderFrame.minX, 8, "Slider clipped on leading edge")
        XCTAssertLessThanOrEqual(sliderFrame.maxX, windowFrame.width - 8, "Slider clipped on trailing edge")
        XCTAssertLessThanOrEqual(sliderFrame.maxY, windowFrame.height - 8, "Slider clipped past bottom edge")
    }
}
