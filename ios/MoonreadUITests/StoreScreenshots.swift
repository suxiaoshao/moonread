import UIKit
import XCTest

/// Opt-in synthetic photography; never part of the critical UI test plan.
@MainActor final class StoreScreenshots: XCTestCase {
    private let app = XCUIApplication()
    private let testData = UITestDataCleanup()
    private let environment = ProcessInfo.processInfo.environment
    private var language = "zh-Hans"
    private func option(_ name: String) -> String? {
        guard let value = environment[name], !value.isEmpty, !value.hasPrefix("$(") else { return nil }
        return value
    }
    override func tearDown() {
        guard environment["STORE_SCREENSHOTS"] == "1" else { return }
        MainActor.assumeIsolated { [app, testData] in
            app.terminate()
            do { try testData.finish(in: app) } catch {
                XCTFail("Could not clean isolated screenshot data (\(UITestDataCleanup.diagnostic(error)))")
            }
        }
    }
    func testCapture() throws {
        continueAfterFailure = false
        guard environment["STORE_SCREENSHOTS"] == "1" else { throw XCTSkip("Use the StoreScreenshots scheme") }
        // The host exporter owns matrix expansion/deduplication. The runner only
        // receives this selected batch, never host file paths or user novels.
        try exchange(["kind": "plan"])
        let captures = try JSONDecoder().decode([StoreShotCapture].self, from: Data(contentsOf: gate.appendingPathComponent("plan.json")))
        XCTAssertFalse(captures.isEmpty)
        for capture in captures {
            try XCTContext.runActivity(named: capture.id) { _ in try photograph(capture) }
        }
    }
    private func photograph(_ capture: StoreShotCapture, retryListening: Bool = true) throws {
        language = capture.language
        let f = try StoreShotFixture.localized(language)
        app.terminate()
        try exchange(["kind": "setup", "capture": try object(capture)])
        // Duo posture is selected in DeviceHub; rotating XCUIDevice cannot unfold it.
        if !capture.group.hasPrefix("duo-") && capture.orientation != "current" {
            let target: UIDeviceOrientation = capture.orientation == "landscape" ? .landscapeLeft : .portrait
            if XCUIDevice.shared.orientation != target { XCUIDevice.shared.orientation = target }
        }
        let json = String(decoding: try JSONEncoder().encode(capture), as: UTF8.self)
        let session = try testData.prepare(in: app, screenshot: true)
        app.launchArguments = [
            "--ui-testing", "--ui-test-session", session,
            "--ui-test-reader-fixture", "--ui-test-store-screenshots", "--ui-test-store-capture", json,
            "--disable-tips", "--ui-test-storefront", capture.storefront,
            "-AppleLanguages", "(\(language))", "-AppleLocale", capture.locale,
        ]
        app.launchEnvironment["MOONREAD_TEST_CREDENTIALS"] = "memory"
        app.launch()
        let settingsOverview = capture.scene == "R10" || capture.scene == "R21"
        if settingsOverview { deferAccountVerification() }
        if capture.isPage {
            let readyID = [
                "book-details": "statisticsSummary", "reader-settings": "readerTypographyControls",
                "settings": "readerThemeSettings", "library-home": "shelf-builtin",
            ]
            if let id = readyID[capture.scene] {
                settled(ready(element(id), timeout: 40))
            } else {
                readableBody()
                settled(body())
            }
        } else {
            switch try XCTUnwrap(StoreShotScene.scene(for: capture)) {
            case .backup:
                settled(ready(app.buttons["exportAllReadingData"], timeout: 40))
                if capture.scene == "M01" || capture.scene == "M02" {
                    ready(app.buttons["exportMetadata"]).tap()
                    let generate = ready(app.buttons["metadataGenerateExport"])
                    settled(generate)
                    if capture.scene == "M02" {
                        generate.tap()
                        let resultLabel = language == "en" ? "Share or save" : "分享或存储"
                        waitUntil(timeout: 40) { generate.exists && generate.label == resultLabel && generate.isHittable }
                        settled(generate)
                    }
                }
            case .typography:
                settled(ready(element("readerTypographyControls"), timeout: 40))
            case .statistics: settled(ready(element("statisticsRhythmChart"), timeout: 40))
            case .shelf:
                ready(element("libraryGrid"), timeout: 40)
                settled(ready(file(f.books[0].title + ".txt")))
            case .resumeHome:
                ready(app.buttons["shelf-builtin"], timeout: 40)
                ready(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'savedFilter-'")).firstMatch)
                ready(file(f.books[0].title + ".txt"), timeout: 40)
                settled(ready(element("recentCoverRow"), timeout: 40))
            case .homeEditor:
                ready(app.buttons["shelf-builtin"], timeout: 40)
                ready(app.buttons["libraryActions"]).tap()
                let editor = language == "en" ? "Edit Home" : language == "zh-Hant" ? "編輯首頁" : "编辑首页"
                ready(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", editor)).firstMatch).tap()
                let hidden = language == "en" ? "Hidden" : language == "zh-Hant" ? "隱藏" : "隐藏"
                settled(ready(app.staticTexts[hidden], timeout: 30))
            case .storageOverview:
                settled(ready(element("storageCategory-database"), timeout: 40))
                waitUntil(timeout: 40) { !self.element("storageInventoryProgress").exists }
            case .author:
                ready(app.buttons[f.author], timeout: 40).tap()
                ready(element("authorWorkCount"), timeout: 40)
                settled(ready(element("authorReadingSummary"), timeout: 40))
            case .librarySearch:
                ready(app.buttons["searchFilters"], timeout: 40)
                settled(ready(file(f.books[0].title + ".txt"), timeout: 40))
                if app.keyboards.firstMatch.exists { ready(element("structuredSearchCount")).tap() }
                waitUntil { !self.app.keyboards.firstMatch.exists }
                let save = ready(app.buttons["saveVirtualShelf"], timeout: 40)
                waitUntil { save.isEnabled }
                settled(save)
            case .backupReview:
                settled(ready(app.buttons["confirmImportReadingBackup"], timeout: 40))
            case .txtImport:
                photographTXTImport(f)
            case .annotation:
                readableBody()
                let text = body()
                let prefix = "StoreShotAnnotation:"
                waitUntil { (text.value as? String)?.hasPrefix(prefix) == true }
                let value = try XCTUnwrap(text.value as? String)
                let point = value.dropFirst(prefix.count).split(separator: ",").compactMap { Double($0) }
                let x = try XCTUnwrap(point.first)
                let y = try XCTUnwrap(point.dropFirst().first)
                // Anchor to the text view on Duo, where the app can occupy either display.
                let origin = text.frame.origin
                text.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: x - origin.x, dy: y - origin.y)).tap()
                settled(ready(app.staticTexts[f.notes[0][1]]))
            case .recap:
                ready(app.buttons["aiConversation-store-shot-recap"], timeout: 40).tap()
                settled(ready(app.tables["aiMessages"], timeout: 20))
                app.tables["aiMessages"].swipeDown()
            case .widget:
                ready(app.buttons["shelf-builtin"], timeout: 40)
                try homeWidget(fixture: f)
            case .notes:
                readableBody()
                controls()
                ready(app.buttons["readerMore"]).tap()
                ready(app.buttons["openNotes"]).tap()
                settled(
                    ready(
                        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'noteRow-' ")).firstMatch,
                        timeout: 20))
                // Keep the production export menu closed so it cannot cover the title.
                let options = ready(app.buttons.matching(NSPredicate(format: "label IN %@", ["小说选项", "小說選項", "Book Options"])).firstMatch)
                settled(options)
                XCTAssertTrue(options.isHittable)
            case .search:
                readableBody()
                controls()
                ready(app.buttons["showSearch"]).tap()
                let query = ready(app.searchFields.firstMatch)
                query.tap()
                query.typeText((language == "en" ? "Lin Zhou" : "林舟") + "\n")
                ready(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'searchHit-' ")).firstMatch, timeout: 20)
                settled(ready(element("searchStatus"), timeout: 20))
            case .continuation:
                readableBody()
                settled(ready(app.buttons["acceptSyncedProgress"], timeout: 20))
            case .listeningSelection:
                photographListeningSelection()
            case .jumpHistory:
                photographJumpHistory(f)
            case .listening:
                let interruption = addUIInterruptionMonitor(withDescription: "Defer Apple Account verification for R15") { alert in
                    self.deferAccountVerification(in: alert)
                }
                defer { removeUIInterruptionMonitor(interruption) }
                deferAccountVerification()
                readableBody(timeout: 45)
                let playback = app.buttons["compactListeningPlayback"]
                if !playback.waitForExistence(timeout: 15) {
                    if capture.isPad {
                        // Send an action outside the verification dialog so XCTest can run its interruption monitor.
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.15)).tap()
                    }
                    if !playback.waitForExistence(timeout: 5) {
                        if retryListening {
                            try photograph(capture, retryListening: false)
                            return
                        }
                        XCTFail("R15 listening compact control unavailable")
                        return
                    }
                }
                let pause = language == "en" ? "Pause" : language == "zh-Hant" ? "暫停" : "暂停"
                waitUntil { playback.label == pause && playback.isHittable }
                let previous = app.buttons["listeningPreviousSentence"]
                let next = app.buttons["listeningNextSentence"]
                waitUntil { previous.exists && next.exists && !previous.frame.isEmpty && !next.frame.isEmpty }
                settled(playback)
                XCTAssertFalse(
                    XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists,
                    "R15 cannot capture a system alert")
            default:
                readableBody()
                settled(body())
            }
        }
        if settingsOverview {
            deferAccountVerification()
            if capture.isPad {
                // Dismiss the iPad window switcher hint without activating a settings row.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.96)).tap()
                let content = capture.scene == "R10" ? app.buttons["exportAllReadingData"] : element("storageCategory-database")
                settled(ready(content))
            }
            XCTAssertFalse(
                XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists,
                "Cannot capture a system alert")
        }
        if capture.scene != "R04" { XCTAssertFalse(app.alerts.firstMatch.exists, "Unexpected alert is not a valid scene") }
        try exchange(["kind": "photo", "capture": try object(capture)])
    }
    private func photographListeningSelection() {
        readableBody()
        let text = body()
        settled(text)
        let title = language == "en" ? "Listen from here" : language == "zh-Hant" ? "從這裡開始聽" : "从这里开始听"
        let command = app.buttons[title].firstMatch
        let more = app.buttons.matching(
            NSPredicate(
                format: "identifier == 'Next' OR label IN %@", ["下一页", "下一頁", "Next Page", "Next page"]
            )
        ).firstMatch
        // A short line or a paragraph break has no word at a fixed screen position.
        for point in [CGVector(dx: 0.30, dy: 0.22), CGVector(dx: 0.44, dy: 0.27), CGVector(dx: 0.30, dy: 0.39)] {
            text.coordinate(withNormalizedOffset: point).press(forDuration: 1)
            if more.waitForExistence(timeout: 3) {
                more.tap()
                break
            }
            if command.exists { break }
        }
        ready(command)
        if !command.isHittable {
            // UIKit expands the horizontal edit bar into a scrollable menu on iPhone.
            let menu = app.collectionViews.containing(.button, identifier: title).firstMatch
            let origin = ready(menu).coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: menu.frame.width / 2, dy: 300)).press(
                forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: menu.frame.width / 2, dy: 70)))
        }
        waitUntil { command.isHittable }
        settled(command)
    }
    private func photographJumpHistory(_ fixture: StoreShotFixture) {
        readableBody()
        for title in [fixture.mainChapters[0], fixture.mainChapters[2]] {
            controls()
            ready(app.buttons["showChapters"]).tap()
            ready(app.buttons[title]).tap()
            ready(app.buttons["continueFromHere"]).tap()
        }
        controls()
        ready(app.buttons["readerMore"]).tap()
        ready(app.buttons["showReadingHistory"]).tap()
        let visits = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'readingHistory-'"))
        waitUntil { visits.count >= 3 }
        settled(ready(app.buttons["closeReadingHistory"]))
    }
    private func deferAccountVerification() {
        _ = deferAccountVerification(in: XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch)
    }
    private func deferAccountVerification(in alert: XCUIElement) -> Bool {
        let titles = ["Apple Account Verification", "Apple 账户验证", "Apple 帳號驗證"]
        guard alert.exists else { return false }
        let title = alert.label.replacingOccurrences(of: "\u{00a0}", with: " ")
        guard titles.contains(title) || alert.staticTexts.matching(NSPredicate(format: "label IN %@", titles)).firstMatch.exists else {
            return false
        }
        let later = alert.buttons.matching(
            NSPredicate(
                format: "label IN %@",
                ["Not Now", "现在不要", "稍后", "現在不要", "稍後"])
        ).firstMatch
        guard later.isHittable else { return false }
        later.tap()
        return true
    }
    private func photographTXTImport(_ fixture: StoreShotFixture) {
        let english = language == "en"
        ready(app.buttons["shelf-builtin"], timeout: 40)
        ready(app.buttons["libraryActions"]).tap()
        ready(app.buttons[english ? "Import Books" : "导入小说"]).tap()

        let browse = ready(app.buttons[english ? "Browse" : "浏览"].firstMatch, timeout: 20)
        let phone = english ? "On My iPhone" : "我的iPhone"
        let title = fixture.importDemoFolder
        let heading = app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
        let files = fixture.importDemoNames.map { app.collectionViews.staticTexts[$0].firstMatch }
        if !heading.exists { browse.tap() }
        // The picker remembers the most recent location across launches.
        for _ in 0..<8 {
            if heading.exists { break }
            if let next = [title, "Moonread", "月读", phone].map(pickerItem)
                .first(where: { $0.exists && $0.isHittable })
            {
                next.tap()
                continue
            }
            let back = app.navigationBars.buttons["DOC.navBarButton.backInHistory"].firstMatch
            guard back.exists && back.isEnabled else { break }
            back.tap()
        }
        ready(heading)
        if !files[0].exists {
            let options = app.navigationBars.buttons.matching(
                NSPredicate(
                    format: "identifier BEGINSWITH %@", "DOC.itemCollectionMenuButton"
                )
            ).firstMatch
            ready(options).tap()
            ready(app.buttons[english ? "View Options" : "显示选项"].firstMatch).tap()
            let row = ready(app.switches["Show All Filename Extensions"])
            let showExtensions = ready(row.switches.firstMatch)
            if showExtensions.value as? String != "1" {
                showExtensions.tap()
            }
            waitUntil(message: "The file picker should show filename extensions") {
                showExtensions.value as? String == "1"
            }
            ready(app.navigationBars.buttons[english ? "Done" : "完成"].firstMatch).tap()
        }
        for file in files {
            settled(ready(file))
        }
        XCTAssertTrue(browse.exists, "The file picker must match the capture language")
    }

    private func pickerItem(_ label: String) -> XCUIElement {
        app.collectionViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
    }
    private func homeWidget(fixture: StoreShotFixture) throws {
        // Prepare a real medium Continue Reading widget once in the simulator's
        // Home Screen. SpringBoard's editing animations never become idle on
        // some runtimes, so photography does not automate its edit/gallery UI.
        XCUIDevice.shared.press(.home)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let widgets = home.descendants(matching: .any).matching(
            NSPredicate(
                format: "label IN %@ AND value IN %@", ["月读", "月讀", "Moonread"], ["小组件", "小工具", "Widget"]))
        func visible(_ element: XCUIElement) -> Bool {
            element.exists && !element.frame.isEmpty && home.frame.contains(element.frame)
        }
        // The last Home page hosts the retained development icons. Its
        // previous page is the dedicated widget page; do not edit/uninstall.
        if !widgets.allElementsBoundByIndex.contains(where: visible) { home.swipeRight() }
        let content = home.descendants(matching: .any).matching(
            NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
                fixture.books[0].title, fixture.mainChapters[1], "42%"))
        // WidgetKit can replace the remote view during the wait. Require a
        // visible widget and the current localized content in the same check.
        waitUntil(timeout: 45, message: "R04: open the widget-only page (before the runner page) and check the system language") {
            widgets.allElementsBoundByIndex.contains(where: visible) && content.allElementsBoundByIndex.contains(where: visible)
        }
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func file(_ title: String) -> XCUIElement { app.buttons["library-file-" + title].firstMatch }
    @discardableResult private func ready(_ element: XCUIElement, timeout: TimeInterval = 10) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Missing \(element)")
        return element
    }
    private func body(timeout: TimeInterval = 10) -> XCUIElement {
        ready(app.textViews.matching(NSPredicate(format: "identifier IN %@", ["scrollText", "pageText"])).firstMatch, timeout: timeout)
    }
    private func readableBody(timeout: TimeInterval = 10) {
        for _ in 0..<4 {
            let text = body(timeout: timeout)
            if !text.label.hasPrefix("封面") { break }
            text.swipeUp()
        }
        XCTAssertFalse(body(timeout: timeout).label.isEmpty)
    }
    private func controls() {
        if !app.buttons["readingSettings"].exists { body().tap() }
        ready(app.buttons["readingSettings"])
    }
    private func waitUntil(timeout: TimeInterval = 15, message: String = "", _ condition: @escaping () -> Bool) {
        if condition() { return }
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, message)
    }
    private func settled(_ element: XCUIElement) {
        var previous = CGRect.null
        var stable = 0
        waitUntil {
            let frame = element.frame
            stable = frame == previous && !frame.isEmpty ? stable + 1 : 0
            previous = frame
            return stable >= 2
        }
    }
    private var gate: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-StoreScreenshots", isDirectory: true) }
    private func object(_ capture: StoreShotCapture) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(capture))
    }
    private func exchange(_ fields: [String: Any]) throws {
        try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: true)
        let ack = gate.appendingPathComponent("ack"), token = UUID().uuidString
        try? FileManager.default.removeItem(at: ack)
        let item = fields.merging(["token": token]) { _, new in new }
        try JSONSerialization.data(withJSONObject: item).write(to: gate.appendingPathComponent("request.json"), options: .atomic)
        let received = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                (try? String(contentsOf: ack, encoding: .utf8)) == token
                    || FileManager.default.fileExists(atPath: self.gate.appendingPathComponent("error.txt").path)
            }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [received], timeout: 60), .completed, "Exporter timeout; see build/StoreScreenshots/export.log")
        if let error = try? String(contentsOf: gate.appendingPathComponent("error.txt"), encoding: .utf8) { XCTFail(error) }
        XCTAssertEqual(try String(contentsOf: ack, encoding: .utf8), token)
        try FileManager.default.removeItem(at: gate.appendingPathComponent("request.json"))
    }
}
