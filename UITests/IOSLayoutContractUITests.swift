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

    @MainActor func testSmartSoleOtherRendersFlatRowsWithoutHeader() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectSmartOtherLayout",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let list = app.collectionViews["inspection.smart_other_list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8), "Other fixture list missing")

        let expectedRows = [
            ("codex:other-1", "Build expense tracker"),
            ("claude:other-2", "Tidy release notes"),
        ]
        for (key, title) in expectedRows {
            let row = app.descendants(matching: .any)["inspection.other.row.\(key)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Rendered Other row missing: \(key)")
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5), "Rendered row title missing: \(title)")
        }
        XCTAssertEqual(list.cells.count, expectedRows.count, "Sole Other must render exactly the session rows")
        XCTAssertFalse(
            app.descendants(matching: .any)["session.section.header.smart-fallback"].exists,
            "Sole Other must not render a section header"
        )
        XCTAssertFalse(app.staticTexts["Other"].exists, "Sole Other must not render an Other section header")
        attachScreenshot(app, name: "smart-sole-other-flat")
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

    @MainActor func testTurnFoldDividerAndLongAgentMessageFullScreenExpand() throws {
        // Light mode pass: structural assertions + interactive expand/collapse + full-screen reader.
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectChatTurnAndExpand",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8), "Fixture window missing")
        let windowFrame = window.frame

        let foldToggle = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.turn_fold.toggle.'")).firstMatch
        XCTAssertTrue(foldToggle.waitForExistence(timeout: 8), "Worked-for turn fold divider missing")
        let foldFrame = foldToggle.frame
        XCTAssertLessThanOrEqual(
            abs(foldFrame.midX - windowFrame.midX), 4.0,
            "Turn fold divider must be horizontally centered (fold=\(foldFrame), window=\(windowFrame))"
        )
        XCTAssertLessThanOrEqual(
            foldFrame.height, 44.0,
            "Turn fold divider height should stay compact (height=\(foldFrame.height))"
        )

        // Short assistant reply (seq 4) must NOT display the expand button.
        XCTAssertFalse(
            app.buttons["chat.message.expand_button.4"].exists,
            "Short assistant reply must not show a full-screen expand button"
        )

        // Long assistant reply (seq 6) MUST show a hittable top-right expand button.
        let expandButton = app.buttons["chat.message.expand_button.6"].firstMatch
        XCTAssertTrue(expandButton.waitForExistence(timeout: 8), "Long assistant message expand button missing")
        XCTAssertTrue(expandButton.isHittable, "Expand button must be hittable")
        let expandFrame = expandButton.frame
        XCTAssertGreaterThan(
            expandFrame.minX, windowFrame.midX,
            "Expand button must sit in the trailing half (expand=\(expandFrame), window=\(windowFrame))"
        )
        XCTAssertLessThanOrEqual(expandFrame.maxX, windowFrame.maxX + 1, "Expand button clipped on trailing edge")
        XCTAssertGreaterThanOrEqual(expandFrame.minY, 0, "Expand button clipped on top edge")

        Thread.sleep(forTimeInterval: 0.4)
        attachScreenshot(app, name: "turn-fold-and-expand-light")

        // Tap Worked-for divider to expand inline steps and verify Collapse divider appears.
        foldToggle.tap()
        let collapseButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.turn_fold.collapse.'")).firstMatch
        XCTAssertTrue(collapseButton.waitForExistence(timeout: 5), "Collapse divider did not appear after expanding turn fold")
        Thread.sleep(forTimeInterval: 0.35)
        attachScreenshot(app, name: "turn-fold-expanded-light")

        // Collapse again from the bottom divider.
        collapseButton.tap()
        XCTAssertTrue(collapseButton.waitForNonExistence(timeout: 5), "Collapse divider should hide after collapsing")
        Thread.sleep(forTimeInterval: 0.35)

        // Open full-screen expanded message reader.
        XCTAssertTrue(expandButton.waitForExistence(timeout: 5), "Expand button missing after re-collapsing turn")
        expandButton.tap()

        let reader = app.descendants(matching: .any)["chat.message.fullscreen_reader"].firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 5), "Full-screen message reader did not appear")
        let closeButton = app.buttons["chat.message.fullscreen_close"].firstMatch
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5), "Full-screen close button missing")
        let copyButton = app.buttons["chat.message.fullscreen_copy"].firstMatch
        XCTAssertTrue(copyButton.waitForExistence(timeout: 5), "Full-screen copy button missing")

        // Verify text near the end of the long message is rendered inside the reader.
        let endMarker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'End of full message'"))
            .firstMatch
        XCTAssertTrue(endMarker.waitForExistence(timeout: 5), "Full-screen reader should render full message end text")

        Thread.sleep(forTimeInterval: 0.4)
        attachScreenshot(app, name: "fullscreen-message-light")

        // Close and confirm clean dismissal.
        closeButton.tap()
        XCTAssertTrue(reader.waitForNonExistence(timeout: 5), "Full-screen message reader did not dismiss")
        app.terminate()

        // Dark mode capture pass for visual review.
        let darkApp = XCUIApplication()
        darkApp.launchArguments = [
            "-CorralInspectChatTurnAndExpand",
            "-CorralInspectDark",
            "-AppleLanguages", "(en)",
        ]
        darkApp.launch()
        defer { darkApp.terminate() }

        let darkToggle = darkApp.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.turn_fold.toggle.'")).firstMatch
        XCTAssertTrue(darkToggle.waitForExistence(timeout: 8), "Dark-mode turn fold divider missing")
        let darkExpand = darkApp.buttons["chat.message.expand_button.6"].firstMatch
        XCTAssertTrue(darkExpand.waitForExistence(timeout: 8), "Dark-mode expand button missing")
        Thread.sleep(forTimeInterval: 0.4)
        attachScreenshot(darkApp, name: "turn-fold-and-expand-dark")

        darkExpand.tap()
        let darkReader = darkApp.descendants(matching: .any)["chat.message.fullscreen_reader"].firstMatch
        XCTAssertTrue(darkReader.waitForExistence(timeout: 5), "Dark-mode full-screen reader missing")
        Thread.sleep(forTimeInterval: 0.4)
        attachScreenshot(darkApp, name: "fullscreen-message-dark")
    }

    @MainActor func testCocoChatScreenRendersSingleContinuousTimelineWithoutLegacyStrip() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectCocoChatLayout",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let navBar = app.navigationBars.firstMatch
        XCTAssertTrue(navBar.waitForExistence(timeout: 8), "Coco navigation bar missing")
        Thread.sleep(forTimeInterval: 0.5)

        XCTAssertFalse(app.staticTexts["Earlier in Coco"].exists, "Legacy 'Earlier in Coco' strip must not appear")
        XCTAssertFalse(app.staticTexts["更早的对话"].exists, "Legacy Chinese earlier-history strip must not appear")
        XCTAssertFalse(app.staticTexts["No messages yet"].exists, "Empty state must not appear when Coco has messages")

        let messageNode = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS '16:49 reminder'"))
            .firstMatch
        XCTAssertTrue(messageNode.waitForExistence(timeout: 5), "Seeded Coco assistant reply missing from timeline")

        let report = try readLayoutReport(app)
        let parts = try XCTUnwrap(report.sections["coco"], "Missing geometry for coco")
        let chat = try XCTUnwrap(parts["chat"], "Missing chat rect")
        let reportedNav = try XCTUnwrap(parts["navBar"], "Missing navBar rect")
        XCTAssertGreaterThanOrEqual(
            chat.y, reportedNav.maxY - 1.0,
            "Coco chat container must sit cleanly below the navigation bar (chat=\(chat), navBar=\(reportedNav))"
        )
        XCTAssertGreaterThanOrEqual(
            messageNode.frame.minY, navBar.frame.maxY - 1.0,
            "First visible Coco message clipped behind navigation bar (msg=\(messageNode.frame), navBar=\(navBar.frame))"
        )

        attachScreenshot(app, name: "coco-chat-layout")
    }

    @MainActor func testNewSessionSheetRendersGroupedCardsWithinWindowBounds() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectNewSessionLayout",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8), "New Session fixture window missing")
        let windowFrame = window.frame

        let startBtn = app.buttons["new_session.start"].firstMatch
        XCTAssertTrue(startBtn.waitForExistence(timeout: 8), "New Session Start button missing")
        XCTAssertTrue(startBtn.isEnabled, "New Session Start button must be enabled when seeded")

        let closeBtn = app.buttons["new_session.close"].firstMatch
        XCTAssertTrue(closeBtn.waitForExistence(timeout: 5), "New Session Close button missing")

        let claudeBtn = app.buttons["Claude"].firstMatch
        XCTAssertTrue(claudeBtn.waitForExistence(timeout: 5), "Claude runtime chip missing")
        let corralBtn = app.buttons["Corral"].firstMatch
        XCTAssertTrue(corralBtn.waitForExistence(timeout: 5), "Corral project chip missing")

        for btn in [claudeBtn, corralBtn] {
            let f = btn.frame
            XCTAssertGreaterThanOrEqual(f.minX, 12, "Chip clipped past leading margin: \(f)")
            XCTAssertLessThanOrEqual(f.maxX, windowFrame.width - 12, "Chip clipped past trailing margin: \(f)")
            XCTAssertGreaterThanOrEqual(f.height, 40, "Chip touch height below compact touch target: \(f)")
        }

        // Quick Start must sit below Project rather than displacing choices above it.
        XCTAssertLessThan(
            claudeBtn.frame.maxY, corralBtn.frame.minY,
            "Assistant choices must appear above Project choices"
        )

        attachScreenshot(app, name: "new-session-sheet-light")
    }

    @MainActor func testHostSettingsAndWelcomeDisplayAppVersionAndBuild() throws {
        // 1. Host Settings screen must expose a copyable Version (Build) row in its About section.
        let settingsApp = XCUIApplication()
        settingsApp.launchArguments = [
            "-CorralInspectHostSettings",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        settingsApp.launch()
        let settingsWindow = settingsApp.windows.firstMatch
        XCTAssertTrue(settingsWindow.waitForExistence(timeout: 8), "Host Settings window missing")

        let versionRow = settingsApp.buttons["settings.app_version"].firstMatch
        for _ in 0..<3 where !versionRow.isHittable {
            settingsApp.swipeUp()
        }
        XCTAssertTrue(versionRow.waitForExistence(timeout: 5), "Host Settings version row missing")
        XCTAssertTrue(versionRow.isHittable, "Host Settings version row must be hittable after scrolling")
        let label = versionRow.label
        XCTAssertTrue(
            label.contains("(") && label.contains(")"),
            "Host Settings version row must show marketing version and build number, got: \(label)"
        )
        attachScreenshot(settingsApp, name: "host-settings-version-light")
        settingsApp.terminate()

        // 2. Unpaired Machines screen must also display the version footer.
        let welcomeApp = XCUIApplication()
        welcomeApp.launchArguments = [
            "-CorralInspectEmptyWelcome",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        welcomeApp.launch()
        defer { welcomeApp.terminate() }

        let welcomeVersion = welcomeApp.buttons["hosts.app_version"].firstMatch
        for _ in 0..<2 where !welcomeVersion.isHittable {
            welcomeApp.swipeUp()
        }
        XCTAssertTrue(welcomeVersion.waitForExistence(timeout: 5), "Welcome screen version footer missing")
        let welcomeLabel = welcomeVersion.label
        XCTAssertTrue(
            welcomeLabel.contains("Corral") && welcomeLabel.contains("(") && welcomeLabel.contains(")"),
            "Welcome footer must include app name, version, and build number, got: \(welcomeLabel)"
        )
        attachScreenshot(welcomeApp, name: "welcome-version-light")
    }

    @MainActor func testDateGroupsRenderWeekdaySectionsWithoutWaitingAndExpandWeekday() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectSessionDateGroups",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let list = app.collectionViews["inspection.session_date_groups"].firstMatch
        let listExists = list.waitForExistence(timeout: 8) || app.collectionViews.firstMatch.waitForExistence(timeout: 4)
        XCTAssertTrue(listExists, "Date groups fixture list missing")
        let scrollTarget = list.exists ? list : app.collectionViews.firstMatch

        let probe = app.staticTexts["inspection.date_groups.projection"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 8), "Date groups projection probe missing")
        let raw = try XCTUnwrap(probe.value as? String, "Missing projection value")
        let parts = raw.components(separatedBy: ";").map { $0.components(separatedBy: "|") }
        XCTAssertEqual(
            parts.map { $0.first ?? "" },
            ["pinned", "today", "yesterday", "weekday-2", "weekday-1", "weekday-7", "weekday-6", "weekday-5", "earlier"],
            "Standard date groups must render pinned first, then Today, Yesterday, weekdays 2...6 newest first, and Earlier"
        )
        XCTAssertFalse(parts.contains { $0.first == "waiting" }, "Waiting must not be a section")
        for part in parts {
            XCTAssertEqual(part.count, 3, "Malformed projected section entry: \(part)")
            XCTAssertFalse(part[1].isEmpty, "Empty section title for \(part[0])")
            XCTAssertEqual(part[2], "1", "Unexpected count for \(part[0])")
        }
        let weekdayEntries = Array(parts.dropFirst(3).prefix(5))
        XCTAssertEqual(Set(weekdayEntries.map { $0[1] }).count, 5, "Weekday headers must use distinct localized names")
        for entry in weekdayEntries {
            XCTAssertNotEqual(entry[1], entry[0], "Weekday header must not fall back to its raw id")
        }

        func header(_ id: String) -> XCUIElement {
            app.descendants(matching: .any)["session.section.header.\(id)"].firstMatch
        }
        for (index, id) in ["pinned", "today", "yesterday"].enumerated() {
            let element = header(id)
            XCTAssertTrue(element.waitForExistence(timeout: 5), "Missing visible header: \(id)")
            XCTAssertTrue(element.isHittable, "Header not hittable: \(id)")
            XCTAssertEqual(element.label, parts[index][1], "Header label mismatch for \(id)")
        }
        XCTAssertTrue(
            app.descendants(matching: .any)["inspection.date_group.row.claude:pinned-waiting"].firstMatch.waitForExistence(timeout: 5),
            "Pinned waiting row missing from expanded Pinned section"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["inspection.date_group.row.claude:today-waiting"].firstMatch.waitForExistence(timeout: 5),
            "Waiting today row missing from expanded Today section"
        )
        XCTAssertFalse(header("waiting").exists, "Separate waiting section must not render")
        XCTAssertFalse(app.staticTexts["Waiting for you"].exists, "Waiting section title must not appear")

        let weekdayHeader = header("weekday-2")
        for _ in 0..<4 where !weekdayHeader.isHittable {
            scrollTarget.swipeUp()
        }
        XCTAssertTrue(weekdayHeader.waitForExistence(timeout: 5), "Missing weekday-2 header")
        XCTAssertTrue(weekdayHeader.isHittable, "weekday-2 header not visible")
        XCTAssertEqual(weekdayHeader.label, weekdayEntries.first?[1], "Weekday header label mismatch")
        let weekdayRow = app.descendants(matching: .any)["inspection.date_group.row.claude:day-2"].firstMatch
        XCTAssertFalse(weekdayRow.exists, "Weekday sections must start collapsed")
        weekdayHeader.tap()
        XCTAssertTrue(weekdayRow.waitForExistence(timeout: 5), "Expanding weekday-2 must reveal its session row")
        attachScreenshot(app, name: "session-date-groups-expanded-weekday")

        for id in ["weekday-1", "weekday-7", "weekday-6", "weekday-5", "earlier"] {
            let element = header(id)
            for _ in 0..<5 where !element.exists {
                scrollTarget.swipeUp()
            }
            XCTAssertTrue(element.waitForExistence(timeout: 3), "Missing visible header: \(id)")
        }
        XCTAssertFalse(header("waiting").exists, "Separate waiting section must not render after scrolling")
    }

    @MainActor func testSessionListRowsOpenOnTapInProductionListView() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CorralInspectSessionListTap",
            "-CorralInspectLight",
            "-AppleLanguages", "(en)",
        ]
        app.launch()
        defer { app.terminate() }

        let alpha = app.staticTexts["Tap Alpha Session"].firstMatch
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), "Tap Alpha Session row missing")
        XCTAssertTrue(alpha.isHittable, "Tap Alpha Session row not hittable")
        alpha.tap()

        let selectedKey = app.staticTexts["inspection.tap.selected_key"].firstMatch
        XCTAssertTrue(
            selectedKey.waitForExistence(timeout: 5),
            "Tapping a session row must open the detail view (regression guard for List simultaneousGesture TapGesture)"
        )
        XCTAssertEqual(selectedKey.label, "claude:tap-alpha", "Selected key must match tapped Alpha row")
        attachScreenshot(app, name: "session-list-tap-opened-alpha")

        let layoutMode = app.staticTexts["inspection.tap.layout_mode"].firstMatch
        let isRegular = layoutMode.exists && layoutMode.label == "regular"
        if isRegular {
            // Regular width (iPad): switch to Beta, then re-tap already-selected Beta to verify acknowledgeRead.
            let beta = app.staticTexts["Tap Beta Session"].firstMatch
            XCTAssertTrue(beta.waitForExistence(timeout: 5), "Tap Beta Session row missing")
            beta.tap()
            let predicate = NSPredicate(format: "label == %@", "codex:tap-beta")
            let betaExpectation = expectation(for: predicate, evaluatedWith: selectedKey)
            XCTAssertEqual(XCTWaiter.wait(for: [betaExpectation], timeout: 5), .completed, "Tapping Beta must switch selection")

            let markUnread = app.buttons["inspection.tap.mark_unread"].firstMatch
            XCTAssertTrue(markUnread.waitForExistence(timeout: 5), "Mark Selected Unread button missing")
            markUnread.tap()
            beta.tap()
            let metrics = app.staticTexts["inspection.tap.metrics"].firstMatch
            let ackPredicate = NSPredicate(format: "label CONTAINS %@", "acks=1,lastAck=codex:tap-beta")
            let ackExpectation = expectation(for: ackPredicate, evaluatedWith: metrics)
            XCTAssertEqual(
                XCTWaiter.wait(for: [ackExpectation], timeout: 5),
                .completed,
                "Re-tapping already-selected iPad row must fire acknowledgeRead (got \(metrics.label))"
            )
            attachScreenshot(app, name: "session-list-tap-ipad-retap")
        } else {
            // Compact width (iPhone): go back to list and tap Beta to verify consecutive opens work.
            let backButton = app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(backButton.waitForExistence(timeout: 5), "Back button missing in compact detail view")
            backButton.tap()

            let beta = app.staticTexts["Tap Beta Session"].firstMatch
            XCTAssertTrue(beta.waitForExistence(timeout: 5), "Tap Beta Session row missing after back navigation")
            beta.tap()
            XCTAssertTrue(selectedKey.waitForExistence(timeout: 5), "Tapping Beta row must open detail view")
            XCTAssertEqual(selectedKey.label, "codex:tap-beta", "Selected key must match tapped Beta row")
        }
    }
}
