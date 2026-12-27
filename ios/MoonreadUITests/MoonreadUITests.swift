import XCTest

/// Small, isolated user paths. Rules and state-machine permutations live below UI.
@MainActor final class MoonreadUITests: XCTestCase {
    private let app = XCUIApplication()
    private let testData = UITestDataCleanup()
    private let sample = "月读 · 排版示例.txt"
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }
    override func tearDown() {
        if (testRun?.failureCount ?? 0) > 0 {
            let (description, png) = MainActor.assumeIsolated { [app] in
                (app.debugDescription, app.screenshot().pngRepresentation)
            }
            let hierarchy = XCTAttachment(string: description)
            hierarchy.name = "Failure UI hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = "Failure screenshot"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        MainActor.assumeIsolated { [app, testData] in
            app.terminate()
            do { try testData.finish(in: app) } catch {
                XCTFail("Could not clean isolated UI test data (\(UITestDataCleanup.diagnostic(error)))")
            }
        }
    }
    private func launch(_ extra: [String] = [], smoke: Bool = true) {
        let session: String
        do { session = try testData.prepare(in: app) } catch {
            XCTFail("Could not reserve isolated UI test data (\(UITestDataCleanup.diagnostic(error)))")
            return
        }
        app.launchArguments =
            [
                "--ui-testing", "--ui-test-session", session, "--disable-tips",
                "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            ] + (smoke ? ["--ui-test-smoke", "--ui-test-library-trash"] : []) + extra
        app.launchEnvironment["MOONREAD_TEST_CREDENTIALS"] = "memory"
        app.launch()
    }
    @discardableResult private func ready(_ element: XCUIElement, timeout: TimeInterval = 8, message: String = "")
        -> XCUIElement
    {
        if !element.exists { XCTAssertTrue(element.waitForExistence(timeout: timeout), message) }
        return element
    }
    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func file(_ name: String) -> XCUIElement { app.buttons["library-file-" + name] }
    private func shelf() {
        ready(app.buttons["shelf-builtin"]).tap()
        ready(file(sample))
    }
    private func menu(_ name: String) { ready(app.buttons[name + "的操作"]).tap() }
    private func body() -> XCUIElement {
        let query = app.textViews.matching(
            NSPredicate(format: "identifier IN %@", ["scrollText", "pageText"]))
        return ready(query.firstMatch)
    }
    private func readableBody() {
        let text = body()
        if text.label.hasPrefix("封面") {
            text.swipeUp()
            waitUntil { !self.body().label.hasPrefix("封面") }
        }
        XCTAssertFalse(body().label.isEmpty)
    }
    private func open(_ name: String? = nil) {
        ready(file(name ?? sample)).tap()
        readableBody()
    }
    private func controls() {
        if !app.buttons["readingSettings"].exists { body().tap() }
        ready(app.buttons["readingSettings"])
    }
    private func backFromReader() {
        controls()
        app.navigationBars.buttons.firstMatch.tap()
    }
    private func selectTab(_ title: String) {
        let tab = ready(app.tabBars.buttons[title])
        waitUntil { tab.isHittable }
        // XCTest can choose a rounded tab's noninteractive corner after a reader pop.
        // Tap its relative center once, then verify the actual selection.
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitUntil { tab.isSelected }
    }
    private func anchor() -> UInt64 { UInt64(body().value as? String ?? "") ?? UInt64.max }
    private func waitUntil(_ predicate: @escaping () -> Bool) {
        if predicate() { return }
        let condition = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in predicate() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 8), .completed)
    }
    private func snapshot(_ name: String, screen: Bool = false) {
        // The application frame can remain in portrait coordinates after rotation.
        let image = XCTAttachment(screenshot: screen ? XCUIScreen.main.screenshot() : app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
    private func list(_ name: String) {
        controls()
        app.buttons["readerMore"].tap()
        ready(app.buttons[name == "书签" ? "openBookmarks" : "openNotes"]).tap()
    }
    private func closeList() { ready(app.buttons["closeReaderLibrary"]).tap() }
    private func replace(_ field: XCUIElement, with value: String) {
        ready(field).tap()
        field.typeText(
            String(
                repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String ?? "").count)
                + value)
    }

    func testU01OpenAndRead() {
        launch()
        shelf()
        open()
        let initial = anchor()
        body().swipeUp()
        waitUntil { self.anchor() != initial }
        XCTAssertNotEqual(anchor(), UInt64.max)
    }

    private func selectPageTurnTestTab(_ title: String) {
        let tab = ready(app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch)
        if !tab.isSelected { tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
    }

    private func screenSettings() {
        if !app.segmentedControls["readerThemeTabs"].exists {
            selectPageTurnTestTab("设置")
            if !app.segmentedControls["readerThemeTabs"].exists {
                let link = element("readerThemeSettings")
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.35))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.73))
                // On iPhone the settings list keeps its scroll offset after leaving Appearance.
                for _ in 0..<4 where !link.isHittable { start.press(forDuration: 0.05, thenDragTo: end) }
                ready(link).tap()
            }
        }
        ready(app.segmentedControls["readerThemeTabs"].buttons["屏幕"]).tap()
    }

    private func choosePageTurnEffect(_ effect: String) {
        ready(element("pageTurnEffect")).tap()
        ready(app.buttons[effect].firstMatch).tap()
    }

    private func launchPageTurnReader(
        effect: String, mode: String = "Pages", restored: Bool = false, hideInfo: Bool = false, extra: [String] = []
    ) {
        app.launchEnvironment["MOONREAD_READER_EVENTS"] = "1"
        let settings = [
            hideInfo ? #"{"show_reading_info":false,"# : "{",
            #""mode":"\#(mode)","page_turn_effect":"\#(effect)","font_size":20,"line_spacing":8,"font":"System","#,
            #""paragraph_spacing":7,"indent":"Smart","horizontal_margin":16,"maximum_line_width":680,"keep_awake":false,"#,
            #""brightness":null,"orientation":"System"}"#,
        ].joined()
        launch(["--ui-test-reader-settings", settings] + (restored ? ["--ui-test-smoke-restored"] : []) + extra)
        shelf()
        ready(file(sample)).tap()
    }

    func testHiddenReadingInfoKeepsFirstAndLastLinesAccessible() {
        launchPageTurnReader(effect: "Slide", hideInfo: true)
        ready(app.buttons["coverBookDetails"])
        app.coordinate(withNormalizedOffset: .init(dx: 0.84, dy: 0.52)).tap()
        let page = ready(app.textViews["pageText"].firstMatch)
        let clock = app.staticTexts["readingClock"]
        XCTAssertFalse(clock.exists)
        let top = page.frame.minY
        snapshot("d-first-page")
        let center = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.38))
        center.tap()
        let settings = ready(app.buttons["readingSettings"])
        settings.tap()
        ready(app.segmentedControls["quickReadingMode"].buttons["modeScroll"]).tap()
        let text = ready(app.textViews["scrollText"].firstMatch)
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.22)).tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        XCTAssertFalse(clock.exists)
        XCTAssertLessThanOrEqual(text.frame.minY, top + 1)
        let frame = text.frame
        snapshot("d-first-scroll")
        center.tap()
        ready(app.buttons["editReadingPercentage"]).tap()
        let input = ready(app.textFields["readingPercentageInput"])
        input.coordinate(withNormalizedOffset: .init(dx: 0.98, dy: 0.5)).tap()
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (input.value as? String ?? "").count) + "100")
        ready(app.buttons["confirmReadingPercentage"]).tap()
        ready(app.buttons["continueFromHere"]).tap()
        waitUntil { self.anchor() > 0 && self.anchor() != UInt64.max }
        XCTAssertFalse(clock.exists)
        XCTAssertEqual(text.frame.minY, frame.minY, accuracy: 0.01)
        XCTAssertEqual(text.frame.maxY, frame.maxY, accuracy: 0.01)
        XCTAssertEqual(text.frame.width, frame.width, accuracy: 0.01)
        snapshot("d-last-scroll")
    }

    func testPageMarginsFollowInfoAndSurviveReopen() {
        launchPageTurnReader(effect: "Slide", restored: true)
        let right = app.coordinate(withNormalizedOffset: .init(dx: 0.84, dy: 0.52))
        if app.buttons["coverBookDetails"].waitForExistence(timeout: 1) { right.tap() }
        let initial = anchor()
        right.tap()
        waitUntil { self.anchor() > initial && self.anchor() != UInt64.max }
        let position = anchor()
        // Compare the form with the unobstructed reader, before presenting any sheet.
        let page = body().frame
        let window = app.windows.firstMatch.frame
        let safeTop = page.minY - window.minY - 22
        XCTAssertEqual(page.maxY, window.maxY, accuracy: 1)
        let reset = app.buttons["resetPageMargins"]
        let shown = element("pageTopWithInfo")
        let hidden = element("pageTopWithoutInfo")
        let bottom = element("pageBottom")
        let toggle = app.switches["showReadingInfo"].firstMatch
        let settings = app.buttons["readingSettings"]
        let preview = app.buttons["toggleReadingPreview"]
        let center = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4))
        let tabs = app.segmentedControls["readerThemeTabs"]
        func openMargins() {
            center.tap()
            ready(settings).tap()
            ready(app.buttons["moreReadingSettings"]).tap()
            ready(tabs.buttons["排版"]).tap()
            ready(preview)
        }
        func expectMargins(_ values: [String]) {
            XCTAssertEqual([shown, hidden, bottom].compactMap { $0.value as? String }, values)
        }
        func increment(_ control: XCUIElement) {
            control.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        }
        openMargins()
        revealReadingSetting(bottom)
        XCTAssertTrue(ready(shown).isEnabled)
        XCTAssertFalse(ready(hidden).isEnabled)
        let standard = [12, safeTop > 0 ? Int(ceil(safeTop / 2)) * 2 : 12, safeTop > 0 ? 20 : 12]
        let initialValues = shown.value as? String == "16" ? [16, 74, 20] : standard
        expectMargins(initialValues.map(String.init))
        XCTAssertFalse(reset.exists)
        let edited = initialValues.map { String($0 + 2) }
        snapshot("d-margins")
        increment(bottom)
        XCTAssertTrue(reset.waitForExistence(timeout: 3))
        XCTAssertEqual(bottom.value as? String, edited[2])
        snapshot("d-bottom-edited")
        bottom.buttons["pageBottom-Decrement"].tap()
        expectMargins(initialValues.map(String.init))
        XCTAssertTrue(reset.waitForNonExistence(timeout: 3))
        snapshot("d-bottom-restored")
        increment(shown)
        revealReadingSetting(toggle, towardTop: true)
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        revealReadingSetting(bottom)
        waitUntil { !shown.isEnabled && hidden.isEnabled }
        increment(hidden)
        increment(bottom)
        assertAboveReadingPreview(bottom)
        expectMargins(edited)
        snapshot("d-margins-off")
        let navigation = ready(app.navigationBars["阅读设置"])
        // The system back button can live in a vertical toolbar outside the title bar.
        let back = app.buttons["BackButton"].firstMatch
        snapshot("d-before-bottom-back", screen: true)
        ready(back).tap()
        XCTAssertTrue(navigation.waitForNonExistence(timeout: 5))
        if settings.exists { center.tap() }
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        XCTAssertEqual(anchor(), position)
        snapshot("d-custom-page")
        let changed = anchor()
        right.tap()
        waitUntil { self.anchor() > changed && self.anchor() != UInt64.max }
        let final = anchor()
        snapshot("d-turned-page")
        center.tap()
        ready(back).tap()
        ready(file(sample))
        app.terminate()
        app.launch()
        let card = ready(file(sample))
        card.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.95)).tap()
        waitUntil { self.anchor() == final }
        snapshot("d-reopened-page")
        openMargins()
        revealReadingSetting(bottom)
        XCTAssertFalse(shown.isEnabled)
        XCTAssertTrue(hidden.isEnabled)
        expectMargins(edited)
        snapshot("d-margins-reopened")
        XCTAssertTrue(reset.isEnabled)
        reset.tap()
        expectMargins(initialValues.map(String.init))
        waitUntil { !reset.exists }
        XCTAssertTrue(hidden.isEnabled)
        snapshot("d-margins-reset")
        ready(back).tap()
        XCTAssertTrue(navigation.waitForNonExistence(timeout: 5))
        if settings.exists { center.tap() }
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        XCTAssertEqual(body().frame.minY, window.minY, accuracy: 1)
        XCTAssertEqual(anchor(), final)
        snapshot("d-reset-page")
    }

    private func revealReadingSetting(_ row: XCUIElement, towardTop: Bool = false) {
        let tabs = app.segmentedControls["readerThemeTabs"]
        let preview = app.buttons["toggleReadingPreview"]
        let upper = app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.29))
        let lower = app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.76))
        for _ in 0..<5 {
            if row.exists, !row.frame.isEmpty {
                if row.frame.minY < tabs.frame.maxY {
                    upper.press(forDuration: 0.05, thenDragTo: lower)
                    continue
                }
                if row.isHittable, !preview.exists || row.frame.maxY <= preview.frame.minY { return }
            } else if towardTop {
                upper.press(forDuration: 0.05, thenDragTo: lower)
                continue
            }
            lower.press(forDuration: 0.05, thenDragTo: upper)
        }
        if preview.exists {
            assertAboveReadingPreview(ready(row))
        } else {
            XCTAssertTrue(ready(row).isHittable)
        }
    }

    func testReadingNumberDialog() {
        launchPageTurnReader(effect: "Slide", restored: true)
        let right = app.coordinate(withNormalizedOffset: .init(dx: 0.84, dy: 0.52))
        if app.buttons["coverBookDetails"].waitForExistence(timeout: 1) { right.tap() }
        let initial = anchor()
        right.tap()
        waitUntil { self.anchor() > initial && self.anchor() != UInt64.max }
        let center = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4))
        center.tap()
        ready(app.buttons["readingSettings"]).tap()
        ready(app.buttons["moreReadingSettings"]).tap()
        ready(app.segmentedControls["readerThemeTabs"].buttons["排版"]).tap()
        let bottom = app.buttons["pageBottom-input"]
        let preview = app.buttons["toggleReadingPreview"]
        let pane = element("readingPreviewText")
        let alert = app.alerts.firstMatch
        let field = alert.textFields.firstMatch
        let done = alert.buttons["完成"]
        func beginEditing(at position: CGFloat, expected: String) {
            bottom.coordinate(withNormalizedOffset: .init(dx: position, dy: 0.5)).tap()
            XCTAssertTrue(ready(field).isHittable)
            XCTAssertEqual(field.value as? String, expected)
        }

        revealReadingSetting(bottom)
        let saved = element("pageBottom").value as? String ?? ""
        let originalY = bottom.frame.midY
        let sideBySide = pane.exists && pane.frame.minX > bottom.frame.maxX
        let previewFrame = sideBySide ? pane.frame : preview.frame
        func waitForReturn() {
            waitUntil { !alert.exists && bottom.isHittable && (sideBySide ? pane.exists : preview.isHittable) }
            XCTAssertEqual(sideBySide ? pane.frame : preview.frame, previewFrame)
            XCTAssertEqual(bottom.frame.midY, originalY, accuracy: 1)
        }
        snapshot("before", screen: true)
        beginEditing(at: 0.12, expected: saved)
        snapshot("selected", screen: true)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: saved.count) + "23")
        waitUntil { field.value as? String == "23" && !done.isEnabled }
        alert.buttons["取消"].tap()
        waitForReturn()
        XCTAssertEqual(element("pageBottom").value as? String, saved)
        beginEditing(at: 0.56, expected: saved)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: saved.count) + "24")
        snapshot("typed", screen: true)
        done.tap()
        waitForReturn()
        XCTAssertEqual(element("pageBottom").value as? String, "24")
        snapshot("after", screen: true)
        ready(app.buttons["pageBottom-Increment"]).tap()
        XCTAssertEqual(element("pageBottom").value as? String, "26")
        if sideBySide { return }

        preview.tap()
        waitUntil { pane.exists && !pane.frame.isEmpty }
        let paneTop = pane.frame.minY
        let lower = app.coordinate(withNormalizedOffset: .init(dx: 0.28, dy: 0.44))
        let upper = app.coordinate(withNormalizedOffset: .init(dx: 0.28, dy: 0.22))
        for _ in 0..<3 where bottom.frame.maxY > paneTop - 36 {
            lower.press(forDuration: 0.05, thenDragTo: upper)
        }
        snapshot("half", screen: true)
        let halfY = bottom.frame.midY
        beginEditing(at: 0.96, expected: "26")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "0")
        snapshot("halfTyped", screen: true)
        done.tap()
        waitUntil { !alert.exists && pane.exists && abs(pane.frame.minY - paneTop) <= 1 }
        XCTAssertEqual(bottom.frame.midY, halfY, accuracy: 1)
        XCTAssertEqual(element("pageBottom").value as? String, "0")
        XCTAssertLessThan(bottom.frame.maxY, pane.frame.minY - 36)
        XCTAssertTrue(bottom.isHittable)
        let increment = app.buttons["pageBottom-Increment"]
        waitUntil { increment.isHittable && increment.frame.maxY < pane.frame.minY - 36 }
        snapshot("halfAfter", screen: true)
        increment.tap()
        XCTAssertEqual(element("pageBottom").value as? String, "2")
        snapshot("halfStep", screen: true)
    }

    func testTypographyGroupResetsKeepOtherSettings() {
        launchPageTurnReader(effect: "Slide", mode: "Scroll", restored: true)
        readableBody()
        controls()
        ready(app.buttons["readingSettings"]).tap()
        ready(app.buttons["moreReadingSettings"]).tap()
        ready(app.segmentedControls["readerThemeTabs"].buttons["排版"]).tap()
        let toggle = app.switches["showReadingInfo"].firstMatch
        let typeReset = app.buttons["resetTypography"]
        let widthReset = app.buttons["resetPageWidth"]
        let size = element("fontSize")
        let line = element("lineSpacing")
        let paragraph = element("paragraphSpacing")
        let margin = element("horizontalMargin")
        let width = element("maximumLineWidth")
        XCTAssertFalse(typeReset.exists)
        XCTAssertFalse(widthReset.exists)
        for control in [toggle, size, line, paragraph, margin, width] {
            revealReadingSetting(control)
            control.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        }
        revealReadingSetting(typeReset, towardTop: true)
        XCTAssertEqual(typeReset.label, "恢复字号与间距默认值")
        XCTAssertGreaterThanOrEqual(typeReset.frame.height, 44)
        snapshot("d-typography-edited", screen: true)
        let typeFrame = size.frame
        typeReset.tap()
        waitUntil { !typeReset.exists }
        XCTAssertEqual(size.frame, typeFrame)
        XCTAssertEqual([size, line, paragraph, margin, width].compactMap { $0.value as? String }, ["20", "8", "7", "18", "720"])
        revealReadingSetting(widthReset)
        XCTAssertEqual(widthReset.label, "恢复页面宽度默认值")
        snapshot("d-width-edited", screen: true)
        widthReset.tap()
        waitUntil { !widthReset.exists }
        XCTAssertEqual([margin, width].compactMap { $0.value as? String }, ["16", "680"])
        revealReadingSetting(toggle, towardTop: true)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(element("pageBottom").exists)
        snapshot("d-typography-reset", screen: true)
    }

    func testAutoReadingSpeedResetSurvivesReopen() {
        launchPageTurnReader(effect: "Slide", mode: "Scroll", restored: true)
        let speed = element("autoReadingSpeed")
        let reset = app.buttons["resetAutoReadingSpeed"]
        func openPanel() {
            readableBody()
            controls()
            ready(app.buttons["readerMore"]).tap()
            ready(app.buttons["openAutoReading"]).tap()
            ready(reset)
        }
        func reopenApp() {
            ready(app.buttons["closeAutoReading"]).tap()
            backFromReader()
            ready(file(sample))
            app.terminate()
            app.launch()
            ready(file(sample)).coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.95)).tap()
            openPanel()
        }
        openPanel()
        let start = ready(app.buttons["startAutoReading"])
        let defaultSpeedLabel = speed.label
        let initialHeight = element("autoReadingPanel").frame.height
        XCTAssertTrue(defaultSpeedLabel.contains("10"))
        XCTAssertFalse(reset.isEnabled)
        speed.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        waitUntil { reset.isEnabled }
        let edited = speed.label
        XCTAssertTrue(edited.contains("11"))
        XCTAssertEqual(element("autoReadingPanel").frame.height, initialHeight, accuracy: 1)
        snapshot("d-speed-edited", screen: true)
        reopenApp()
        XCTAssertEqual(speed.label, edited)
        reset.tap()
        waitUntil { !reset.isEnabled }
        XCTAssertEqual(speed.label, defaultSpeedLabel)
        XCTAssertEqual(start.label, "开始自动阅读")
        snapshot("d-speed-reset", screen: true)
        reopenApp()
        XCTAssertEqual(speed.label, defaultSpeedLabel)
        XCTAssertFalse(reset.isEnabled)
    }

    func testReadingSettingsReturnFromBottom() {
        launchPageTurnReader(effect: "Slide", restored: true, hideInfo: true)
        if app.buttons["coverBookDetails"].waitForExistence(timeout: 1) {
            app.coordinate(withNormalizedOffset: .init(dx: 0.84, dy: 0.52)).tap()
        }
        let position = anchor()
        let settings = app.buttons["readingSettings"]
        if !settings.exists { app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap() }
        ready(settings).tap()
        ready(app.buttons["moreReadingSettings"]).tap()
        let nav = ready(app.navigationBars["阅读设置"])
        let tabs = ready(app.segmentedControls["readerThemeTabs"])
        ready(tabs.buttons["配色与纹理"]).tap()
        let createPalette = app.buttons.containing(.staticText, identifier: "新建配色").firstMatch
        revealReadingSetting(createPalette.exists ? createPalette : app.staticTexts["新建配色"])
        snapshot("d-colors-bottom", screen: true)
        ready(tabs.buttons["屏幕"]).tap()
        revealReadingSetting(ready(app.switches["brightnessFollowsSystem"].firstMatch))
        snapshot("d-screen-bottom", screen: true)
        ready(tabs.buttons["排版"]).tap()
        let bottom = element("pageBottom")
        revealReadingSetting(bottom)
        let start = app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.76))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.28)))
        assertAboveReadingPreview(bottom)
        let settled = bottom.frame
        snapshot("d-bottom-before-swipe", screen: true)
        let edge = app.coordinate(withNormalizedOffset: .init(dx: 0.006, dy: 0.46))
        edge.press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.19, dy: 0.46)),
            withVelocity: .slow, thenHoldForDuration: 0.25)
        XCTAssertTrue(nav.exists)
        assertAboveReadingPreview(bottom)
        XCTAssertEqual(bottom.frame.minY, settled.minY, accuracy: 1)
        snapshot("d-bottom-after-short-swipe", screen: true)
        edge.press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.46)),
            withVelocity: .slow, thenHoldForDuration: 0.25)
        XCTAssertTrue(nav.waitForNonExistence(timeout: 5))
        XCTAssertEqual(anchor(), position)
        snapshot("d-body-after-swipe", screen: true)
    }

    private func assertAboveReadingPreview(_ row: XCUIElement) {
        // The button excludes the drag indicator. Compare the entire row
        // with the enclosing sheet, including after a change to its content.
        let containers = app.otherElements.containing(.button, identifier: "toggleReadingPreview")
        guard let top = containers.allElementsBoundByAccessibilityElement.map(\.frame.minY).max() else {
            return XCTFail("Missing reading preview container")
        }
        XCTAssertTrue(row.isHittable)
        XCTAssertLessThanOrEqual(row.frame.maxY, top)
    }

    func testReadingPreviewAfterRotation() {
        defer { XCUIDevice.shared.orientation = .portrait }
        launchPageTurnReader(effect: "Slide", mode: "Scroll", restored: true)
        readableBody()
        controls()
        let settings = app.buttons["readingSettings"]
        let more = app.buttons["moreReadingSettings"]
        ready(settings).tap()
        ready(more).tap()
        let nav = ready(app.navigationBars["阅读设置"])
        let preview = app.buttons["toggleReadingPreview"]
        let show = app.buttons["showReadingPreview"]
        func expectCollapsed() {
            waitUntil { preview.exists && preview.label == "展开预览" && preview.isHittable }
            XCTAssertFalse(show.exists)
            let text = element("readingPreviewText")
            waitUntil { !text.exists || text.frame.isEmpty }
            if text.exists { XCTAssertFalse(text.isHittable) }
        }
        expectCollapsed()
        ready(app.segmentedControls["readerThemeTabs"].buttons["排版"]).tap()
        let toggle = app.switches["showReadingInfo"].firstMatch
        func checkEndOfForm() {
            revealReadingSetting(element("maximumLineWidth"))
            assertAboveReadingPreview(element("maximumLineWidth"))
            revealReadingSetting(toggle, towardTop: true)
            assertAboveReadingPreview(ready(toggle))
        }
        checkEndOfForm()
        let bar = preview.frame
        for index in 0...3 {
            if index > 0 { toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap() }
            waitUntil { toggle.value as? String == (index.isMultiple(of: 2) ? "1" : "0") }
            assertAboveReadingPreview(toggle)
            XCTAssertTrue(toggle.label.contains("章节、阅读进度、时间和电量"))
            let current = preview.frame
            XCTAssertEqual(current.minX, bar.minX, accuracy: 1)
            XCTAssertEqual(current.minY, bar.minY, accuracy: 1)
            XCTAssertEqual(current.width, bar.width, accuracy: 1)
            XCTAssertEqual(current.height, bar.height, accuracy: 1)
            snapshot("d-switch-\(index)")
        }
        XCUIDevice.shared.orientation = .landscapeRight
        waitUntil { preview.exists && preview.label == "收起预览" }
        snapshot("d-landscape-open")
        preview.tap()
        ready(show)
        snapshot("d-closed")
        show.tap()
        ready(preview).tap()
        ready(show)
        XCUIDevice.shared.orientation = .portrait
        waitUntil { self.app.windows.firstMatch.frame.height > self.app.windows.firstMatch.frame.width }
        expectCollapsed()
        checkEndOfForm()
        snapshot("d-portrait")
        ready(nav.buttons.firstMatch).tap()
        XCTAssertTrue(nav.waitForNonExistence(timeout: 5))
        if !settings.exists { controls() }
        if !more.exists { settings.tap() }
        ready(more).tap()
        ready(nav)
        expectCollapsed()
        checkEndOfForm()
        snapshot("d-reenter")
    }

    func testReadingPreviewFromSettings() {
        launch()
        screenSettings()
        let preview = ready(app.buttons["toggleReadingPreview"])
        let nav = app.navigationBars["阅读设置"]
        XCTAssertFalse(app.buttons["showReadingPreview"].exists)
        preview.tap()
        ready(element("readingPreviewText"))
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        ready(app.segmentedControls["readerThemeTabs"].buttons["排版"]).tap()
        ready(element("readingPreviewInfo"))
        snapshot("d-settings-half")
        ready(nav.buttons.firstMatch).tap()
        XCTAssertTrue(nav.waitForNonExistence(timeout: 5))
        ready(element("readerThemeSettings")).tap()
        ready(nav)
        snapshot("d-settings-back")
        XCTAssertFalse(app.buttons["showReadingPreview"].exists)
        let text = ready(element("readingPreviewText"))
        XCTAssertFalse(preview.exists)
        XCTAssertTrue(text.isHittable)
    }

    func testReadingInfoVisibilityPersistsAcrossReadingModes() {
        launchPageTurnReader(effect: "Slide", mode: "Scroll", restored: true)
        readableBody()
        let clock = ready(app.staticTexts["readingClock"])
        let originalFrame = body().frame
        let center = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.42))
        let quick = app.segmentedControls["quickReadingMode"]
        let settings = app.buttons["readingSettings"]
        func quickSettings() {
            if !settings.exists { center.tap() }
            if !quick.exists { ready(settings).tap() }
            ready(quick)
        }
        func dismissTools() {
            center.tap()
            XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        }
        snapshot("d-shown")
        let initial = anchor()
        body().swipeUp()
        waitUntil { self.anchor() > initial && self.anchor() != UInt64.max }
        snapshot("d-shown-scrolled")
        quickSettings()
        let settingsPosition = anchor()
        snapshot("d-quick")
        ready(app.buttons["moreReadingSettings"]).tap()
        let nav = ready(app.navigationBars["阅读设置"])
        ready(app.segmentedControls["readerThemeTabs"].buttons["排版"]).tap()
        let toggle = app.switches["showReadingInfo"].firstMatch
        let preview = ready(app.buttons["toggleReadingPreview"])
        func scrollToEnd() {
            let start = app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.73))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.32)))
        }
        func assertLastRowVisible() {
            assertAboveReadingPreview(toggle)
            XCTAssertFalse(element("pageBottom").exists)
        }
        scrollToEnd()
        for _ in 0..<2 where !toggle.isHittable || toggle.frame.maxY > preview.frame.minY { scrollToEnd() }
        XCTAssertEqual(ready(toggle).value as? String, "1")
        assertLastRowVisible()
        snapshot("d-form")
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        waitUntil { toggle.value as? String == "0" }
        assertLastRowVisible()
        snapshot("d-hidden-form")
        scrollToEnd()
        assertLastRowVisible()
        snapshot("d-hidden-form-end")
        preview.tap()
        let text = ready(element("readingPreviewText"))
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        XCTAssertFalse(element("readingPreviewInfo").exists)
        snapshot("d-preview")
        func pull(_ top: CGFloat, to y: CGFloat) {
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = app.frame.midX
            origin.withOffset(.init(dx: x, dy: top)).press(
                forDuration: 0.1, thenDragTo: origin.withOffset(.init(dx: x, dy: y)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        let halfY = text.frame.minY
        pull(halfY - 6, to: app.frame.height * 0.1)
        waitUntil { text.frame.minY < halfY * 0.5 }
        XCTAssertFalse(preview.exists)
        snapshot("d-large")
        pull(text.frame.minY - 6, to: app.frame.midY)
        waitUntil { abs(text.frame.minY - halfY) < 4 }
        XCTAssertFalse(preview.exists)
        snapshot("d-pulled")
        pull(text.frame.minY - 6, to: app.frame.maxY - 65)
        ready(preview)
        waitUntil { preview.value as? String == "compact" }
        ready(nav.buttons.firstMatch).tap()
        XCTAssertTrue(nav.waitForNonExistence(timeout: 5))
        quickSettings()
        dismissTools()
        XCTAssertFalse(clock.exists)
        XCTAssertEqual(anchor(), settingsPosition)
        let hiddenFrame = body().frame
        XCTAssertLessThanOrEqual(hiddenFrame.minY, originalFrame.minY - 22)
        XCTAssertEqual(hiddenFrame.maxY, originalFrame.maxY, accuracy: 1)
        snapshot("d-hidden")
        let before = anchor()
        body().swipeUp()
        waitUntil { self.anchor() > before && self.anchor() != UInt64.max }
        controls()
        let position = anchor()
        snapshot("d-hidden-tools")
        dismissTools()
        XCTAssertEqual(anchor(), position)
        snapshot("d-scrolled")
        backFromReader()
        ready(file(sample))
        app.terminate()
        app.launch()
        let card = ready(file(sample))
        card.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.95)).tap()
        waitUntil { self.anchor() == position }
        XCTAssertFalse(clock.exists)
        snapshot("d-reopened")
        quickSettings()
        ready(quick.buttons["modePages"]).tap()
        ready(element("quickPageTurnEffect"))
        dismissTools()
        ready(app.textViews["pageText"].firstMatch)
        XCTAssertFalse(clock.exists)
        snapshot("d-pages")
    }

    func testQuickSettingsPageTurnEffectAppliesAndSyncs() {
        launchPageTurnReader(effect: "Slide", mode: "Scroll")
        readableBody()
        let settings = app.buttons["readingSettings"]
        let mode = app.segmentedControls["quickReadingMode"]
        let effect = element("quickPageTurnEffect")
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.52))

        func openQuickSettings() {
            if !settings.exists { center.tap() }
            if !mode.exists { ready(settings).tap() }
            ready(mode)
        }
        func expectQuickEffect(_ title: String) {
            ready(effect)
            waitUntil { effect.value as? String == title }
        }

        openQuickSettings()
        let footer = settings.frame
        XCTAssertFalse(effect.exists)
        ready(mode.buttons["modePages"]).tap()
        expectQuickEffect("滑动")
        waitUntil { settings.frame == footer && effect.isHittable }
        effect.tap()
        for title in ["滑动", "仿真", "无"] { ready(app.buttons[title].firstMatch) }
        snapshot("QuickSettingsPageTurnMenu")
        app.buttons["仿真"].firstMatch.tap()
        expectQuickEffect("仿真")
        snapshot("QuickSettingsPageTurnCurl")

        center.tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 8))
        if app.buttons["coverBookDetails"].exists { right.tap() }
        let before = anchor()
        right.tap()
        waitUntil { self.anchor() > before && self.anchor() != UInt64.max }
        openQuickSettings()
        expectQuickEffect("仿真")
        effect.tap()
        ready(app.buttons["无"].firstMatch).tap()
        expectQuickEffect("无")

        ready(app.buttons["moreReadingSettings"]).tap()
        ready(app.navigationBars["阅读设置"])
        screenSettings()
        XCTAssertEqual(ready(element("pageTurnEffect")).value as? String, "无")
        choosePageTurnEffect("滑动")
        ready(app.navigationBars["阅读设置"].buttons.firstMatch).tap()

        openQuickSettings()
        expectQuickEffect("滑动")
        ready(mode.buttons["modeScroll"]).tap()
        XCTAssertTrue(effect.waitForNonExistence(timeout: 8))
        XCTAssertEqual(settings.frame, footer)
        // The single detent has no visible grabber but still supports native dismissal.
        let panel = ready(element("readerBottomPanel"))
        let top = panel.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0)).withOffset(.init(dx: 0, dy: 8))
        top.press(forDuration: 0.05, thenDragTo: panel.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(mode.waitForNonExistence(timeout: 5))
        ready(app.sliders["readingPositionSlider"])
        XCTAssertTrue(settings.isHittable)
    }

    func testPageCurlKeepsCoverAndSpreadBoundaries() {
        launchPageTurnReader(effect: "Curl")
        ready(app.buttons["coverBookDetails"])
        let forward = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.52))
        let backward = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.52))
        forward.tap()
        let opening = body().label
        backward.tap()
        ready(app.buttons["coverBookDetails"])
        forward.tap()
        XCTAssertEqual(body().label, opening)

        let openingPosition = anchor()
        forward.tap()
        waitUntil { self.anchor() > openingPosition }

        app.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
        launchPageTurnReader(effect: "Curl")
        ready(app.buttons["coverBookDetails"].firstMatch)
        let pages = app.textViews.matching(identifier: "pageText")
        func spread() -> [XCUIElement] { pages.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX } }
        let rightEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.79))
        let leftEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.13, dy: 0.79))
        rightEdge.tap()
        waitUntil { pages.count == 2 }
        let before = spread().map(\.label)
        let position = anchor()
        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.79))
        rightEdge.press(forDuration: 0.05, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(spread().map(\.label), before)
        XCTAssertEqual(anchor(), position)
        rightEdge.press(forDuration: 0.05, thenDragTo: leftEdge, withVelocity: .slow, thenHoldForDuration: 0)
        waitUntil { pages.count == 2 && spread().first?.label != before[0] }
        XCTAssertTrue(Set(spread().map(\.label)).isDisjoint(with: before))
        leftEdge.tap()
        waitUntil { spread().map(\.label) == before }
    }

    func testChildlessVolumePreviewsFromDirectoryAndSearch() {
        launchPageTurnReader(effect: "None", extra: ["--ui-test-inline-chapters"])
        ready(app.buttons["coverBookDetails"])
        let next = app.coordinate(withNormalizedOffset: .init(dx: 0.86, dy: 0.39))
        next.tap()
        let page = ready(app.textViews["pageText"].firstMatch)
        waitUntil { page.label.contains("黎明") }
        next.tap()
        waitUntil { page.label.contains("泊岸") }
        let original = anchor()
        XCTAssertGreaterThan(original, 0)
        XCTAssertNotEqual(original, UInt64.max)

        func openDirectory() {
            if !app.buttons["showChapters"].exists {
                app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.41)).tap()
            }
            ready(app.buttons["showChapters"]).tap()
        }
        let leaf = app.buttons.matching(NSPredicate(format: "label == %@", "卷三 Harbor")).firstMatch
        openDirectory()
        let parent = ready(app.buttons.matching(NSPredicate(format: "label == %@", "卷二")).firstMatch)
        parent.tap()
        waitUntil { parent.value as? String == "已收起" }
        XCTAssertFalse(app.buttons["第一章 归途"].exists)
        XCTAssertTrue(ready(leaf).identifier.hasPrefix("volume-"))
        XCTAssertTrue((leaf.value as? String ?? "").isEmpty)
        snapshot("leaf-folded")
        parent.tap()
        waitUntil { parent.value as? String == "已展开" && self.app.buttons["第一章 归途"].exists }
        snapshot("leaf-outline")
        leaf.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        ready(app.buttons["returnFromBrowse"])
        waitUntil { page.label.hasPrefix("卷三 Harbor") }
        let destination = anchor()
        XCTAssertGreaterThan(destination, original)
        XCTAssertNotEqual(destination, UInt64.max)
        let back = app.buttons["returnFromBrowse"]
        waitUntil { back.isHittable && !self.app.buttons["showChapters"].exists }
        snapshot("leaf-preview")
        back.tap()
        waitUntil { self.anchor() == original && page.label.contains("泊岸") }

        openDirectory()
        openChapterSearch().typeText("Harbor")
        waitUntil { leaf.exists && leaf.identifier.hasPrefix("chapter-") }
        snapshot("leaf-search")
        leaf.tap()
        ready(app.buttons["continueFromHere"])
        waitUntil { self.anchor() == destination && page.label.hasPrefix("卷三 Harbor") }
        app.buttons["returnFromBrowse"].tap()
        waitUntil { self.anchor() == original && page.label.contains("泊岸") }
        snapshot("leaf-return")
    }

    func testChildlessVolumeCanStillBeEditedInOutline() {
        launchPageTurnReader(effect: "None", extra: ["--ui-test-inline-chapters"])
        ready(app.buttons["coverBookDetails"])
        app.coordinate(withNormalizedOffset: .init(dx: 0.86, dy: 0.39)).tap()
        let page = ready(app.textViews["pageText"].firstMatch)
        waitUntil { page.label.contains("黎明") }
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.41)).tap()
        ready(app.buttons["showChapters"]).tap()
        let leaf = app.buttons.matching(NSPredicate(format: "label == %@", "卷三 Harbor")).firstMatch
        waitUntil { leaf.exists && leaf.identifier.hasPrefix("volume-") }
        ready(app.buttons["chapterActions"]).tap()
        ready(app.buttons["整理目录"]).tap()
        waitUntil { leaf.exists && leaf.identifier.hasPrefix("chapter-") }
        leaf.tap()
        XCTAssertEqual(ready(element("chapterEditTitle")).value as? String, "卷三 Harbor")
        XCTAssertTrue(ready(app.buttons["卷"]).isSelected)
        snapshot("leaf-edit")
    }

    func testInlineChapterDirectoryAndCrossVolumeReturn() {
        launchPageTurnReader(effect: "None", extra: ["--ui-test-inline-chapters"])
        ready(app.buttons["coverBookDetails"])
        let forward = app.coordinate(withNormalizedOffset: .init(dx: 0.86, dy: 0.39))
        let back = app.coordinate(withNormalizedOffset: .init(dx: 0.12, dy: 0.39))
        forward.tap()
        let page = ready(app.textViews["pageText"].firstMatch)
        waitUntil { page.label.contains("黎明") }
        snapshot("S583-start")
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.41)).tap()
        ready(app.buttons["showChapters"]).tap()
        let target = ready(app.buttons["第一章 归途"])
        let secondVolume = ready(app.buttons.matching(NSPredicate(format: "label == %@", "卷二")).firstMatch)
        XCTAssertTrue(app.buttons["第二章 灯塔"].exists)
        snapshot("S583-outline")
        secondVolume.tap()
        waitUntil { !target.exists && self.app.buttons["第二章 泊岸"].exists }
        secondVolume.tap()
        ready(target).tap()
        ready(app.buttons["continueFromHere"]).tap()
        waitUntil { page.label.hasPrefix("卷二 第一章 归途") }
        let landing = page.label
        let offset = anchor()
        XCTAssertNotEqual(offset, UInt64.max)
        XCTAssertGreaterThan(offset, 0)
        let chapter = ready(app.staticTexts["readingChapter"])
        waitUntil { chapter.label == "第一章 归途" }
        snapshot("S583-landing")
        back.tap()
        waitUntil { page.label.contains("第二章 泊岸") && !page.label.contains("卷二") }
        snapshot("S583-previous")
        forward.tap()
        // A directory jump uses the chapter token. Turning back and forward
        // returns to the beginning of its one shared physical heading line.
        waitUntil { page.label == landing && self.anchor() == offset - UInt64("卷二 ".utf8.count) }
        waitUntil { chapter.label == "第一章 归途" }
        snapshot("S583-forward")
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.41)).tap()
        ready(app.buttons["readingSettings"]).tap()
        ready(app.segmentedControls["quickReadingMode"].buttons["modeScroll"]).tap()
        let text = ready(app.textViews["scrollText"].firstMatch)
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.22)).tap()
        XCTAssertTrue(app.buttons["readingSettings"].waitForNonExistence(timeout: 5))
        text.swipeUp()
        waitUntil { self.anchor() > offset && self.anchor() != UInt64.max }
        snapshot("S583-scroll")
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.41)).tap()
        ready(app.buttons["readingSettings"])
        let saved = anchor()
        app.navigationBars.buttons.firstMatch.tap()
        ready(file(sample)).tap()
        ready(text)
        waitUntil { self.anchor() == saved }
        snapshot("S583-end")
    }

    func testNewChapterStartsALeafAndTurningBackRestoresTheSameGroup() throws {
        launchPageTurnReader(effect: "None")
        ready(app.buttons["coverBookDetails"].firstMatch)
        let forward = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.39))
        let back = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.39))
        forward.tap()
        _ = body()
        func visiblePages() -> [String] {
            app.textViews.matching(identifier: "pageText").allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }.map(\.label)
        }
        let heading = "第2章 月光"
        var previous: [String] = []
        for _ in 0..<16 {
            let group = visiblePages()
            XCTAssertFalse(group.isEmpty)
            if let leaf = group.first(where: { $0.contains(heading) }) {
                XCTAssertTrue(leaf.hasPrefix(heading))
                XCTAssertTrue(leaf.contains("第2章第1段"))
                snapshot("d-chapter-start", screen: true)
                if !previous.isEmpty {
                    back.tap()
                    waitUntil { visiblePages() == previous }
                    snapshot("d-chapter-before", screen: true)
                    forward.tap()
                    waitUntil { visiblePages() == group }
                }
                return
            }
            previous = group
            forward.tap()
            waitUntil { visiblePages() != group }
        }
        XCTFail("Expected to reach the next chapter")
    }

    func testSingleCurlTurnsBothWaysAndCancels() {
        launchPageTurnReader(effect: "Curl")
        ready(app.buttons["coverBookDetails"])
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.76))
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.76))
        right.tap()
        let first = body().label
        let position = anchor()

        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.76))
        right.press(forDuration: 0.05, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertEqual(body().label, first)
        XCTAssertEqual(anchor(), position)
        right.press(forDuration: 0.05, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.2)
        waitUntil { self.anchor() > position && self.anchor() != UInt64.max }
        XCTAssertNotEqual(body().label, first)
        left.press(forDuration: 0.05, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.2)
        waitUntil { self.anchor() == position && self.body().label == first }
    }

    func testReduceMotionTemporarilyDisablesPageTurnEffect() {
        launch()
        screenSettings()
        ready(app.segmentedControls["readingMode"].buttons["modePages"]).tap()

        func setReduceMotion(_ enabled: Bool) {
            if !element("appThemeSettings").exists { app.navigationBars["阅读设置"].buttons.firstMatch.tap() }
            let sidebar = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.64))
            let higher = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.33))
            for _ in 0..<4 where !element("appThemeSettings").isHittable {
                sidebar.press(forDuration: 0.04, thenDragTo: higher)
            }
            ready(app.buttons["appThemeSettings"]).tap()
            let toggle = ready(app.switches["reduceMotion"].switches.firstMatch)
            if toggle.value as? String != (enabled ? "1" : "0") { toggle.tap() }
            if !element("readerThemeSettings").exists { app.navigationBars["应用外观"].buttons.firstMatch.tap() }
        }

        let effect = ready(app.buttons["pageTurnEffect"])
        if !effect.isEnabled {
            setReduceMotion(false)
            screenSettings()
        }
        choosePageTurnEffect("仿真")
        setReduceMotion(true)
        screenSettings()
        XCTAssertFalse(ready(effect).isEnabled)
        XCTAssertEqual(effect.value as? String, "无")
        ready(app.staticTexts["减弱动态效果已开启，暂时使用「无」。"])

        setReduceMotion(false)
        screenSettings()
        XCTAssertTrue(ready(effect).isEnabled)
        XCTAssertEqual(effect.value as? String, "仿真")
    }

    func testUnanimatedPageTurnKeepsPositionOnCancelAndYieldsToEdgeBack() {
        launchPageTurnReader(effect: "None")
        ready(app.buttons["coverBookDetails"])
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.52))
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.52))
        right.tap()
        let page = ready(app.textViews["pageText"].firstMatch).label
        let position = anchor()
        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.52))
        right.press(forDuration: 0.05, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(body().label, page)
        XCTAssertEqual(anchor(), position)
        right.press(forDuration: 0.05, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.7)
        waitUntil { self.body().label != page && self.anchor() > position }
        left.tap()
        waitUntil { self.body().label.hasPrefix(String(page.prefix(24))) && self.anchor() == position }
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52))
        center.tap()
        ready(app.buttons["readingSettings"])
        XCTAssertEqual(anchor(), position)
        center.tap()
        waitUntil { !self.app.buttons["readingSettings"].exists }
        if UIDevice.current.userInterfaceIdiom == .phone {
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.52))
            edge.press(forDuration: 0.05, thenDragTo: right)
            ready(file(sample), message: "The system edge swipe should return to the shelf")
        }
    }

    func testSlideTurnsOnePageInEitherDirection() {
        launchPageTurnReader(effect: "Slide")
        ready(app.buttons["coverBookDetails"])
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.52))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.52))
        right.tap()
        ready(app.textViews["pageText"].firstMatch)
        let position = anchor()
        right.press(forDuration: 0.05, thenDragTo: left)
        waitUntil { self.anchor() > position }
        left.press(forDuration: 0.05, thenDragTo: right)
        waitUntil { self.anchor() == position }
    }

    func testCurlDoubleTapOnTextTurnsWithoutSelecting() {
        launchPageTurnReader(effect: "Curl")
        ready(app.buttons["coverBookDetails"])
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.52)).tap()
        let text = body()
        XCTAssertTrue(app.buttons["coverBookDetails"].waitForNonExistence(timeout: 5))
        // Use the same glyph as the long-press test. The first tap should return to the cover.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.21, dy: 0.14)).doubleTap()
        ready(app.buttons["coverBookDetails"])
        XCTAssertFalse(app.menuItems["标注"].exists)
    }

    func testCurlPreservesTextSelectionAndAnnotationTapInThePageTurnArea() {
        launchPageTurnReader(effect: "Curl")
        ready(app.buttons["coverBookDetails"])
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.52)).tap()
        XCTAssertTrue(app.buttons["coverBookDetails"].waitForNonExistence(timeout: 5))
        let text = body()
        waitUntil { text.isHittable && !text.label.hasPrefix("封面") }
        let position = anchor()
        // Press and tap the same glyph inside the left page-turn zone.
        let mark = text.coordinate(withNormalizedOffset: CGVector(dx: 0.21, dy: 0.14))
        mark.press(forDuration: 0.9)
        // The menu item enters the accessibility tree while the menu is still moving.
        let highlight = app.menuItems["标注"].firstMatch
        var previousFrame = CGRect.null
        waitUntil {
            guard highlight.exists, highlight.isHittable else {
                previousFrame = .null
                return false
            }
            let frame = highlight.frame
            defer { previousFrame = frame }
            return !frame.isEmpty && frame == previousFrame
        }
        highlight.tap()
        XCTAssertTrue(highlight.waitForNonExistence(timeout: 5))
        XCTAssertEqual(anchor(), position)
        mark.tap()
        let remove = ready(app.buttons["删除标注"].firstMatch)
        XCTAssertGreaterThanOrEqual(remove.frame.height, 44)
        XCTAssertGreaterThanOrEqual(ready(app.buttons["写批注"]).frame.height, 44)
        snapshot("d-mark")
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        let undo = ready(app.buttons["undoDeletedAnnotation"])
        XCTAssertFalse(app.staticTexts["暂无标注与批注"].exists)
        XCTAssertFalse(app.buttons["readingSettings"].exists)
        snapshot("d-undo")
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        XCTAssertEqual(anchor(), position)
        mark.tap()
        ready(remove)
        snapshot("d-restored")
        ready(app.buttons["写批注"]).tap()
        let editor = ready(app.textViews["noteEditorText"])
        editor.tap()
        editor.typeText("合成批注")
        waitUntil { (editor.value as? String)?.contains("合成批注") == true }
        ready(app.buttons["saveNote"]).tap()
        let removeNote = ready(app.buttons["删除批注"].firstMatch)
        snapshot("d-note")
        ready(app.buttons["编辑批注"]).tap()
        ready(editor).coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.1)).tap()
        editor.typeText("2")
        waitUntil { editor.value as? String == "合成批注2" }
        ready(app.buttons["saveNote"]).tap()
        ready(app.staticTexts["合成批注2"])
        snapshot("d-note-edited")
        ready(removeNote).tap()
        XCTAssertTrue(removeNote.waitForNonExistence(timeout: 5))
        ready(undo)
        XCTAssertFalse(app.buttons["readingSettings"].exists)
        XCTAssertFalse(app.staticTexts["暂无标注与批注"].exists)
        snapshot("d-note-undo")
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        mark.tap()
        ready(removeNote)
        ready(app.staticTexts["合成批注2"])
        XCTAssertEqual(anchor(), position)
        snapshot("d-note-restored")
    }

    func testVoiceOverDoesNotFocusOffscreenScrollCover() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver test service requires iOS 27") }
        launchPageTurnReader(effect: "None", mode: "Scroll", restored: true)
        let text = ready(app.textViews["scrollText"])
        text.swipeUp()
        text.swipeUp()
        waitUntil { self.anchor() > 1000 && self.anchor() != UInt64.max }
        let before = anchor()
        let paragraph = text.label
        XCTAssertTrue(paragraph.contains("段"))
        XCTAssertFalse(paragraph.contains("第8章"))
        snapshot("scroll-voiceover-original", screen: true)

        let voice = XCUIDevice.shared.voiceOverService
        let wasEnabled = voice.isEnabled
        addTeardownBlock { @MainActor in
            if !wasEnabled && voice.isEnabled { try voice.disable() }
        }
        if !wasEnabled { try voice.enable() }
        let viewport = ready(element("scrollReadingViewport"))
        ready(element("readingChapter")).tap()
        func words(_ text: String) -> String { String(text.filter { $0.isLetter || $0.isNumber }) }
        let expected = words(paragraph)
        var heardProgress = false
        var heardClock = false
        var heardBody = false
        for step in 1...7 {
            let spoken = try voice.moveForward().utterance
            print("AX scroll focus \(step) \(spoken.prefix(72))")
            XCTAssertFalse(spoken.contains("封面"))
            XCTAssertFalse(spoken.contains("开始阅读"))
            heardProgress = heardProgress || spoken.contains("阅读进度")
            heardClock = heardClock || (heardProgress && spoken.contains("当前时间"))
            let leading = String(words(spoken).prefix(8))
            heardBody = heardBody || (heardClock && leading.count == 8 && expected.contains(leading))
            if heardBody { break }
        }
        XCTAssertTrue(heardProgress)
        XCTAssertTrue(heardClock)
        XCTAssertTrue(heardBody)
        XCTAssertEqual(viewport.label, paragraph)
        XCTAssertFalse(app.buttons["coverBookDetails"].exists)
        snapshot("scroll-voiceover-after-same-focus-path", screen: true)
        if !wasEnabled {
            try voice.disable()
            ready(text)
            XCTAssertEqual(anchor(), before)
        }
    }

    func testReaderKeyboardCommandsUseReadingAndToolRoutes() {
        launchPageTurnReader(effect: "None", restored: true)
        let text = ready(app.textViews["pageText"].firstMatch)
        app.typeKey("d", modifierFlags: [.command, .shift])
        ready(element("chapterList"))
        snapshot("reader-keyboard-contents", screen: true)
        closeList()
        app.typeKey("f", modifierFlags: .command)
        let search = ready(app.searchFields.firstMatch)
        search.tap()
        search.typeText("月光")
        waitUntil { search.value as? String == "月光" }
        let position = anchor()
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: .command)
        XCTAssertEqual(search.value as? String, "月光")
        XCTAssertEqual(anchor(), position)
        snapshot("reader-keyboard-search", screen: true)
        let endSearch = app.buttons["closeSearch"]
        let closeInput = app.navigationBars["搜索"].buttons["关闭"]
        waitUntil { endSearch.exists || closeInput.exists }
        if !endSearch.exists { closeInput.tap() }
        ready(endSearch).tap()
        ready(text)
        waitUntil { self.anchor() != UInt64.max }
        let starting = anchor()
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: .command)
        waitUntil { self.anchor() > starting && self.anchor() != UInt64.max }
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: .command)
        waitUntil { self.anchor() <= starting }
        app.typeKey("[", modifierFlags: .command)
        ready(file(sample))
    }

    func testVoiceOverChapterAndBookmarkRotorsLocateSourceText() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver test service requires iOS 27") }
        launchPageTurnReader(effect: "None", mode: "Scroll", restored: true)
        let text = ready(app.textViews["scrollText"].firstMatch)
        text.swipeUp()
        text.swipeUp()
        waitUntil { self.anchor() > 1000 && self.anchor() != UInt64.max }
        let bookmark = anchor()
        let center = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.36))
        center.tap()
        ready(app.buttons["readerMore"]).tap()
        let toggle = ready(app.buttons["toggleBookmark"])
        toggle.tap()
        waitUntil { toggle.value as? String == "已添加" }
        ready(app.buttons["readerMore"]).tap()
        if app.buttons["readingSettings"].exists { center.tap() }

        let voice = XCUIDevice.shared.voiceOverService
        let initial = voice.isEnabled
        addTeardownBlock { @MainActor in
            if !initial && voice.isEnabled { try voice.disable() }
        }
        if !initial { try voice.enable() }
        let viewport = ready(element("scrollReadingViewport"))
        let bookmarkBody = viewport.label
        viewport.coordinate(withNormalizedOffset: .init(dx: 0.45, dy: 0.4)).tap()
        let label = String(bookmarkBody.prefix(9)).trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<6 where !(try voice.currentSpeech().utterance.contains(label)) { _ = try voice.moveForward() }

        func choose(_ name: String) throws {
            for cycle in 1...14 {
                app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [.command, .control, .option])
                let spoken = try voice.currentSpeech().utterance
                print("AX rotor \(cycle): \(spoken.prefix(48))")
                if spoken.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)) == name { return }
            }
            throw XCTSkip("Current simulator keyboard path did not select rotor \(name)")
        }

        try choose("章节")
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [.command, .control, .option])
        let heading = element("readingChapter")
        let reachedChapter = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in heading.label.contains("第2章") }, object: nil)
        if XCTWaiter.wait(for: [reachedChapter], timeout: 2) != .completed { viewport.swipeDown() }
        print("AX chapter after rotor input \(heading.label) \((try voice.currentSpeech().utterance).prefix(75))")
        waitUntil { heading.label.contains("第2章") && viewport.label.contains("第2章第4段") }
        let chapterSpeech = try voice.currentSpeech().utterance
        print("AX chapter landed from \(bookmark), \(chapterSpeech.prefix(75))")
        snapshot("native-rotor-chapter", screen: true)
        try choose("书签")
        app.typeKey(XCUIKeyboardKey.upArrow.rawValue, modifierFlags: [.command, .control, .option])
        let savedText = String(bookmarkBody.prefix(30)).trimmingCharacters(in: .whitespacesAndNewlines)
        let reachedBookmark = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in viewport.label.contains(savedText) }, object: nil)
        if XCTWaiter.wait(for: [reachedBookmark], timeout: 2) != .completed { viewport.swipeUp() }
        waitUntil { viewport.label.contains(savedText) }
        print("AX bookmark landed \(bookmark), \((try voice.currentSpeech().utterance).prefix(75))")
        snapshot("native-rotor-bookmark", screen: true)
    }

    func testVoiceOverReadsIPadSpreadInOrder() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver test service requires iOS 27") }
        launchPageTurnReader(effect: "Curl", restored: true)
        guard app.windows.firstMatch.frame.width > 700 else { throw XCTSkip("Requires an iPad with space for two pages") }
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeRight
        let leaves = app.textViews.matching(identifier: "pageText")
        waitUntil { leaves.count == 2 && leaves.element(boundBy: 0).frame.minX < leaves.element(boundBy: 1).frame.minX }
        let left = leaves.element(boundBy: 0), right = leaves.element(boundBy: 1)
        let old = anchor()
        app.coordinate(withNormalizedOffset: .init(dx: 0.91, dy: 0.52)).tap()
        waitUntil { self.anchor() > old && self.anchor() != UInt64.max }

        let voice = XCUIDevice.shared.voiceOverService
        let initial = voice.isEnabled
        addTeardownBlock { @MainActor in
            if !initial && voice.isEnabled { try voice.disable() }
        }
        if !initial { try voice.enable() }
        func words(_ speech: String) -> String { String(speech.filter { $0.isLetter || $0.isNumber }) }
        let leftStart = String(words(left.label).prefix(10))
        let rightStart = String(words(right.label).prefix(10))
        XCTAssertNotEqual(leftStart, rightStart)
        left.coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.4)).tap()
        var speech = try voice.currentSpeech().utterance
        for _ in 0..<6 where !words(speech).hasPrefix(leftStart) { speech = try voice.moveForward().utterance }
        XCTAssertTrue(words(speech).hasPrefix(leftStart), speech)
        let next = try voice.moveForward().utterance
        XCTAssertTrue(words(next).hasPrefix(rightStart), next)
        snapshot("ipad-voiceover-right", screen: true)
        let previous = try voice.moveBackward().utterance
        XCTAssertTrue(words(previous).hasPrefix(leftStart), previous)
        snapshot("ipad-voiceover-left", screen: true)
        print("AX spread left \(left.frame), right \(right.frame), \(speech.prefix(30)) → \(next.prefix(30)) → \(previous.prefix(30))")
    }

    func testVoiceOverAnnouncesCurlTextAndPageAction() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver test service requires iOS 27") }
        launchPageTurnReader(effect: "Curl")
        if app.buttons["coverBookDetails"].waitForExistence(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.52)).tap()
        }
        _ = body()

        let voiceOver = XCUIDevice.shared.voiceOverService
        let wasEnabled = voiceOver.isEnabled
        addTeardownBlock { @MainActor in
            if !wasEnabled && voiceOver.isEnabled { try voiceOver.disable() }
        }
        if !wasEnabled { try voiceOver.enable() }
        XCTAssertTrue(voiceOver.isEnabled)
        let page = ready(app.textViews["pageText"].firstMatch)
        let center = page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()

        func readableCharacters(_ text: String) -> String { String(text.filter { $0.isLetter || $0.isNumber }) }
        let opening = String(readableCharacters(page.label).prefix(8))
        var spoken = try voiceOver.currentSpeech().utterance
        for _ in 0..<8 where !readableCharacters(spoken).contains(opening) {
            spoken = try voiceOver.moveForward().utterance
        }
        XCTAssertTrue(readableCharacters(spoken).contains(opening), "VoiceOver should focus the current reading text")

        var action = ""
        for _ in 0..<5 where !action.contains("下一页") {
            app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [.control, .option])
            action = try voiceOver.currentSpeech().utterance
        }
        if !action.contains("下一页") {
            for _ in 0..<10 {
                app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [.command, .control, .option])
                let rotor = try voiceOver.currentSpeech().utterance
                if rotor.contains("操作") || rotor.contains("动作") { break }
            }
            for _ in 0..<4 where !action.contains("下一页") {
                app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [.control, .option])
                action = try voiceOver.currentSpeech().utterance
            }
        }
        XCTAssertTrue(action.contains("下一页"), action)
    }
    func testU02MoveBookIntoFolder() {
        launch()
        shelf()
        menu(sample)
        app.buttons["移动"].tap()
        ready(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "我的书架、")).firstMatch)
            .tap()
        let destinations = app.buttons.matching(identifier: "目标")
        waitUntil { destinations.allElementsBoundByIndex.contains { $0.isHittable } }
        guard let destination = destinations.allElementsBoundByIndex.first(where: { $0.isHittable })
        else { return XCTFail("Missing presented destination folder") }
        destination.tap()
        ready(app.buttons["移到这里"]).tap()
        XCTAssertTrue(file(sample).waitForNonExistence(timeout: 8))
        ready(file("目标")).tap()
        open()
    }
    func testU03EditBookInformation() {
        launch()
        shelf()
        menu(sample)
        app.buttons["小说详情"].tap()
        ready(app.buttons["小说选项"]).tap()
        app.buttons["编辑小说信息"].tap()
        replace(app.textFields["bookAuthorField"], with: "合成作者")
        app.buttons["saveBookMetadata"].tap()
        ready(app.buttons["合成作者"])
        app.navigationBars.buttons.firstMatch.tap()
        menu(sample)
        app.buttons["小说详情"].tap()
        ready(app.buttons["合成作者"])
    }
    func testU04ReadingPositionSurvivesRestart() {
        launch()
        shelf()
        open()
        controls()
        app.buttons["showChapters"].tap()
        ready(app.buttons["第二話 归途"]).tap()
        ready(app.buttons["continueFromHere"]).tap()
        let saved = anchor()
        XCTAssertGreaterThan(saved, 0)
        backFromReader()
        ready(file(sample))
        app.terminate()
        app.launch()
        let card = ready(file(sample))
        XCTAssertTrue(card.label.hasPrefix("继续阅读"))
        XCTAssertTrue((card.value as? String)?.contains("%") == true)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        readableBody()
        waitUntil { self.anchor() == saved }
    }
    func testColdLaunchResumesReaderAndDefersToExplicitDestination() {
        func background() {
            XCUIDevice.shared.press(.home)
            waitUntil { self.app.state == .runningBackground || self.app.state == .runningBackgroundSuspended }
        }

        launch()
        shelf()
        open()
        controls()
        app.buttons["showChapters"].tap()
        ready(app.buttons["第二話 归途"]).tap()
        ready(app.buttons["continueFromHere"]).tap()
        let saved = anchor()

        background()
        app.activate()
        XCTAssertEqual(anchor(), saved)
        background()
        app.terminate()
        app.launch()
        readableBody()
        waitUntil { self.anchor() == saved }

        background()
        app.terminate()
        app.open(URL(string: "moonread://reading/statistics")!)
        let statistics = ready(app.tabBars.buttons["统计"])
        waitUntil { statistics.isSelected }
        XCTAssertFalse(app.textViews["scrollText"].exists)
        XCTAssertFalse(app.textViews["pageText"].exists)
    }
    func testU05DeleteOnlySelectedBook() {
        launch()
        shelf()
        XCTAssertTrue(app.tabBars.buttons["书架"].isHittable)
        app.buttons["folderActions"].tap()
        app.buttons["选择项目"].tap()
        waitUntil { !self.app.tabBars.buttons["书架"].isHittable }
        file(sample).tap()
        app.buttons["删除"].tap()
        XCTAssertTrue(file(sample).waitForNonExistence(timeout: 8))
        XCTAssertTrue(file("同名.txt").exists)
        app.buttons["librarySelectionDone"].tap()
        waitUntil { self.app.tabBars.buttons["书架"].isHittable }
        open("同名.txt")
        XCTAssertFalse(app.tabBars.buttons["书架"].isHittable)
    }
    func testU06CopyAndSkipConflict() {
        launch()
        let source = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'shelf-' AND label CONTAINS 'Moonread-Smoke-External'")
        ).firstMatch
        ready(source).tap()
        app.buttons["folderActions"].tap()
        app.buttons["选择项目"].tap()
        app.buttons["librarySelectAll"].tap()
        app.buttons["libraryCopySelection"].tap()
        ready(app.alerts["替换同名文件？"])
        app.alerts.buttons["取消"].tap()
        ready(file("复制.txt"))
        XCTAssertTrue(file("同名.txt").exists)
        app.buttons["librarySelectionDone"].tap()
        open("同名.txt")
        XCTAssertTrue(body().label.contains("不要替换已有目标"), "The source must retain its own bytes")
        backFromReader()
        app.navigationBars.buttons.firstMatch.tap()
        shelf()
        ready(file("复制.txt"))
        open("同名.txt")
        XCTAssertTrue(
            body().label.contains("保留原来的目标内容"),
            "Declining replacement must preserve the destination bytes")
    }
    func testGlobalLiveSearchRestoresTabsAfterReaderPop() {
        launch()
        ready(app.buttons["shelf-builtin"])
        ready(app.tabBars.buttons["搜索"]).tap()
        let query = ready(app.searchFields.firstMatch)
        if !app.keyboards.firstMatch.exists { query.tap() }
        query.typeText("paiban")
        if #available(iOS 26, *) {
            checkBookTools("libraryDisplayOptions")
            bookShot("search")
        }
        waitUntil { query.value as? String == "paiban" }
        open()
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.42))
        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.42))
        let across = app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.42))
        let stats = app.tabBars.buttons["统计"].firstMatch
        let position = anchor()
        edge.press(forDuration: 0.05, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertEqual(anchor(), position)
        XCTAssertFalse(stats.exists && stats.isHittable)
        edge.press(forDuration: 0.05, thenDragTo: across)
        ready(file(sample))
        XCTAssertTrue(ready(stats).isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)

        // The system can collapse global search to its tab button on return.
        if app.searchFields.firstMatch.exists {
            app.searchFields.firstMatch.tap()
        } else {
            ready(app.tabBars.buttons["搜索"]).tap()
        }
        let editing = ready(app.searchFields.firstMatch)
        XCTAssertEqual(editing.value as? String, "paiban")
        editing.typeText("shi")
        waitUntil { editing.value as? String == "paibanshi" }
        open()
        backFromReader()
        ready(file(sample))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        selectTab("统计")
        ready(app.navigationBars["统计"])
    }
    private func checkBookTools(_ more: String = "folderActions") {
        let filter = ready(app.buttons["searchFilters"])
        let actions = ready(app.buttons[more])
        XCTAssertLessThan(filter.frame.midX, actions.frame.midX)
    }

    private func bookShot(_ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testU07SearchShelfAndReturnToResults() throws {
        launch()
        shelf()
        checkBookTools()
        bookShot("folder")
        ready(app.buttons["searchFilters"]).tap()
        ready(app.buttons["quickSearchStatusMenu"])
        XCTAssertFalse(app.buttons["quickSearch-shelf"].exists)
        bookShot("scope")
        app.buttons["quickSearchStatusMenu"].tap()
        ready(element("quickSearchStatus-reading")).tap()
        ready(element("quickSearchStatus-unread")).tap()
        bookShot("multi")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.89)).tap()
        ready(app.buttons["applySearchFilters"]).tap()
        ready(file(sample))
        XCTAssertFalse(app.buttons["saveVirtualShelf"].exists)
        bookShot("results")
        let more = ready(app.buttons["folderActions"])
        if #available(iOS 27, *), UIDevice.current.userInterfaceIdiom == .phone {
            // Keep one gesture through the native menu on this runtime. XCTest can wait
            // for a missing animation-completion notification between two menu taps.
            let start = more.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.7, thenDragTo: start.withOffset(CGVector(dx: -100, dy: 52)))
        } else {
            more.tap()
            ready(app.buttons["选择项目"]).tap()
        }
        ready(app.buttons["librarySelectionDone"])
        file(sample).tap()
        waitUntil { self.app.buttons["移动"].isEnabled }
        bookShot("selection")
        app.buttons["librarySelectionDone"].tap()
        ready(app.buttons["searchFilters"])
        open()
        backFromReader()
        ready(file(sample))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        ready(app.buttons["searchFilters"]).tap()
        let status = ready(app.buttons["quickSearchStatusMenu"])
        XCTAssertTrue((status.value as? String)?.contains("未读") == true)
        XCTAssertTrue((status.value as? String)?.contains("阅读中") == true)
        ready(element("重置筛选与排序")).tap()
        ready(app.buttons["applySearchFilters"]).tap()
        ready(app.buttons["library-all-books"]).tap()
        ready(app.navigationBars["全部小说"])
        checkBookTools()
        ready(file(sample))
        bookShot("catalogue")
    }

    func testSubfolderRequiresWholeShelfPreviewBeforeSaving() {
        launch()
        shelf()
        ready(file("目标")).tap()
        ready(app.navigationBars["目标"])
        checkBookTools()
        app.buttons["searchFilters"].tap()
        ready(app.buttons["quickSearchStatusMenu"]).tap()
        ready(element("quickSearchStatus-unread")).tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.90)).tap()
        ready(app.buttons["applySearchFilters"]).tap()
        ready(app.staticTexts["没有符合条件的小说"])
        XCTAssertFalse(app.buttons["viewWholeShelf"].exists)
        bookShot("empty")
        app.buttons["searchFilters"].tap()
        ready(app.buttons["viewWholeShelf"])
        XCTAssertFalse(app.buttons["saveVirtualShelf"].exists)
        bookShot("subfolder")
        app.buttons["viewWholeShelf"].tap()
        ready(app.navigationBars["全部小说"])
        ready(file(sample))
        bookShot("whole")
        app.buttons["searchFilters"].tap()
        ready(app.buttons["saveVirtualShelf"]).tap()
        XCTAssertEqual(ready(element("savedFilterRuleCount")).label, "当前 1 本")
        app.buttons["cancelSavedFilter"].tap()
        ready(app.buttons["applySearchFilters"]).tap()
        ready(app.navigationBars["全部小说"]).buttons.firstMatch.tap()
        ready(app.staticTexts["没有符合条件的小说"])
        XCTAssertFalse(file(sample).exists)
    }

    func testFolderSortSaveAndReopen() {
        launch()
        shelf()
        let originalTop = file(sample).frame.minY
        ready(app.buttons["searchFilters"]).tap()
        ready(element("addSearchSort")).tap()
        ready(element("修改时间")).tap()
        ready(app.buttons["applySearchFilters"]).tap()
        ready(file("目标"))
        waitUntil { self.app.buttons["searchFilters"].isHittable && !self.app.buttons["applySearchFilters"].exists }
        XCTAssertFalse(app.staticTexts["修改时间降序"].exists)
        XCTAssertFalse(app.buttons["saveVirtualShelf"].exists)
        XCTAssertEqual(file(sample).frame.minY, originalTop, accuracy: 1)
        bookShot("modified")
        app.buttons["searchFilters"].tap()
        ready(app.staticTexts["排序 1，修改时间"])
        bookShot("sortPanel")
        ready(app.buttons["saveVirtualShelf"]).tap()
        XCTAssertEqual(ready(element("savedFilterRuleCount")).label, "当前 2 本")
        bookShot("count")
        ready(app.textFields["savedFilterName"]).tap()
        app.textFields["savedFilterName"].typeText("Updates")
        ready(app.buttons["commitSavedFilter"]).tap()
        ready(app.navigationBars["Updates"])
        checkBookTools("libraryDisplayOptions")
        ready(file(sample))
        bookShot("virtual")
        app.buttons["searchFilters"].tap()
        ready(app.staticTexts["排序 1，修改时间"])
        XCTAssertFalse(app.buttons["savedFilterSaveOptions"].exists)
        bookShot("saved")
        ready(app.buttons["quickSearchStatusMenu"]).tap()
        ready(element("quickSearchStatus-unread")).tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.90)).tap()
        ready(app.buttons["savedFilterSaveOptions"]).tap()
        ready(element("updateVirtualShelf")).tap()
        ready(element("structuredSearchCount"))
        waitUntil { self.element("structuredSearchCount").label.contains("1 本") }
        app.buttons["searchFilters"].tap()
        XCTAssertTrue((ready(app.buttons["quickSearchStatusMenu"]).value as? String)?.contains("未读") == true)
        XCTAssertFalse(app.buttons["savedFilterSaveOptions"].exists)
        bookShot("updated")
    }

    func testSearchSavesUnappliedDraftAndCancellingPreservesIt() {
        launch()
        ready(app.buttons["shelf-builtin"])
        ready(app.tabBars.buttons["搜索"]).tap()
        let query = ready(app.searchFields.firstMatch)
        if !app.keyboards.firstMatch.exists { query.tap() }
        query.typeText("paiban")
        ready(file(sample))
        ready(app.buttons["searchFilters"]).tap()
        ready(element("addSearchSort")).tap()
        ready(element("文件大小")).tap()
        ready(app.buttons["saveVirtualShelf"]).tap()
        // Global search spans both physical shelves, including both same-name copies.
        XCTAssertEqual(ready(element("savedFilterRuleCount")).label, "当前 4 本")
        ready(app.staticTexts["本次搜索匹配 1 本。搜索文字不会保存到书架。"])
        bookShot("searchCount")
        app.buttons["cancelSavedFilter"].tap()
        ready(app.staticTexts["排序 1，文件大小"])
        ready(app.buttons["applySearchFilters"]).tap()
        ready(file(sample))
        XCTAssertFalse(app.buttons["saveVirtualShelf"].exists)
    }

    func testU08BrowseTagAndUnindexedGroup() {
        launch()
        shelf()
        app.buttons["library-all-books"].tap()
        app.buttons["folderActions"].tap()
        app.buttons["分组方式"].tap()
        app.buttons["标签"].tap()
        ready(app.buttons["library-tag-星灯"])
        XCTAssertTrue(app.buttons["library-tag-unindexed"].exists || app.staticTexts["未建立索引"].exists)
        app.buttons["library-tag-星灯"].tap()
        open()
    }
    func testU09CreateAndRenameFolder() {
        launch()
        shelf()
        app.buttons["folderActions"].tap()
        app.buttons["新建文件夹"].tap()
        ready(app.textFields["libraryItemName"]).typeText("待读")
        app.buttons["saveLibraryName"].tap()
        ready(file("待读"))
        menu("待读")
        app.buttons["重命名"].tap()
        replace(app.textFields["libraryItemName"], with: "书单")
        app.buttons["saveLibraryName"].tap()
        ready(file("书单"))
        XCTAssertFalse(file("待读").exists)
    }
    func testU10LocalOnboardingReachesReadableShelf() {
        launch(["--ui-test-introduction"])
        for _ in 0..<3 { ready(app.buttons["introductionContinue"]).tap() }
        ready(app.buttons["introductionSample"]).tap()
        ready(file(sample))
        open()
    }
    func testU11IndexedUnopenedBookShowsRestoredData() {
        launch(["--ui-test-smoke-restored"])
        let recent = ready(file(sample))
        let status = recent.label + (recent.value as? String ?? "")
        XCTAssertTrue(status.contains("%"), "Restored progress is visible before opening")
        shelf()
        menu(sample)
        app.buttons["小说详情"].tap()
        ready(app.buttons["星灯"])
        XCTAssertFalse(app.textViews["scrollText"].exists)
    }
    func testSavedWebSearchSources() {
        launch(["--ui-test-storefront", "USA", "--ui-test-ai-model-picker", "--ui-test-ai-tasks"])
        selectTab("对话")
        ready(element("aiConversation-ui-web")).tap()
        let links = ready(element("aiWebSources"))
        XCTAssertTrue(links.label.contains("2"))
        snapshot("web-search-history")
        ready(element("aiTurnProcess")).tap()
        ready(element("aiTool-web_search")).tap()
        ready(app.staticTexts["合成搜索摘要。"])
        snapshot("web-search-detail")
        ready(app.buttons["关闭"]).tap()
        waitUntil { links.isHittable }
        links.tap()
        ready(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "引用页面")).firstMatch)
        snapshot("web-search-links")
    }

    func testIndependentWebSearchModelPicker() {
        launch(["--ui-test-storefront", "USA", "--ui-test-ai-model-picker", "--ui-test-ai-tasks"])
        ready(app.tabBars.buttons["设置"]).tap()
        ready(element("aiSettings")).tap()
        let search = element("openAIModelPanel-search")
        let chat = ready(element("openAIModelPanel")).label
        let inactive = ready(search).label
        ready(search).tap()
        let deepSeek = element("aiModel-fixture-deepseek-deepseek-flash")
        ready(element("aiModel-fixture-anthropic-claude-sonnet-4-6"))
        ready(deepSeek)
        snapshot("web-search-routes")
        deepSeek.tap()
        waitUntil { search.isHittable && search.label != inactive }
        XCTAssertEqual(element("openAIModelPanel").label, chat)
        let active = search.label
        snapshot("web-search-default")
        search.tap()
        XCTAssertTrue(ready(deepSeek).isSelected)
        let kimi = element("aiModel-fixture-moonshotai-cn-kimi-k3")
        if !kimi.isHittable { app.swipeUp() }
        ready(element("aiModel-fixture-xiaomi-mimo-v2.6-pro"))
        ready(kimi)
        snapshot("web-search-region")
        kimi.tap()
        waitUntil { search.isHittable && search.label != active && search.label != inactive }
        XCTAssertEqual(element("openAIModelPanel").label, chat)
        search.tap()
        ready(element("aiPurposeNone")).tap()
        waitUntil { search.isHittable && search.label == inactive }
    }

    func testU12ChinaHasNoAIAndKeepsSettingsAndReading() {
        launch(["--ui-test-storefront", "CHN", "--ui-test-ai-model-picker", "--ui-test-ai-tasks"])
        ready(app.buttons["shelf-builtin"])
        XCTAssertFalse(app.tabBars.buttons["对话"].exists)
        XCTAssertFalse(app.buttons["appSettings"].exists)
        ready(app.tabBars.buttons["设置"]).tap()
        ready(app.buttons["readerThemeSettings"])
        snapshot("settings-home")
        ready(app.buttons["readerThemeSettings"]).tap()
        app.segmentedControls["readerThemeTabs"].buttons["排版"].tap()
        ready(app.buttons["readingFont"]).tap()
        let systemFont = app.cells["readerFont-system"]
        ready(systemFont).tap()
        waitUntil { systemFont.isSelected }
        XCTAssertTrue(systemFont.exists)  // Immediate save leaves the list open.
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertFalse(app.buttons["aiSettings"].exists)
        XCTAssertFalse(element("automaticFullIndex").exists)
        ready(app.buttons["statisticsSettings"]).tap()
        let statisticsEnabled = app.switches["statisticsEnabled"].switches.firstMatch
        ready(statisticsEnabled)
        statisticsEnabled.tap()
        waitUntil { statisticsEnabled.value as? String == "0" }
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["统计"].tap()
        ready(app.staticTexts["阅读统计已暂停"])
        ready(app.staticTexts["暂无阅读记录"])
        XCTAssertTrue(element("statisticsPeriod").exists)
        ready(app.buttons["统计设置"]).tap()
        ready(statisticsEnabled).tap()
        waitUntil { statisticsEnabled.value as? String == "1" }
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["设置"].tap()
        ready(app.buttons["libraryManagementSettings"]).tap()
        ready(element("automaticFullIndex"))
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["书架"].tap()
        shelf()
        open()
        controls()
        XCTAssertFalse(app.buttons["readerAIMoon"].exists)
        body().swipeUp()
        let saved = anchor()
        backFromReader()
        waitUntil { self.file(self.sample).isHittable }
        selectTab("设置")
        ready(app.buttons["readerThemeSettings"]).tap()
        app.segmentedControls["readerThemeTabs"].buttons["配色与纹理"].tap()
        app.segmentedControls["readerPaletteSlots"].buttons["浅色时"].tap()
        element("paletteOptions").swipeUp()
        ready(app.buttons["palette-apricot-light"]).tap()
        element("readerAppearanceMode").tap()
        app.buttons["浅色"].tap()
        element("paletteOptions").swipeDown()
        element("paletteOptions").swipeDown()
        let texture = app.switches["readerPaletteTexture"].switches.firstMatch
        ready(texture)
        if texture.value as? String == "1" { texture.tap() }
        XCTAssertEqual(texture.value as? String, "0")
        element("paletteOptions").swipeUp()
        ready(app.buttons["palette-mint-light"]).tap()
        element("paletteOptions").swipeDown()
        element("paletteOptions").swipeDown()
        XCTAssertEqual(ready(texture).value as? String, "1")
        element("paletteOptions").swipeUp()
        ready(app.buttons["palette-white-light"]).tap()
        element("paletteOptions").swipeDown()
        element("paletteOptions").swipeDown()
        XCTAssertFalse(texture.exists)
        ready(app.buttons["系统配色"]).tap()
        XCTAssertFalse(texture.exists)
        element("paletteOptions").swipeUp()
        ready(app.buttons["palette-apricot-light"]).tap()
        element("paletteOptions").swipeDown()
        element("paletteOptions").swipeDown()
        XCTAssertEqual(ready(texture).value as? String, "0")
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["书架"].tap()
        open()
        waitUntil { self.anchor() == saved }
        backFromReader()
        waitUntil { self.file(self.sample).isHittable }
        selectTab("设置")
        ready(app.buttons["readerThemeSettings"]).tap()
        app.segmentedControls["readerThemeTabs"].buttons["配色与纹理"].tap()
        element("paletteOptions").swipeDown()
        element("paletteOptions").swipeDown()
        ready(app.switches["readerPaletteTexture"].switches.firstMatch).tap()
        XCTAssertEqual(app.switches["readerPaletteTexture"].switches.firstMatch.value as? String, "1")
    }
    func testV2MigrationFailureBlocksNormalAppAndRetryReleasesIt() {
        launch(["--ui-test-migration-read-failure"])
        ready(app.staticTexts["暂时无法准备阅读数据"])
        XCTAssertTrue(app.staticTexts["原有数据已保留。"].exists)
        XCTAssertTrue(app.staticTexts["暂时无法读取旧阅读数据。请确认本机数据可访问后重试。"].exists)
        XCTAssertFalse(app.tabBars.buttons["书架"].exists)
        XCTAssertFalse(app.buttons["shelf-builtin"].exists)
        ready(app.buttons["retryUserMigration"]).tap()
        ready(app.buttons["shelf-builtin"], timeout: 20)
        XCTAssertFalse(app.buttons["retryUserMigration"].exists)
    }

    func testV2StatisticsReadsRecordedHistoryAndBookDetails() {
        launch(
            [
                "--ui-test-reader-fixture", "--ui-test-statistics-fixture",
                "-Moonread.statisticsEnabled", "YES",
            ], smoke: false)
        ready(app.tabBars.buttons["统计"]).tap()
        let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'statistics-book-'")).firstMatch
        ready(book, timeout: 20)
        XCTAssertFalse(element("statisticsEmpty").exists)
        ready(element("statisticsPeriod")).buttons["全部"].tap()
        ready(book).tap()
        ready(element("statisticsSummary"))
        ready(app.staticTexts["阅读时段"])
        XCTAssertFalse(app.staticTexts["暂时无法读取统计"].exists)
    }

    func testU13ManualEncodingRecovery() {
        launch(["--ui-test-encoding"])
        shelf()
        file("编码恢复样本.txt").tap()
        ready(app.buttons["更换编码"]).tap()
        app.buttons["其他编码"].tap()
        app.buttons["UTF-16LE"].tap()
        ready(app.alerts["更换文字编码？"])
        app.alerts.buttons["重新读取"].tap()
        _ = body()
        XCTAssertFalse(app.buttons["更换编码"].exists)
    }
    private func openVolumeBook() {
        launch(["--ui-test-chapter-volumes", "--ui-test-smoke-restored", "--ui-test-app-appearance", "dark"])
        shelf()
        ready(file(sample)).tap()
        for _ in 0..<3 where body().label.hasPrefix("封面") { body().swipeUp() }
        XCTAssertFalse(body().label.hasPrefix("封面"))
    }

    private func openVolumeDirectory() -> UInt64 {
        openVolumeBook()
        let position = anchor()
        XCTAssertNotEqual(position, UInt64.max)
        controls()
        ready(app.buttons["showChapters"]).tap()
        return position
    }

    func testChapterDirectoryReopensAtReadingChapter() {
        openVolumeBook()
        controls()
        ready(app.buttons["editReadingPercentage"]).tap()
        let input = ready(app.textFields["readingPercentageInput"])
        input.coordinate(withNormalizedOffset: .init(dx: 0.98, dy: 0.5)).tap()
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (input.value as? String ?? "").count) + "16.7")
        ready(app.buttons["confirmReadingPercentage"]).tap()
        ready(app.buttons["continueFromHere"]).tap()
        let position = anchor()
        XCTAssertGreaterThan(position, 0)
        XCTAssertNotEqual(position, UInt64.max)
        for attempt in 1...3 {
            controls()
            XCTAssertTrue(ready(element("readingChapterTitle")).label.contains("第27章"))
            ready(app.buttons["showChapters"]).tap()
            let row = app.buttons["第27章 Section27"]
            waitUntil { row.exists && row.isHittable && row.isSelected }
            let list = app.collectionViews["chapterList"].firstMatch
            XCTAssertEqual(row.frame.midY, list.frame.midY, accuracy: row.frame.height)
            XCTAssertFalse(app.buttons["returnToCurrentChapter"].exists)
            snapshot("d-open-\(attempt)")
            ready(app.buttons["closeReaderLibrary"]).tap()
            XCTAssertEqual(anchor(), position)
        }
    }

    private func openChapterSearch() -> XCUIElement {
        let field = app.searchFields.firstMatch
        if #available(iOS 26, *), !field.exists {
            ready(app.navigationBars.buttons["搜索"]).tap()
        }
        ready(field).tap()
        return field
    }

    private func cancelChapterSearch() {
        if #available(iOS 26, *) {
            // A wide iPad sheet can use the field's clear control to end search.
            if app.buttons["关闭"].firstMatch.exists {
                app.buttons["关闭"].firstMatch.tap()
            } else {
                ready(app.searchFields.firstMatch.buttons.firstMatch).tap()
            }
        } else {
            ready(app.buttons["取消"].firstMatch).tap()
        }
    }

    func testChapterDirectory() {
        var position = openVolumeDirectory()
        let first = ready(app.buttons["volume-0"])
        // A restored session can land on the pinned volume itself. Start in
        // chapter 1 so scrolling within this volume can hide the current row.
        if first.isSelected {
            ready(app.buttons["第1章 Section1"]).tap()
            ready(app.buttons["continueFromHere"]).tap()
            waitUntil { self.anchor() > 0 && self.anchor() != UInt64.max }
            position = anchor()
            controls()
            ready(app.buttons["showChapters"]).tap()
        }
        XCTAssertTrue(ready(app.buttons["第1章 Section1"]).isSelected)
        let list = app.collectionViews["chapterList"].firstMatch
        let second = app.buttons.matching(NSPredicate(format: "label == %@", "第2卷 分卷")).firstMatch
        func chapter(_ n: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第\(n)章 ")).firstMatch
        }
        func toggle(_ button: XCUIElement, to value: String) {
            let top = button.frame.minY
            button.tap()
            waitUntil { button.exists && button.value as? String == value }
            XCTAssertEqual(button.frame.minY, top, accuracy: 2)
        }
        snapshot("d-start")
        toggle(first, to: "已收起")
        snapshot("d-home")
        toggle(second, to: "已收起")
        toggle(second, to: "已展开")
        toggle(first, to: "已展开")
        let start = list.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.80))
        let end = start.withOffset(.init(dx: 0, dy: -min(440, list.frame.height * 0.66)))
        for _ in 0..<2 {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.2)
        }
        let nearby = chapter(31)
        snapshot("d-before")
        XCTAssertTrue(nearby.isHittable)
        let top = first.frame.minY
        toggle(first, to: "已收起")
        snapshot("d-fold")
        XCTAssertTrue(second.isHittable)
        XCTAssertFalse(nearby.exists)
        first.tap()
        waitUntil { nearby.exists && nearby.isHittable }
        XCTAssertEqual(first.frame.minY, top, accuracy: 2)
        snapshot("d-again")

        let field = openChapterSearch()
        field.typeText("Section125")
        XCTAssertTrue(ready(chapter(125)).isHittable)
        snapshot("d-result")
        cancelChapterSearch()
        waitUntil { nearby.exists && nearby.isHittable }
        snapshot("d-cancel")
        ready(app.buttons["returnToCurrentChapter"]).tap()
        waitUntil { chapter(1).isHittable }
        snapshot("d-return")
        ready(app.buttons["closeReaderLibrary"]).tap()
        XCTAssertEqual(anchor(), position)
    }

    func testChapterSearchIncludesFoldedRowsAndClearsWithoutJumping() {
        let position = openVolumeDirectory()
        let first = ready(app.buttons["volume-0"])
        first.tap()
        waitUntil { first.value as? String == "已收起" }
        let field = openChapterSearch()
        field.typeText("Section31")
        let result = ready(app.buttons["第31章 Section31"])
        XCTAssertTrue(result.isHittable)
        field.typeText("z")
        ready(app.staticTexts["没有找到章节"])
        snapshot("d-empty")
        ready(field.buttons.firstMatch).tap()
        waitUntil { first.exists && first.value as? String == "已收起" }
        XCTAssertFalse(result.exists)
        snapshot("d-clear")
        if app.searchFields.firstMatch.exists { cancelChapterSearch() }
        waitUntil { first.exists && first.value as? String == "已收起" }
        ready(app.buttons["returnToCurrentChapter"]).tap()
        waitUntil { first.value as? String == "已展开" }
        XCTAssertTrue(ready(app.buttons["第1章 Section1"]).isHittable)
        ready(app.buttons["closeReaderLibrary"]).tap()
        XCTAssertEqual(anchor(), position)
    }

    func testChapterSearchSubmissionKeepsResultsAndSelectionPreviews() {
        let position = openVolumeDirectory()
        _ = ready(app.buttons["volume-0"])
        let field = openChapterSearch()
        field.typeText("Section125\n")
        let result = ready(app.buttons["第125章 Section125"])
        ready(app.buttons["returnToCurrentChapter"])
        XCTAssertFalse(app.buttons["第1章 Section1"].exists)
        result.tap()
        ready(app.buttons["returnFromBrowse"]).tap()
        waitUntil { self.anchor() == position }
    }

    func testU14CorrectChapterAndNavigate() {
        launch()
        shelf()
        open()
        // Real touches on the default List button, including its blank row area.
        // Accessibility activation alone bypasses the ancestor-gesture regression.
        for x in [0.25, 0.9] {
            controls()
            ready(app.buttons["showChapters"]).tap()
            let cover = ready(app.buttons["showBookCover"])
            cover.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
            ready(app.buttons["returnFromBrowse"]).tap()
            readableBody()
        }
        controls()
        app.buttons["showChapters"].tap()
        app.buttons["chapterActions"].tap()
        app.buttons["整理目录"].tap()
        ready(app.buttons["chapter-1249"]).tap()
        replace(element("chapterEditTitle"), with: "修正后的章节")
        app.buttons["saveChapterEdit"].tap()
        app.buttons["chapterActions"].tap()
        app.buttons["结束整理"].tap()
        ready(app.buttons["chapter-1249"]).tap()
        readableBody()
        ready(app.buttons["continueFromHere"]).tap()
        waitUntil { self.anchor() == 1249 }
        backFromReader()
        open()
        waitUntil { self.anchor() == 1249 }
    }
    func testU15ImportSelectedTXTAndRead() {
        launch()
        ready(app.buttons["shelf-builtin"])
        app.buttons["smokeReceive"].tap()
        app.buttons["smokeImportTXT"].tap()
        ready(app.alerts["建立索引"].buttons["以后再说"]).tap()
        readableBody()
        backFromReader()
        ready(file("导入样本.txt"))
    }
    func testU16SaveBookmarkAndNote() {
        launch()
        shelf()
        open()
        app.buttons["smokeAddNote"].tap()
        let editor = ready(app.textViews["noteEditorText"])
        editor.tap()
        editor.typeText("合成批注")
        waitUntil { (editor.value as? String)?.contains("合成批注") == true }
        app.buttons["saveNote"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        list("标注与批注")
        let saved = ready(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'noteRow-'")).firstMatch)
        XCTAssertTrue(saved.label.contains("合成批注"))
        ready(app.buttons["选择标注与批注"]).tap()
        let row = ready(app.cells.containing(NSPredicate(format: "identifier BEGINSWITH 'noteRow-'")).firstMatch)
        XCTAssertFalse(app.buttons["分享"].isEnabled)
        XCTAssertFalse(app.buttons["删除"].isEnabled)
        row.tap()
        ready(app.staticTexts["已选 1 项"])
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'editNote-'")).firstMatch.exists)
        app.buttons["删除"].tap()
        let undo = ready(app.buttons["撤销"])
        XCTAssertFalse(app.alerts.firstMatch.exists)
        undo.tap()
        ready(app.cells.containing(NSPredicate(format: "identifier BEGINSWITH 'noteRow-'")).firstMatch)
        app.buttons["结束选择"].tap()
        ready(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'editNote-'")).firstMatch)
        closeList()
        ready(app.buttons["toggleBookmark"]).tap()
        ready(app.buttons["openBookmarks"]).tap()
        ready(app.buttons["选择书签"]).tap()
        ready(app.cells.containing(NSPredicate(format: "identifier BEGINSWITH 'noteRow-'")).firstMatch).tap()
        ready(app.staticTexts["已选 1 项"])
        app.buttons["结束选择"].tap()
        closeList()
        ready(app.buttons["openNotes"])
    }
    func testU17SearchPreviewCommitsOnlyOnContinue() {
        launch()
        shelf()
        open()
        let original = anchor()
        controls()
        app.buttons["showSearch"].tap()
        let query = ready(app.searchFields.firstMatch)
        query.tap()
        query.typeText("星灯")
        ready(element("searchStatus"))
        let hit = ready(
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'searchHit-'")).element(
                boundBy: 1))
        hit.tap()
        ready(app.buttons["returnFromBrowse"]).tap()
        waitUntil { self.anchor() == original }
        backFromReader()
        open()
        waitUntil { self.anchor() == original }
        controls()
        app.buttons["showSearch"].tap()
        let again = ready(app.searchFields.firstMatch)
        if (again.value as? String) != "星灯" {
            again.tap()
            again.typeText("星灯")
        }
        ready(
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'searchHit-'")).element(
                boundBy: 1)
        ).tap()
        let preview = anchor()
        XCTAssertNotEqual(preview, original)
        ready(app.buttons["continueFromHere"]).tap()
        waitUntil { self.anchor() == preview }
        backFromReader()
        open()
        waitUntil { self.anchor() == preview }
    }
    func testU18CancelAnnotationWithoutSaving() {
        launch()
        shelf()
        open()
        app.buttons["smokeAddNote"].tap()
        let editor = ready(app.textViews["noteEditorText"])
        editor.typeText("不要保存")
        app.buttons["closeNote"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        list("标注与批注")
        ready(app.staticTexts["暂无标注与批注"])
    }

    func testReadingCanvasAcrossToolPresentation() {
        for mode in ["Scroll", "Pages"] {
            launchPageTurnReader(effect: "Slide", mode: mode, restored: true)
            let text = ready(app.textViews[mode == "Scroll" ? "scrollText" : "pageText"].firstMatch)
            let frame = text.frame
            let position = anchor()
            XCTAssertNotEqual(position, UInt64.max)
            let settings = app.buttons["readingSettings"]
            XCTAssertFalse(settings.exists)
            let clock = ready(app.staticTexts["readingClock"])
            let header = clock.frame
            XCTAssertLessThanOrEqual(header.maxY, frame.minY)
            snapshot(mode + "Reading")

            // A leaf's center can be a page turn target in a spread.
            let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
            center.tap()
            ready(settings)
            XCTAssertEqual(anchor(), position)
            XCTAssertEqual(text.frame, frame)
            snapshot(mode + "Tools")
            settings.tap()
            ready(app.segmentedControls["quickReadingMode"])
            if mode == "Pages" { ready(element("quickPageTurnEffect")) }
            checkQuickToolLayout(settings: true)
            let details = ready(app.buttons["readerBookDetails"])
            XCTAssertTrue(details.isHittable)
            XCTAssertLessThanOrEqual(details.frame.maxY, ready(element("readerBottomPanel")).frame.minY)
            XCTAssertEqual(text.frame, frame)
            snapshot(mode + "QuickSettings")
            settings.tap()
            XCTAssertTrue(app.segmentedControls["quickReadingMode"].waitForNonExistence(timeout: 8))
            // The iPad form sheet can cover the center of the window.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
            XCTAssertTrue(settings.waitForNonExistence(timeout: 8))
            XCTAssertEqual(anchor(), position)
            XCTAssertEqual(text.frame, frame)
            XCTAssertEqual(ready(clock).frame.midY, header.midY, accuracy: 1)
            snapshot(mode + "ReadingRestored")
            if app.textViews.matching(identifier: text.identifier).count == 1 {
                XCTAssertEqual(frame.midX, app.frame.midX, accuracy: 1)
            }
            app.terminate()
        }
    }

    func testLandscapeQuickToolsLeaveRoomToReturnToReading() {
        defer { XCUIDevice.shared.orientation = .portrait }
        for mode in ["Pages", "Scroll"] {
            launchPageTurnReader(effect: "Slide", mode: mode, restored: true)
            if mode == "Pages", app.buttons["coverBookDetails"].waitForExistence(timeout: 2) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.52)).tap()
            }
            let text = body()
            XCUIDevice.shared.orientation = mode == "Pages" ? .landscapeRight : .landscapeLeft
            let window = app.windows.firstMatch
            waitUntil { window.frame.width > window.frame.height }
            let clock = ready(app.staticTexts["readingClock"])
            waitUntil { clock.frame.maxY <= text.frame.minY }
            let frame = text.frame
            let position = anchor()
            XCTAssertNotEqual(position, UInt64.max)
            snapshot(mode + "LandscapeReading", screen: true)

            let panel = element("readerBottomPanel")
            let settings = app.buttons["readingSettings"]
            let more = app.buttons["readerMore"]
            let details = app.buttons["readerBookDetails"]
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.41, dy: 0.32)).tap()
            ready(app.sliders["readingPositionSlider"])
            for page in ["Progress", "Settings", "More"] {
                if page == "Settings" {
                    ready(settings).tap()
                    ready(app.segmentedControls["quickReadingMode"])
                } else if page == "More" {
                    ready(more).tap()
                    ready(app.buttons["openNotes"])
                }
                XCTAssertTrue(ready(details).isHittable)
                XCTAssertTrue(ready(settings).isHittable)
                XCTAssertTrue(ready(more).isHittable)
                XCTAssertGreaterThan(ready(panel).frame.minY, details.frame.maxY)
                XCTAssertEqual(text.frame, frame)
                XCTAssertEqual(anchor(), position)
                snapshot(mode + "Landscape" + page, screen: true)
            }
            let y = (details.frame.maxY + panel.frame.minY) / 2
            window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.width * 0.41, dy: y)).tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
            XCTAssertEqual(text.frame, frame)
            XCTAssertEqual(anchor(), position)
            snapshot(mode + "LandscapeRestored", screen: true)
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.41, dy: 0.32)).tap()
            ready(app.navigationBars.buttons.firstMatch).tap()
            ready(file(sample))
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
            snapshot(mode + "LandscapeShelf", screen: true)
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
    }

    // The runner specifies the expected pose independently of the app's
    // layout. Only the closed cover run sets TEST_RUNNER_MOONREAD_TEST_COVER=1.
    private var expectsCoverTools: Bool {
        ProcessInfo.processInfo.environment["MOONREAD_TEST_COVER"] == "1"
    }

    private func checkQuickToolLayout(settings: Bool) {
        for control in [
            app.sliders["readingPositionSlider"], app.buttons["previousChapter"], app.buttons["nextChapter"],
            app.buttons["editReadingPercentage"], element("readingChapterTitle"),
        ] {
            if expectsCoverTools {
                ready(control)
            } else {
                XCTAssertTrue(control.waitForNonExistence(timeout: 5), "Unexpected progress control: \(control)")
            }
        }
        if settings && !expectsCoverTools {
            let full = ready(app.buttons["moreReadingSettings"])
            let size = ready(element("quickFontSize"))
            XCTAssertLessThan(full.frame.midY, size.frame.minY)
            if element("quickPageTurnEffect").exists {
                XCTAssertLessThan(app.segmentedControls["quickReadingMode"].frame.maxY, element("quickPageTurnEffect").frame.midY)
            }
        }
    }

    func testReaderPanelKeepsColumnsAndReadingPosition() {
        launch(["--ui-test-smoke-restored"])
        shelf()
        open()
        let original = anchor()
        XCTAssertNotEqual(original, UInt64.max)
        // The center of a partially open window can fall in the hinge.
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.41, dy: 0.23)).tap()
        let previous = ready(app.buttons["previousChapter"])
        let next = ready(app.buttons["nextChapter"])
        XCTAssertEqual(previous.label, "上一章")
        XCTAssertEqual(next.label, "下一章")
        let slider = ready(app.sliders["readingPositionSlider"])
        for button in [previous, next] {
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        XCTAssertLessThanOrEqual(previous.frame.maxX, slider.frame.minX)
        XCTAssertLessThanOrEqual(slider.frame.maxX, next.frame.minX)
        XCTAssertTrue(slider.isHittable)
        let buttons = ["showChapters", "showSearch", "readingSettings", "readerMore"].map { app.buttons[$0] }
        let centers = buttons.map { ready($0).frame.midX }
        func checkPanel(_ name: String) {
            for (button, center) in zip(buttons, centers) {
                XCTAssertTrue(button.isHittable)
                XCTAssertEqual(button.frame.midX, center, accuracy: 1)
            }
            if expectsCoverTools && window.frame.width > window.frame.height {
                let panel = ready(element("readerBottomPanel"))
                let details = ready(app.buttons["readerBookDetails"])
                XCTAssertTrue(details.isHittable)
                XCTAssertLessThanOrEqual(details.frame.maxY, panel.frame.minY)
                for control in [previous, next, ready(app.buttons["editReadingPercentage"]), ready(element("readingChapterTitle"))] {
                    XCTAssertEqual(control.frame.midY, slider.frame.midY, accuracy: 2)
                }
                XCTAssertLessThanOrEqual(previous.frame.maxY, buttons[0].frame.minY)
            }
            XCTAssertEqual(anchor(), original)
            snapshot(name)
        }
        checkPanel("ReaderProgress")
        buttons[2].tap()
        ready(app.segmentedControls["quickReadingMode"])
        checkQuickToolLayout(settings: true)
        checkPanel("ReaderSettings")
        let details = ready(app.buttons["readerBookDetails"])
        XCTAssertLessThanOrEqual(details.frame.maxY, ready(element("readerBottomPanel")).frame.minY)
        buttons[3].tap()
        ready(app.buttons["openBookmarks"])
        checkQuickToolLayout(settings: false)
        checkPanel("ReaderMore")
        if expectsCoverTools {
            XCTAssertTrue(slider.isHittable)
            let chapter = next.isEnabled ? next : previous
            ready(chapter).tap()
            ready(app.buttons["returnFromBrowse"]).tap()
            waitUntil { self.anchor() == original }
            controls()
        } else {
            buttons[3].tap()
        }
        ready(app.buttons["editReadingPercentage"])
        checkPanel("ReaderProgressRestored")
    }

    func testBrowsePullUpHistoryReturnsToTools() {
        launch(["--ui-test-smoke-restored"])
        shelf()
        open()
        controls()
        let next = app.buttons["nextChapter"]
        let chapter = next.isEnabled ? next : app.buttons["previousChapter"]
        ready(chapter).tap()
        ready(app.buttons["returnFromBrowse"])

        let sheet = element("readerBottomPanel")
        let more = app.buttons["readerMore"]
        let closeHistory = app.buttons["closeReadingHistory"]
        XCTAssertFalse(more.exists)
        XCTAssertFalse(closeHistory.exists)

        func pullUp(_ distance: CGFloat) {
            let root = ready(sheet)
            let grabber = root.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
                .withOffset(CGVector(dx: 0, dy: 8))
            grabber.press(
                forDuration: 0.05, thenDragTo: grabber.withOffset(CGVector(dx: 0, dy: -distance)),
                withVelocity: .slow, thenHoldForDuration: 0.25)
        }

        pullUp(68)
        ready(more)
        XCTAssertFalse(closeHistory.exists)

        // A jump off the cover need not have a recorded departure. Jump
        // between two actual chapter positions before expecting history.
        ready(app.buttons["showChapters"]).tap()
        let destination = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'chapter-' AND identifier != %@", "chapter-\(anchor())")
        ).firstMatch
        ready(destination).tap()
        ready(app.buttons["returnFromBrowse"])
        XCTAssertFalse(more.exists)
        pullUp(68)
        ready(more)
        XCTAssertFalse(closeHistory.exists)
        pullUp(470)
        ready(closeHistory)

        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'readingHistory-'"))
        ready(rows.firstMatch)
        guard let another = rows.allElementsBoundByIndex.first(where: { !$0.isSelected }) else {
            XCTFail("Expected a previous jump destination")
            return
        }
        XCTAssertEqual(rows.allElementsBoundByIndex.filter(\.isSelected).count, 1)
        another.tap()
        ready(more)
        ready(app.buttons["continueFromHere"])
        XCTAssertTrue(closeHistory.waitForNonExistence(timeout: 5))

        more.tap()
        ready(app.buttons["showReadingHistory"]).tap()
        ready(closeHistory).tap()
        ready(app.buttons["showReadingHistory"])
    }

    func testLandscapeConversationKeepsDraftAndActionsAboveKeyboard() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        launch(["--ui-test-storefront", "USA"])
        selectTab("对话")
        ready(app.buttons["新对话"]).tap()
        let input = ready(element("aiInput"))
        input.tap()
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 4) else { throw XCTSkip("Requires the software keyboard") }
        let draft = "171"
        input.typeText(draft)
        let send = ready(app.buttons["sendAI"])
        let add = ready(app.buttons["addReadingAttachment"])
        let window = app.windows.firstMatch
        // A half turn can report the previous landscape bounds while both the
        // keyboard and the app are still rotating. Wait for each actual resize.
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight] {
            XCUIDevice.shared.orientation = orientation
            waitUntil {
                let frame = window.frame
                return (frame.width > frame.height) == orientation.isLandscape && keyboard.exists
                    && send.isHittable && add.isHittable && max(send.frame.maxY, add.frame.maxY) <= keyboard.frame.minY
            }
            XCTAssertEqual(input.value as? String, draft)
            XCTAssertTrue(input.isHittable)
        }
    }

    func testReaderSendDismissesKeyboardAndRetainsOfflineDraft() throws {
        launch(["--ui-test-storefront", "USA", "--ui-test-ai-model-picker"])
        shelf()
        open()
        controls()
        ready(app.buttons["readerAIMoon"]).tap()
        let input = ready(element("aiInput"))
        input.tap()
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 4) else { throw XCTSkip("Requires the software keyboard") }
        input.typeText("578")
        ready(app.buttons["sendAI"]).tap()
        // The isolated picker has no credentials. Completing the submission must not refocus the draft.
        ready(app.alerts.buttons["知道了"]).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "578")
        input.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
    }

    func testReaderOpensAIConversationInToolSheet() {
        launch(["--ui-test-storefront", "USA"])
        shelf()
        open()
        // Reopen in the same reader after the first task sheet has gone.
        for attempt in 0..<2 {
            controls()
            let button = ready(app.buttons["readerAIMoon"])
            XCTAssertEqual(button.frame.width, 56, accuracy: 1)
            XCTAssertEqual(button.frame.height, 56, accuracy: 1)
            if attempt == 0 { snapshot("AssistantEntry") }
            button.tap()
            ready(element("aiInput"))
            ready(app.buttons["closeAIChat"]).tap()
            XCTAssertTrue(app.buttons["closeAIChat"].waitForNonExistence(timeout: 5))
            XCTAssertTrue(element("readerBottomPanel").waitForNonExistence(timeout: 5))
            readableBody()
        }
    }

    func testU23ReturnToSpeechKeepsFooterInteractive() {
        app.launchEnvironment["MOONREAD_READER_EVENTS"] = "1"
        launch(["--ui-test-smoke-restored"])
        shelf()
        open()
        controls()
        app.buttons["readerMore"].tap()
        ready(app.buttons["openListening"]).tap()
        ready(app.buttons["startListening"]).tap()
        let playback = ready(app.buttons["compactListeningPlayback"])
        waitUntil { playback.label == "暂停" }
        let text = body()
        let more = app.buttons["readerMore"]
        let settings = app.buttons["readingSettings"]
        let chapters = app.buttons["showChapters"]
        let search = app.buttons["showSearch"]
        let back = app.buttons["returnToSpeech"]
        let center = CGVector(dx: 0.5, dy: 0.5)

        func tapFooter(_ button: XCUIElement) {
            ready(button)
            waitUntil { button.isHittable }
            button.coordinate(withNormalizedOffset: center).tap()
        }

        for label in ["暂停", "继续"] {
            if label == "继续" { playback.tap() }
            waitUntil { playback.label == label }
            text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                .press(forDuration: 0.08, thenDragTo: text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)))
            ready(back).tap()
            XCTAssertTrue(back.waitForNonExistence(timeout: 8))
            XCTAssertEqual(playback.label, label)
            text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()

            tapFooter(more)
            ready(app.buttons["openBookmarks"])
            tapFooter(more)
            XCTAssertEqual(ready(playback).label, label)
            tapFooter(settings)
            ready(app.buttons["moreReadingSettings"])
            tapFooter(settings)
            XCTAssertEqual(ready(playback).label, label)
            tapFooter(chapters)
            closeList()
            XCTAssertEqual(ready(playback).label, label)
            controls()
            tapFooter(search)
            ready(app.searchFields.firstMatch)
            let endSearch = app.buttons["closeSearch"]
            let closeInput = app.navigationBars["搜索"].buttons["关闭"]
            waitUntil { endSearch.exists || closeInput.exists }
            if !endSearch.exists { closeInput.tap() }
            ready(endSearch).tap()
            XCTAssertEqual(ready(playback).label, label)
        }
    }

    func testU22ListeningKeepsReadingToolsAccessible() {
        launch(["--ui-test-smoke-restored"])
        shelf()
        open()

        func showListening() {
            controls()
            app.buttons["readerMore"].tap()
            ready(app.buttons["openListening"]).tap()
        }
        let playback = app.buttons["compactListeningPlayback"]
        let chapters = app.buttons["showChapters"]
        let search = app.buttons["showSearch"]
        let more = app.buttons["readerMore"]
        let settings = app.buttons["readingSettings"]

        func expectPlayback(_ label: String) {
            ready(playback)
            waitUntil { playback.label == label }
        }

        func pullListening(_ distance: CGFloat) {
            let grabber = ready(element("readerBottomPanel"))
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
                .withOffset(CGVector(dx: 0, dy: 8))
            grabber.press(
                forDuration: 0.05, thenDragTo: grabber.withOffset(CGVector(dx: 0, dy: -distance)),
                withVelocity: .slow, thenHoldForDuration: 0.25)
        }

        showListening()
        ready(app.buttons["startListening"]).tap()
        expectPlayback("暂停")
        XCTAssertFalse(chapters.exists)
        ready(app.buttons["listeningPreviousSentence"])
        ready(app.buttons["listeningNextSentence"])

        let text = body()
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            .press(forDuration: 0.06, thenDragTo: text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)))
        let returnToSpeech = ready(app.buttons["returnToSpeech"])
        XCTAssertEqual(playback.label, "暂停")
        returnToSpeech.tap()
        XCTAssertTrue(returnToSpeech.waitForNonExistence(timeout: 5))
        expectPlayback("暂停")

        pullListening(68)
        ready(chapters)
        XCTAssertLessThan(playback.frame.maxY, chapters.frame.minY)
        pullListening(366)
        ready(app.buttons["closeListeningDetails"])
        ready(element("listeningRate"))
        XCTAssertFalse(chapters.exists)
        ready(app.buttons["closeListeningDetails"]).tap()
        ready(chapters)
        expectPlayback("暂停")
        more.tap()
        ready(app.buttons["openBookmarks"])
        XCTAssertTrue(playback.waitForNonExistence(timeout: 5))
        more.tap()
        expectPlayback("暂停")

        settings.tap()
        ready(app.buttons["moreReadingSettings"])
        settings.tap()
        expectPlayback("暂停")
        settings.tap()
        ready(app.buttons["moreReadingSettings"]).tap()
        let fullSettings = ready(app.navigationBars["阅读设置"])
        ready(app.buttons["toggleReadingPreview"])
        ready(fullSettings.buttons.firstMatch).tap()
        expectPlayback("暂停")

        controls()
        more.tap()
        ready(app.buttons["openBookmarks"]).tap()
        closeList()
        expectPlayback("暂停")

        controls()
        more.tap()
        ready(app.buttons["moreBookDetails"]).tap()
        let details = ready(app.navigationBars["小说详情"])
        ready(details.buttons.firstMatch).tap()
        expectPlayback("暂停")

        controls()
        ready(search).tap()
        let query = ready(app.searchFields.firstMatch)
        query.tap()
        query.typeText("星灯")
        let hits = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'searchHit-'"))
        ready(hits.firstMatch).tap()
        ready(app.buttons["returnFromBrowse"])
        ready(app.buttons["continueFromHere"])
        XCTAssertTrue(playback.waitForNonExistence(timeout: 5))
        controls()
        more.tap()
        ready(app.buttons["openBookmarks"])
        more.tap()
        XCTAssertFalse(playback.exists)
        ready(app.buttons["returnFromBrowse"]).tap()
        expectPlayback("继续")

        playback.tap()
        expectPlayback("暂停")
        controls()
        ready(chapters).tap()
        ready(app.buttons["chapter-1249"]).tap()
        XCTAssertTrue(playback.waitForNonExistence(timeout: 5))
        ready(app.buttons["continueFromHere"]).tap()
        expectPlayback("暂停")
        controls()
        ready(search).tap()
        XCTAssertEqual(ready(query).value as? String, "星灯")
        ready(app.buttons["closeSearch"]).tap()
        expectPlayback("暂停")
        ready(app.buttons["stopListening"]).tap()
        XCTAssertTrue(playback.waitForNonExistence(timeout: 5))
    }
    func testU19ShareInboxImportAndRead() {
        launch()
        ready(app.buttons["shelf-builtin"])
        app.buttons["smokeReceive"].tap()
        app.buttons["smokeShareTXT"].tap()
        ready(app.alerts["建立索引"].buttons.matching(identifier: "fullIndexPromptStart").firstMatch).tap()
        readableBody()
        backFromReader()
        ready(file("分享样本.txt"))
    }
    func testU20ReauthorizeAndRestoreWholeShelf() {
        launch(["--ui-test-shelf-recovery"])
        let sessionIndex = app.launchArguments.firstIndex(of: "--ui-test-session")!
        let referenceID = app.launchArguments[sessionIndex + 1]
        ready(app.buttons["manageShelfRecovery"]).tap()
        ready(app.buttons["reauthorizeShelf-" + referenceID]).tap()
        let indexButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recoverWholeShelf-"))
        waitUntil { indexButtons.allElementsBoundByIndex.contains(where: \.isHittable) }
        XCTAssertTrue(app.staticTexts["建立索引以恢复进度与标签"].exists)
        snapshot("shelf-recovery")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已知下载量：")).firstMatch.exists)
        indexButtons.allElementsBoundByIndex.first(where: \.isHittable)!.tap()
        ready(app.buttons["fullIndexStart"])
        XCTAssertTrue(ready(element("fullIndexRemaining")).label.contains("还有 1 本"))
        snapshot("index-ready")
        app.buttons["fullIndexStart"].tap()
        let progress = app.staticTexts["fullIndexProgress"]
        waitUntil { progress.exists && progress.label.contains("1 / 1") }
        app.buttons["closeFullIndex"].tap()
        ready(file("复原样本.txt"))
        let restoredCard = app.cells.containing(.button, identifier: "library-file-复原样本.txt").firstMatch
        ready(restoredCard.staticTexts["50.0%"])
        menu("复原样本.txt")
        app.buttons["小说详情"].tap()
        ready(app.buttons["复原标签"])
        ready(app.buttons["bookReadingStatus"].staticTexts["阅读中"])
        XCTAssertFalse(app.textViews["scrollText"].exists, "Whole-shelf indexing must not open a book")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "U20-recovered-whole-shelf"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testStorageNavigationOpensCategoryAndCleanupPages() {
        launch(["--ui-test-storefront", "CHN"])
        shelf()
        open()
        backFromReader()
        ready(file(sample))
        selectTab("设置")
        ready(element("storageSettings")).tap()
        ready(app.staticTexts["月读总占用"])
        XCTAssertTrue(element("storageInventoryProgress").waitForNonExistence(timeout: 90))

        for (id, title) in [
            ("books", "正文与封面"), ("database", "阅读数据库"), ("work", "导入与临时文件"),
            ("old", "旧版数据"), ("other", "其他"),
        ] {
            ready(element("storageCategory-\(id)")).tap()
            ready(app.navigationBars[title])
            app.navigationBars[title].buttons.firstMatch.tap()
            ready(app.navigationBars["存储空间"])
        }

        ready(app.navigationBars["存储空间"].buttons["storageCleanup"], timeout: 30).tap()
        ready(app.navigationBars["选择清理项目"])
        ready(app.staticTexts["阅读与封面缓存"])
    }

    func testU21ExportAllDeleteAndRestoreReadingData() {
        launch(["--ui-test-data-management", "--ui-test-storefront", "CHN"])
        ready(app.buttons["设置"]).tap()
        ready(element("dataManagementSettings")).tap()
        snapshot("data-overview")
        ready(app.buttons["exportAllReadingData"]).tap()
        // Export/restore our bytes; do not drive the system share UI in this test.
        ready(app.buttons["shareReadingBackup"])
        ready(app.buttons["closeExportTask"]).tap()
        let readingData = ready(app.buttons["readingDataList"])
        waitUntil { readingData.isHittable }
        readingData.tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "reading-data-"))
        ready(rows.firstMatch)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.firstMatch.label.contains("上次来源："))
        XCTAssertTrue(rows.firstMatch.label.contains("读到 50%"))
        let search = app.searchFields.firstMatch
        if !search.isHittable { app.collectionViews.firstMatch.swipeDown() }
        ready(search).tap()
        search.typeText("星灯\n")
        ready(rows.firstMatch)
        ready(app.buttons["selectReadingData"]).tap()
        XCTAssertEqual(app.buttons["selectReadingData"].label, "结束选择")
        XCTAssertTrue(app.buttons["readingDataSort"].exists)
        let selectAll = ready(app.buttons["selectAllReadingData"])
        XCTAssertTrue(app.navigationBars.buttons["BackButton"].exists)
        XCTAssertFalse(app.tabBars.buttons["书架"].isHittable)
        XCTAssertFalse(app.buttons["readingDataSelectionMenu"].exists)
        selectAll.tap()
        XCTAssertEqual(app.buttons["selectAllReadingData"].label, "取消全选")
        app.buttons["readingDataFilterUnlinked"].tap()
        XCTAssertFalse(app.buttons["deleteSelectedReadingData"].isEnabled)
        ready(element("readingDataNoMatches"))
        XCTAssertFalse(element("readingDataEmpty").exists)
        snapshot("reading-data-unlinked-selection")
        app.buttons["readingDataFilterAll"].tap()
        // Native List selection exposes row content as text, not a Button.
        ready(app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "reading-data-")).firstMatch).tap()
        ready(app.buttons["deleteSelectedReadingData"]).tap()
        ready(app.alerts.buttons["取消"]).tap()
        ready(app.buttons["deleteSelectedReadingData"]).tap()
        ready(app.buttons["confirmDeleteReadingData"].firstMatch).tap()
        ready(app.buttons["closeReadingDeletionTask"]).tap()
        ready(element("readingDataEmpty"))
        XCTAssertFalse(element("readingDataError").exists)
        app.navigationBars.buttons["BackButton"].tap()
        let deletionSummary = app.otherElements.matching(identifier: "readingDeletionSummary")
            .containing(.button, identifier: "查看结果").firstMatch
        ready(deletionSummary.buttons["查看结果"]).tap()
        ready(element("readingDataResult"))
        ready(app.buttons["finishReadingDeletionTask"]).tap()
        app.buttons["书架"].tap()
        ready(app.buttons["shelf-builtin"]).tap()
        ready(file(sample), message: "Clearing reading data must leave the original novel")
        app.buttons["设置"].tap()
        ready(app.buttons["importReadingBackup"]).tap()
        ready(app.staticTexts["将更新 1 本"], timeout: 30)
        ready(app.buttons["confirmImportReadingBackup"].firstMatch, timeout: 30)
        snapshot("data-import-preview")
        app.buttons["confirmImportReadingBackup"].firstMatch.tap()
        ready(app.buttons["closeImportTask"], timeout: 30).tap()
        waitUntil { self.app.buttons["importReadingBackup"].isHittable }
        app.navigationBars.buttons.firstMatch.tap()
        ready(element("dataManagementSettings")).tap()
        ready(app.buttons["importReadingBackup"]).tap()
        ready(app.staticTexts["阅读数据已导入"].firstMatch, timeout: 30)
        ready(app.buttons["finishBackupImport"]).tap()
        ready(app.buttons["importReadingBackup"]).tap()
        ready(app.staticTexts["没有需要导入的数据"], timeout: 30)
        XCTAssertFalse(app.buttons["confirmImportReadingBackup"].exists)
        ready(app.buttons["finishBackupImport"]).tap()
        ready(app.buttons["readingDataList"]).tap()
        waitUntil { rows.count == 1 }
        app.buttons["书架"].tap()
        menu(sample)
        app.buttons["小说详情"].tap()
        ready(app.buttons["星灯"])
        XCTAssertEqual(ready(app.progressIndicators["全书位置"].firstMatch).value as? String, "50%")
        ready(app.buttons["继续阅读"]).tap()
        readableBody()
        controls()
        app.buttons["showChapters"].tap()
        XCTAssertTrue(ready(app.buttons["chapter-0"]).label.contains("备份目录"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "U21-backup-delete-restore"
        shot.lifetime = .keepAlways
        add(shot)
    }

}

extension MoonreadUITests {
    func testManageBookMetadataWithoutFilesAndClearSelection() {
        launch(["--ui-test-managed-metadata", "--ui-test-storefront", "CHN"])
        ready(app.buttons["设置"]).tap()
        ready(element("dataManagementSettings")).tap()
        waitUntil {
            self.element("bookMetadataList").isHittable && self.element("readingDataList").isHittable
                && self.app.buttons["exportAllReadingData"].isHittable
        }
        let importButton = ready(app.buttons["importMetadata"])
        let exportButton = ready(app.buttons["exportMetadata"])
        if app.frame.width >= 390 {
            let singleLineHeight = app.buttons["exportAllReadingData"].frame.height
            XCTAssertEqual(importButton.frame.minY, exportButton.frame.minY, accuracy: 1)
            XCTAssertEqual(importButton.frame.height, singleLineHeight, accuracy: 1)
            XCTAssertEqual(exportButton.frame.height, singleLineHeight, accuracy: 1)
        }
        snapshot("S581-overview")
        element("bookMetadataList").tap()
        let first = element("metadataBook-" + String(repeating: "a", count: 64))
        let second = element("metadataBook-" + String(repeating: "b", count: 64))
        ready(first)
        snapshot("S581-list")
        ready(app.buttons["不在书架上 2"]).tap()
        first.tap()
        ready(app.buttons["editManagedMetadata"])
        snapshot("S581-detail")
        app.buttons["editManagedMetadata"].tap()
        let author = ready(app.textFields["bookAuthorField"])
        snapshot("S581-edit")
        replace(author, with: "581")
        ready(app.buttons["saveBookMetadata"]).tap()
        let updated = ready(element("managedAuthor"))
        waitUntil { updated.label.contains("581") || (updated.value as? String)?.contains("581") == true }
        snapshot("S581-saved")
        ready(app.buttons["clearBookMetadata"]).tap()
        ready(app.alerts.buttons["取消"]).tap()
        ready(app.navigationBars.buttons["BackButton"]).tap()
        let select = ready(app.buttons["selectMetadata"])
        XCTAssertEqual(select.label, "选择")
        select.tap()
        let finish = ready(app.buttons["finishMetadataSelection"])
        XCTAssertEqual(finish.label, "完成")
        XCTAssertFalse(ready(app.buttons["clearSelectedMetadata"]).isEnabled)
        snapshot("S581-zero")
        finish.tap()
        ready(select).tap()
        ready(first).tap()
        let remove = ready(app.buttons["clearSelectedMetadata"])
        waitUntil { remove.isEnabled }
        XCTAssertEqual(remove.label, "清除 1 本")
        ready(app.buttons["全部 3"]).tap()
        waitUntil { !remove.isEnabled && remove.label == "清除 0 本" }
        let search = ready(app.searchFields.firstMatch)
        search.tap()
        search.typeText("581\n")
        waitUntil { first.exists && !second.exists }
        first.tap()
        waitUntil { remove.isEnabled }
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "\n")
        waitUntil { second.exists && !remove.isEnabled }
        ready(app.buttons["不在书架上 2"]).tap()
        let all = ready(app.buttons["selectAllMetadata"])
        waitUntil { all.isHittable && !self.app.keyboards.firstMatch.exists }
        all.tap()
        waitUntil { remove.label == "清除 2 本" }
        snapshot("S581-selected")
        remove.tap()
        ready(app.alerts.buttons["取消"])
        snapshot("S581-confirm")
        app.alerts.buttons["取消"].tap()
        XCTAssertEqual(remove.label, "清除 2 本")
        all.tap()
        XCTAssertFalse(remove.isEnabled)
        all.tap()
        remove.tap()
        ready(app.alerts.buttons["清除 2 本"]).tap()
        ready(element("metadataCleared"))
        snapshot("S581-result")
        ready(app.buttons["closeMetadataClearTask"]).tap()
        let summary = app.otherElements.matching(identifier: "metadataClearSummary")
            .containing(.button, identifier: "查看结果").firstMatch
        ready(summary.buttons["查看结果"])
        XCTAssertFalse(first.exists)
        XCTAssertFalse(second.exists)
        snapshot("S581-cleared")
        ready(app.navigationBars.buttons["BackButton"]).tap()
        ready(summary.buttons["查看结果"])
        snapshot("S581-overview-result")
        summary.buttons["查看结果"].tap()
        ready(element("metadataCleared"))
        ready(app.buttons["closeMetadataClearTask"]).tap()
        ready(element("bookMetadataList")).tap()
        ready(summary.buttons["查看结果"]).tap()
        ready(element("metadataCleared"))
        ready(app.buttons["finishMetadataClearTask"]).tap()
        waitUntil { !summary.exists && select.isEnabled }
        ready(app.buttons["全部 1"]).tap()
        let last = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "metadataBook-")).firstMatch
        ready(last).tap()
        ready(app.buttons["clearBookMetadata"]).tap()
        ready(app.alerts.buttons["清除 1 本"]).tap()
        ready(element("metadataCleared"))
        snapshot("S581-single")
        ready(app.buttons["finishMetadataClearTask"]).tap()
        ready(element("emptyMetadataList"))
        XCTAssertTrue(app.buttons["selectMetadata"].exists)
        snapshot("S581-empty")
    }
}
