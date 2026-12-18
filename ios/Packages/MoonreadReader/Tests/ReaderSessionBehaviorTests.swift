import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadData
@testable import MoonreadReader

final class ReaderSessionReaderIntegrationTests: ReaderRenderingFixture {
    func testRotorVisitsDistinctSourceStopsWithoutWrapping() {
        let stops = ReaderRotorStops(chapters: [240, 0, 90, 90], bookmarks: [320, 12])
        XCTAssertEqual(stops.chapters, [0, 90, 240])
        XCTAssertEqual(ReaderRotorStops.next(in: stops.chapters, from: nil, forward: true), 0)
        XCTAssertNil(ReaderRotorStops.next(in: stops.chapters, from: nil, forward: false))
        XCTAssertEqual(ReaderRotorStops.next(in: stops.chapters, from: 90, forward: true), 240)
        XCTAssertEqual(ReaderRotorStops.next(in: stops.chapters, from: 100, forward: false), 90)
        XCTAssertEqual(ReaderRotorStops.next(in: stops.chapters, from: 90, forward: false), 0)
        XCTAssertNil(ReaderRotorStops.next(in: stops.chapters, from: 240, forward: true))
        XCTAssertNil(ReaderRotorStops.next(in: stops.chapters, from: 0, forward: false))
        XCTAssertEqual(ReaderRotorStops.next(in: stops.bookmarks, from: 90, forward: true), 320)
        XCTAssertEqual(ReaderRotorStops.next(in: stops.bookmarks, from: 90, forward: false), 12)
        XCTAssertNil(ReaderRotorStops.next(in: [], from: 90, forward: true))
    }

    @MainActor func testNativeRotorsRouteToSourceDestinationsOutsideTheVisibleWindow() throws {
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        controller.readingSurface.frame = CGRect(x: 0, y: 0, width: 390, height: 420)
        let window = ReadingWindow.preview(chunks: Array(readingChunks().prefix(2)))
        var settings = defaultReaderSettings()
        settings.mode = .scroll
        controller.configure(
            window: window, settings: settings, anchor: 0, dark: false, typeSize: .large,
            compactHeaderHeight: 22, controlsVisible: false, toggleControls: {},
            readingBegan: {}, changed: { _, _ in })
        controller.rebuild()
        let text = try XCTUnwrap(controller.scrollText)
        let chapter = window.end + 100, bookmark = chapter + 100
        controller.updateAccessibilityRotors(ReaderRotorStops(chapters: [0, chapter], bookmarks: [bookmark]))
        var positions: [UInt64] = []
        controller.navigateFromRotor = {
            positions.append($0)
            return true
        }
        let predicate = UIAccessibilityCustomRotorSearchPredicate()
        predicate.currentItem = UIAccessibilityCustomRotorItemResult(targetElement: text, targetRange: nil)
        predicate.searchDirection = .next
        let rotors = try XCTUnwrap(controller.view.accessibilityCustomRotors)
        XCTAssertEqual(rotors.count, 2)
        for rotor in rotors { XCTAssertNotNil(rotor.itemSearchBlock(predicate)) }
        XCTAssertEqual(positions, [chapter, bookmark])
        XCTAssertEqual(controller.window, window)
        controller.updateAccessibilityRotors(ReaderRotorStops())
        XCTAssertTrue(controller.view.accessibilityCustomRotors?.isEmpty == true)
    }

    @MainActor func testScrollAccessibilityKeepsOnlyTheVisibleBodyAndRestoresTheCover() throws {
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        controller.readingSurface.frame = CGRect(x: 0, y: 0, width: 390, height: 420)
        let body = (1...100).map { "Line \($0) carries the story forward.\n" }.joined()
        let window = ReadingWindow.preview(chunks: [.init(index: 0, startUtf8: 0, endUtf8: UInt64(body.utf8.count), text: body)])
        var settings = defaultReaderSettings()
        settings.mode = .scroll
        controller.configure(
            window: window, settings: settings, anchor: 0, dark: false, typeSize: .large,
            coverTitle: "Test cover", showingCover: true, compactHeaderHeight: 22,
            controlsVisible: false, toggleControls: {}, readingBegan: {}, changed: { _, _ in })
        controller.rebuild()
        let text = try XCTUnwrap(controller.scrollText)
        let cover = try XCTUnwrap(controller.scrollCover?.view)
        XCTAssertFalse(cover.accessibilityElementsHidden)
        XCTAssertTrue(text.accessibilityScroll(.down))
        XCTAssertTrue(cover.accessibilityElementsHidden)
        let first = try XCTUnwrap(text.accessibilityLabel)
        XCTAssertTrue(first.contains("Line 1 "))
        XCTAssertFalse(first.contains("Line 100 "))
        XCTAssertTrue(text.accessibilityScroll(.down))
        XCTAssertGreaterThan(controller.anchor, 0)
        XCTAssertNotEqual(text.accessibilityLabel, first)
        for _ in 0..<3 where controller.scrollReadingPage(forward: false) {}
        XCTAssertTrue(controller.isCoverVisible)
        XCTAssertFalse(cover.accessibilityElementsHidden)
    }

    @MainActor func testAccessibilityScrollKeepsItsVisibleLineAcrossBoundedWindows() throws {
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 420))
        host.addSubview(controller.view)
        controller.view.frame = host.bounds
        controller.readingSurface.frame = host.bounds
        var settings = defaultReaderSettings()
        settings.mode = .scroll
        var end: UInt64 = 0
        let chunks = (0..<3).map { block in
            let body = (1...24).map { "Block \(block) line \($0) carries the story forward.\n" }.joined()
            let start = end
            end += UInt64(body.utf8.count)
            return TextChunk(index: UInt32(block), startUtf8: start, endUtf8: end, text: body)
        }
        let first = ReadingWindow.preview(chunks: Array(chunks.prefix(2)), trailing: .more(chunks[2].startUtf8))
        var requests: [SourceSpan] = []
        controller.requestWindow = { direction, keep in
            guard direction == .forward else { return false }
            requests.append(keep)
            return true
        }
        func configure(_ window: ReadingWindow, at anchor: UInt64) {
            controller.configure(
                window: window, settings: settings, anchor: anchor, dark: false, typeSize: .large,
                coverTitle: "Test cover", compactHeaderHeight: 22, controlsVisible: false, toggleControls: {},
                readingBegan: {}, changed: { _, _ in })
        }
        configure(first, at: chunks[1].startUtf8)
        controller.rebuild()
        let text = try XCTUnwrap(controller.scrollText)
        let oldAnchor = controller.anchor
        XCTAssertTrue(text.accessibilityScroll(.down))
        XCTAssertGreaterThan(controller.anchor, oldAnchor)
        for _ in 0..<4 where requests.isEmpty {
            XCTAssertTrue(text.accessibilityScroll(.down))
        }
        let requested = try XCTUnwrap(requests.first)
        XCTAssertGreaterThanOrEqual(requested.startUtf8, chunks[1].startUtf8)
        XCTAssertLessThanOrEqual(requested.endUtf8, chunks[2].startUtf8)
        let visible = try XCTUnwrap(controller.captureViewport())

        configure(.preview(chunks: Array(chunks.suffix(2)), trailing: .end), at: controller.anchor)
        XCTAssertTrue(controller.scrollText === text)
        XCTAssertNil(controller.scrollCover)
        let restored = try XCTUnwrap(controller.captureViewport())
        XCTAssertEqual(restored.offset, visible.offset)
        XCTAssertEqual(restored.lineY, visible.lineY, accuracy: 1)
        for _ in 0..<4 where controller.anchor < chunks[2].startUtf8 {
            XCTAssertTrue(text.accessibilityScroll(.down))
        }
        XCTAssertGreaterThanOrEqual(controller.anchor, chunks[2].startUtf8)
        XCTAssertTrue(text.accessibilityLabel?.contains("Block 2") == true)
    }

    func testDirectoryKeepsEachPinnedVolumeAndLeavesInFlowHeadersAlone() throws {
        let view = ChapterViewport()
        view.viewport = CGRect(x: 0, y: 130, width: 400, height: 600)
        func frame(_ y: CGFloat) -> CGRect { CGRect(x: 0, y: y, width: 400, height: 44) }
        view.frames = [.volume(0): frame(174), .chapter(1, 0): frame(218)]
        XCTAssertNil(view.toggle(0, expanding: false, revision: 1))
        XCTAssertNil(view.toggle(0, expanding: true, revision: 1))

        view.frames = [.volume(0): frame(130), .chapter(24, 0): frame(130), .chapter(28, 0): frame(405)]
        XCTAssertEqual(view.toggle(0, expanding: false, revision: 1)?.fraction, 0)
        view.frames = [.volume(40): frame(130), .chapter(60, 40): frame(432)]
        XCTAssertEqual(view.toggle(40, expanding: false, revision: 1)?.offset, 40)
        XCTAssertEqual(view.toggle(0, expanding: true, revision: 1)?.offset, 28)
        XCTAssertEqual(view.toggle(40, expanding: true, revision: 1)?.offset, 60)
        view.frames = [.volume(40): frame(130), .chapter(61, 40): frame(130)]
        XCTAssertNil(view.nearest(in: 40, revision: 1), "A completely occluded chapter is not a reading anchor")
        view.frames[.chapter(62, 40)] = frame(250)
        view.beforeSearch = view.nearest(revision: 1)
        XCTAssertEqual(view.beforeSearch?.offset, 62)
        _ = view.toggle(40, expanding: false, revision: 1)
        view.reset()
        XCTAssertNil(view.beforeSearch)
        XCTAssertNil(view.toggle(40, expanding: true, revision: 2))
    }

    func testPreparationActionsDistinguishEncodingAndChangedSources() {
        func actions(_ failure: any Error, hasReading: Bool = true, sourceAvailable: Bool = true) -> ReaderPreparationActions {
            ReaderPreparationActions(failure: failure, hasReading: hasReading, sourceAvailable: sourceAvailable)
        }
        XCTAssertEqual(actions(DataError.sourceChanged).retry, .reopen)
        XCTAssertFalse(actions(DataError.sourceChanged).offersEncoding)
        XCTAssertEqual(actions(ReaderError.SourceChanged, hasReading: false).retry, .open)
        XCTAssertTrue(actions(ReaderError.Decode(message: "fixture")).offersEncoding)
        XCTAssertTrue(actions(ReaderError.BinaryContent).offersEncoding)
        XCTAssertFalse(actions(ReaderError.BinaryContent, sourceAvailable: false).offersEncoding)
        XCTAssertFalse(actions(ReaderError.Paused).offersEncoding)
        XCTAssertFalse(actions(ReaderError.EmptyBook).offersEncoding)
    }

    func testHistoryExcerptsDistinguishNearbyOffsetsAndSkipHeading() {
        let heading = "第一章 合成\n"
        let first = "雨水打在窗上。\n"
        let second = "灯火落在纸上。"
        let start = UInt64(heading.utf8.count)
        let next = start + UInt64(first.utf8.count)
        let end = next + UInt64(second.utf8.count)
        let chunks = [TextChunk(index: 0, startUtf8: 0, endUtf8: end, text: heading + first + second)]
        let paragraphs: [ReadingParagraph] = [
            .init(startUtf8: 0, endUtf8: start, kind: .heading, continuation: false, indented: false),
            .init(startUtf8: start, endUtf8: next, kind: .body, continuation: false, indented: false),
            .init(startUtf8: next, endUtf8: end, kind: .body, continuation: false, indented: false),
        ]
        XCTAssertEqual(ReadingHistoryExcerpt.text(from: 0, chunks: chunks, paragraphs: paragraphs), first.trimmingCharacters(in: .newlines))
        XCTAssertEqual(ReadingHistoryExcerpt.text(from: next, chunks: chunks, paragraphs: paragraphs), second)
        XCTAssertNil(ReadingHistoryExcerpt.text(from: end, chunks: chunks, paragraphs: paragraphs))
    }

    // S350: 旧/非活动开书尝试不得覆盖当前 loading/error/ready 呈现，一次当前成功与旧失败顺序。
    @MainActor func testOpeningOldAttemptInactiveAndImmediateFailure() {
        var now = 0.0
        let state = ReaderOpeningState(now: { now }, schedules: false)
        let old = OpeningRequest(target: .book("old"), now: now)
        state.visibility(true, active: true)
        state.begin(old)
        let next = OpeningRequest(target: .book("new"), now: now)
        state.begin(next)
        state.settled(old.id, reason: "test")
        state.placeholderDisplayed(old.id)
        XCTAssertFalse(state.navigationSettled)
        XCTAssertFalse(state.placeholderShown)
        state.visibility(false, active: false)
        now = 2
        state.evaluate()
        XCTAssertEqual(state.phase, .blank)
        state.visibility(true, active: true)
        state.update(ready: false, terminal: true)
        XCTAssertEqual(state.phase, .titlePage)
        XCTAssertFalse(state.showsProgress)
        state.begin(OpeningRequest(target: .book("retry"), now: now), navigationSettled: true)
        XCTAssertEqual(state.phase, .blank)
        state.update(ready: true, terminal: false)
        XCTAssertEqual(state.phase, .reading)
    }

    // S409: 取消导航等 dismissal 完成后只恢复一次，晚到关闭事件不重新打开旧面板。
    @MainActor
    func testNavigationCancellationWaitsForSheetDismissalInEitherOrder() {
        for dismissFirst in [true, false] {
            let state = NavigationPresentationState()
            state.prepareInteractivePop()
            XCTAssertTrue(state.revealsNavigation)
            state.begin(hasPresentation: true)
            state.endUnstartedInteractivePop()
            XCTAssertTrue(state.revealsNavigation, "The outgoing bar stays visible until the native transition completes")
            if dismissFirst { XCTAssertTrue(state.presentationDismissed()) }
            state.finish(cancelled: true)
            XCTAssertFalse(state.revealsNavigation, "Cancellation clears the temporary reader bar")
            XCTAssertEqual(state.isSuspended, !dismissFirst)
            if !dismissFirst { XCTAssertTrue(state.presentationDismissed()) }
            XCTAssertFalse(state.isSuspended)
            XCTAssertFalse(state.presentationDismissed(), "Only the navigation dismissal is consumed")
        }
        let state = NavigationPresentationState()
        state.prepareInteractivePop()
        state.endUnstartedInteractivePop()
        XCTAssertFalse(state.revealsNavigation, "An unstarted gesture clears the temporary reader bar")
        state.begin(hasPresentation: false)
        state.finish(cancelled: true)
        XCTAssertFalse(state.isSuspended)

        let completed = NavigationPresentationState()
        completed.prepareInteractivePop()
        completed.begin(hasPresentation: true)
        completed.finish(cancelled: false)
        XCTAssertFalse(completed.revealsNavigation)
        XCTAssertTrue(completed.presentationDismissed())
        XCTAssertTrue(completed.isSuspended)
        completed.appear()
        XCTAssertFalse(
            completed.isSuspended, "Returning from a child settings page can restore its preview")

    }

    // S413: 离开/后台发送释放常亮和旋转约束意图；假 device sink，不读系统实际状态。
    @MainActor func testReaderDeviceControlsReleaseAwakeAndOrientationOnBackgroundAndExit() {
        var awake = [Bool]()
        var orientation = [ReadingOrientation?]()
        let controls = ReaderDeviceControls(
            effects: .init(awake: { awake.append($0) }, orientation: { orientation.append($0) }))
        var settings = defaultReaderSettings()
        settings.keepAwake = true
        settings.orientation = .portrait
        controls.update(settings)
        XCTAssertTrue(awake.isEmpty)
        controls.sceneActive(true)
        XCTAssertEqual(awake, [true])
        XCTAssertEqual(orientation.last!, .portrait)
        controls.sceneActive(false)
        XCTAssertEqual(awake, [true, false])
        XCTAssertNil(orientation.last!)
        controls.sceneActive(true)
        controls.stop()
        XCTAssertEqual(awake, [true, false, true, false])
        XCTAssertNil(orientation.last!)
        settings.keepAwake = false
        controls.update(settings)
        controls.sceneActive(true)
        controls.setAutomaticReading(true)
        XCTAssertEqual(awake.last, true)
        controls.setAutomaticReading(false)
        XCTAssertEqual(awake.last, false)
        settings.keepAwake = true
        controls.update(settings)
        controls.setAutomaticReading(true)
        controls.setAutomaticReading(false)
        XCTAssertEqual(awake.last, true, "Automatic pause preserves the saved keep-awake preference")
        controls.stop()
    }

    // S415: 远距临时导航返回精确原文锚点；以假 viewport/page span 断言，不要求像素或真实排版页边界。
    @MainActor func testNavigationPlacesContextKeepsVisibleHitsAndRestoresExactScrollViewport() throws {
        let settings = defaultReaderSettings()
        let size = CGSize(width: 390, height: 650)
        let saved = ReadingViewport(
            offset: 30, lineY: -4, size: size, settings: settings, typeSize: .large, pages: [])
        let restore = ReadingNavigation(restoring: saved)
        XCTAssertEqual(
            restore.restoration(size: size, settings: settings, typeSize: .large)?.offset, 30)
        XCTAssertNil(restore.restoration(size: .zero, settings: settings, typeSize: .large))
        XCTAssertEqual(
            restore.scrollTarget(
                lineY: 100, textInset: 16, target: .zero, visible: .zero, keepVisible: false), 120)
        let context = ReadingNavigation(placement: .context, bottomObstruction: 124)
        let visible = CGRect(x: 0, y: 100, width: 390, height: 300)
        XCTAssertNil(
            context.scrollTarget(
                lineY: 120, textInset: 16, target: CGRect(x: 0, y: 120, width: 20, height: 20),
                visible: visible, keepVisible: true))
        XCTAssertEqual(
            context.scrollTarget(
                lineY: 500, textInset: 16, target: CGRect(x: 0, y: 500, width: 20, height: 20),
                visible: visible, keepVisible: true), 384)
        XCTAssertEqual(
            ReadingNavigation().scrollTarget(
                lineY: 500, textInset: 16, target: .zero, visible: .zero, keepVisible: false), 500)
        let chunks = readingChunks()
        let window = ReadingWindow.preview(chunks: Array(chunks.prefix(3)))
        let leafSize = CGSize(width: 320, height: 600)
        let pages = syntheticPages(window, size: leafSize)
        let savedPage = pages[1]
        let pageRestore = ReadingViewport(
            offset: savedPage.start, lineY: 0, size: .zero, settings: settings, typeSize: .large,
            pages: pages
        )
        let again = syntheticPages(window, size: leafSize, preserving: pageRestore.pages, keeping: pageRestore.offset)
        XCTAssertEqual(
            ReadingNavigation().pageIndex(in: again, anchor: pageRestore.offset), 1,
            "temporary distant navigation must restore the source page")

        // Reuse only the whole saved spread, not its first page in the right slot.
        // Synthetic spans exercise the native adapter without a window or UI flow.
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        controller.contentGeometry = ReadingContentGeometry(size: size)
        controller.readingSurface.bounds.size = size
        controller.renderedSize = size
        controller.leafFrames = [CGRect(origin: .zero, size: leafSize), CGRect(x: 344, y: 0, width: 320, height: 600)]
        controller.settings = settings
        controller.window = window
        controller.pages = pages
        let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.pageController = pager
        let savedGroup = ReadingViewport(
            offset: pages[2].firstVisibleOffset, lineY: 0, size: size, settings: settings,
            typeSize: .large, pages: pages, pageSize: leafSize, leafCount: 2, groupStart: pages[1].start)
        pager.setViewControllers([controller.makePage(at: .body(PageIndex(0)))], direction: .forward, animated: false)
        controller.pendingNavigation = (ReadingNavigation(restoring: savedGroup), false)
        controller.applyNavigation()
        XCTAssertEqual(controller.currentLeaves.map { $0.page.start }, [pages[1].start, pages[2].start])
        XCTAssertEqual(controller.anchorLeaf?.page.start, pages[2].start, "restore the saved active right leaf")
        let restoredGroup = pager.viewControllers?.first
        controller.pendingNavigation = (ReadingNavigation(restoring: savedGroup), false)
        controller.applyNavigation()
        XCTAssertTrue(pager.viewControllers?.first === restoredGroup, "an exact spread can be reused")

        // A nearby .start jump retains the spread while a new bounded window moves
        // both leaves to earlier array indices. The next group must not skip a page.
        controller.pages = Array(pages.dropFirst())
        controller.anchor = pages[2].firstVisibleOffset
        controller.pendingNavigation = (ReadingNavigation(), true)
        controller.applyNavigation()
        XCTAssertTrue(pager.viewControllers?.first === restoredGroup)
        XCTAssertEqual(controller.currentLeaves.map(\.index), [0, 1])
        let nextGroup = try XCTUnwrap(controller.pageViewController(pager, viewControllerAfter: try XCTUnwrap(restoredGroup)))
        XCTAssertEqual(controller.renderedPage(nextGroup), .body(PageIndex(2)))
        XCTAssertEqual((nextGroup as? ReadingPageGroupController)?.leaves.first?.page.start, pages[3].start)
    }

    @MainActor func testRestoredOffsetInsideFirstPageSurvivesSplitAndExpansion() throws {
        let controller = ReadingController()
        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 951, height: 669))
        host.addSubview(controller.view)
        controller.view.frame = host.bounds
        var settings = defaultReaderSettings()
        settings.mode = .pages
        controller.contentGeometry = ReadingContentGeometry(size: host.bounds.size)
        let chunks = readingChunks()
        let offset = chunks[1].startUtf8
        var moves: [UInt64] = []
        controller.configure(
            window: .preview(chunks: chunks), settings: settings, anchor: offset, dark: false, typeSize: .large,
            compactHeaderHeight: 22, controlsVisible: false, toggleControls: {}, readingBegan: {},
            changed: { position, _ in moves.append(position) })
        for width: CGFloat in [951, 469, 951] {
            host.frame.size.width = width
            controller.view.frame = host.bounds
            controller.contentGeometry = width == 951 ? ReadingContentGeometry(size: host.bounds.size) : nil
            controller.viewDidLayoutSubviews()
            let leaf = try XCTUnwrap(controller.anchorLeaf)
            XCTAssertEqual(leaf.page.firstVisibleOffset, 0)
            controller.activateLeaf(try XCTUnwrap(leaf.view as? UITextView), userInitiated: true)
            XCTAssertEqual(controller.anchor, offset)
            XCTAssertEqual(controller.layoutAnchor, offset)
        }
        let second = try XCTUnwrap(controller.currentLeaves.dropFirst().first)
        controller.activateLeaf(try XCTUnwrap(second.view as? UITextView), userInitiated: true)
        XCTAssertEqual(controller.layoutAnchor, second.page.firstVisibleOffset)
        XCTAssertNotEqual(controller.layoutAnchor, offset)
        XCTAssertTrue(moves.isEmpty)
    }

    @MainActor func testUnobstructedPageHasNoArtificialMinimumAndToolsKeepTheViewport() throws {
        final class TestWindow: UIWindow {
            var simulated = UIEdgeInsets.zero
            override var safeAreaInsets: UIEdgeInsets { simulated }
        }
        let host = TestWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        host.traitOverrides.userInterfaceIdiom = .phone
        host.traitOverrides.horizontalSizeClass = .compact
        let reader = ReadingController()
        host.addSubview(reader.view)
        reader.view.frame = host.bounds
        let source = ReadingWindow.preview(chunks: readingChunks())
        var settings = defaultReaderSettings()
        settings.mode = .pages
        settings.showReadingInfo = false
        func layout(tools: Bool = false) {
            reader.configure(
                window: source, settings: settings, anchor: 0, dark: false, typeSize: .large, compactHeaderHeight: 22,
                controlsVisible: tools, toggleControls: {}, readingBegan: {}, changed: { _, _ in XCTFail("Layout changed saved progress") })
            reader.viewDidLayoutSubviews()
        }
        layout()
        XCTAssertEqual(reader.readingSurface.frame, host.bounds)
        XCTAssertEqual(reader.textInsets.top, 12)
        XCTAssertEqual(reader.textInsets.bottom, 12)
        settings.portraitMargins = PageMarginOverrides(withInfo: 0, withoutInfo: 0, bottom: 0)
        settings.largeMargins = settings.portraitMargins
        layout()
        XCTAssertEqual(reader.textInsets.top, 0)
        XCTAssertEqual(reader.textInsets.bottom, 0)
        let starts = reader.pages.map(\.start)
        host.simulated.top = 20
        host.simulated.bottom = 34
        layout(tools: true)
        XCTAssertEqual(reader.readingSurface.frame, host.bounds)
        XCTAssertEqual(reader.pages.map(\.start), starts)
        host.simulated.bottom = 0
        layout()
        XCTAssertEqual(reader.readingSurface.frame, host.bounds)
        host.simulated.top = 0
        settings.showReadingInfo = true
        layout()
        XCTAssertEqual(reader.readingSurface.frame.minY, 22)
        XCTAssertEqual(reader.textInsets.top, 0)
        host.frame.size = CGSize(width: 390, height: 844)
        reader.view.frame = host.bounds
        host.simulated = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)
        layout()
        XCTAssertEqual(reader.readingSurface.frame.minY, 69)
        XCTAssertEqual(reader.readingSurface.frame.maxY, 844)
        settings.showReadingInfo = false
        layout()
        XCTAssertEqual(reader.readingSurface.frame, host.bounds)
        XCTAssertEqual(reader.textInsets.top, 0)
        XCTAssertEqual(reader.textInsets.bottom, 0)
        settings = reader.pageDefaults.resetting(settings)
        layout()
        XCTAssertEqual(reader.textInsets.top, 48)
        XCTAssertEqual(reader.textInsets.bottom, 20)
        host.simulated.top = 72
        layout(tools: true)
        XCTAssertEqual(reader.textInsets.top, 48)
        XCTAssertEqual(reader.readingSurface.frame, host.bounds)
    }

    @MainActor func testCustomMarginsKeepReadingAnchorAcrossNarrowAndWideWindows() throws {
        let controller = ReadingController()
        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 386, height: 570))
        host.traitOverrides.userInterfaceIdiom = .pad
        host.addSubview(controller.view)
        controller.view.frame = host.bounds
        let chunks = readingChunks()
        let offset = chunks[3].startUtf8
        var settings = defaultReaderSettings()
        settings.mode = .pages
        settings.showReadingInfo = false
        settings.fontSize = 28
        settings.largeMargins = PageMarginOverrides(withInfo: nil, withoutInfo: 26, bottom: 18)
        settings.portraitMargins = PageMarginOverrides(withInfo: nil, withoutInfo: 0, bottom: 0)
        settings.landscapeMargins = PageMarginOverrides(withInfo: nil, withoutInfo: 96, bottom: 48)
        var moves: [UInt64] = []
        controller.configure(
            window: .preview(chunks: chunks), settings: settings, anchor: offset, dark: false, typeSize: .large,
            compactHeaderHeight: 22, controlsVisible: false, toggleControls: {}, readingBegan: {},
            changed: { position, _ in moves.append(position) })
        // The intermediate landscape window is still too narrow for two readable columns.
        for (width, count) in [(386.0, 1), (633, 1), (1120, 2), (633, 1), (387, 1)] {
            host.frame.size.width = width
            controller.view.frame = host.bounds
            controller.contentGeometry = ReadingContentGeometry(size: host.bounds.size)
            controller.viewDidLayoutSubviews()
            XCTAssertEqual(controller.currentLeaves.count, count)
            XCTAssertEqual(controller.textInsets.top, 26)
            XCTAssertEqual(controller.textInsets.bottom, 18)
            let leaf = try XCTUnwrap(controller.anchorLeaf)
            XCTAssertTrue((leaf.page.start..<leaf.page.end).contains(offset))
            let view = try XCTUnwrap(leaf.view as? UITextView)
            XCTAssertEqual(view.textContainerInset.top, 26)
            XCTAssertEqual(view.textContainerInset.bottom, 18)
            XCTAssertEqual(controller.anchor, offset)
            XCTAssertEqual(controller.layoutAnchor, offset)
        }
        XCTAssertTrue(moves.isEmpty)
    }

    @MainActor func testBodyTapTakesPriorityOnlyOverTextMultiTapWhenReading() throws {
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        let taps = try XCTUnwrap(controller.readingSurface.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer })
        XCTAssertEqual(taps.map(\.numberOfTapsRequired), [1])
        let single = try XCTUnwrap(taps.first)
        let text = ScrollReadingTextView()
        controller.scrollText = text
        let other = UITapGestureRecognizer()
        text.addGestureRecognizer(other)
        XCTAssertFalse(controller.gestureRecognizer(single, shouldBeRequiredToFailBy: other))
        XCTAssertTrue(controller.gestureRecognizer(single, shouldRecognizeSimultaneouslyWith: other))
        other.numberOfTapsRequired = 2
        XCTAssertFalse(controller.gestureRecognizer(single, shouldRequireFailureOf: other))
        XCTAssertTrue(controller.gestureRecognizer(single, shouldBeRequiredToFailBy: other))
        XCTAssertFalse(controller.gestureRecognizer(single, shouldRecognizeSimultaneouslyWith: other))
        XCTAssertFalse(controller.gestureRecognizer(controller.unanimatedPagePan, shouldBeRequiredToFailBy: other))
        XCTAssertTrue(controller.gestureRecognizer(single, shouldRequireFailureOf: UILongPressGestureRecognizer()))

        controller.pageEditMenuVisible = true
        XCTAssertFalse(controller.gestureRecognizer(single, shouldBeRequiredToFailBy: other))
        controller.pageEditMenuVisible = false
        text.text = "AB"
        text.selectedRange = NSRange(location: 0, length: 1)
        XCTAssertFalse(controller.gestureRecognizer(single, shouldBeRequiredToFailBy: other))
        XCTAssertFalse(controller.acceptsBodyGesture(single, on: text))
        text.selectedRange = NSRange(location: 0, length: 0)
        XCTAssertTrue(controller.gestureRecognizer(single, shouldBeRequiredToFailBy: other))
        controller.view.addGestureRecognizer(other)
        XCTAssertFalse(controller.gestureRecognizer(single, shouldBeRequiredToFailBy: other))
    }

    @MainActor func testOnlyProgrammaticCurlAdmitsCompetingTapsDuringTransition() throws {
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        let surface = controller.readingSurface
        let tap = try XCTUnwrap(surface.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
        controller.isCoverVisible = true
        controller.pageTransitioning = true
        controller.installedPageTurnEffect = .curl
        XCTAssertFalse(controller.acceptsBodyGesture(tap, on: surface))
        controller.programmaticPageTransition = true
        XCTAssertFalse(controller.acceptsBodyGesture(controller.unanimatedPagePan, on: surface))
        XCTAssertTrue(controller.acceptsBodyGesture(tap, on: surface))
        XCTAssertFalse(controller.acceptsBodyGesture(tap, on: UIButton()))
        for effect in [PageTurnEffect.slide, .none] {
            controller.installedPageTurnEffect = effect
            XCTAssertFalse(controller.acceptsBodyGesture(tap, on: surface))
        }
    }

    @MainActor func testCurlTapOnlyActsAfterLandingInTheSameLayoutAndNavigation() throws {
        let controller = ReadingController()
        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        host.addSubview(controller.view)
        controller.view.frame = host.bounds
        var settings = defaultReaderSettings()
        settings.mode = .pages
        settings.pageTurnEffect = .curl
        let window = ReadingWindow.preview(chunks: readingChunks())
        var actions = 0
        func configure(_ revision: Int) {
            controller.configure(
                window: window, settings: settings, anchor: 0, dark: false, typeSize: .large, navigationRevision: revision,
                compactHeaderHeight: 22, controlsVisible: true, toggleControls: { actions += 1 },
                readingBegan: {}, changed: { _, _ in })
            controller.viewDidLayoutSubviews()
        }
        configure(0)
        let taps = controller.readingSurface.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }
        let tap = try XCTUnwrap(taps?.first { $0.numberOfTapsRequired == 1 })
        func beginTap() {
            controller.pageTransitioning = true
            controller.programmaticPageTransition = true
            XCTAssertTrue(controller.acceptsBodyGesture(tap, on: controller.activeTextView))
        }
        beginTap()
        controller.tappedBody(tap)
        XCTAssertEqual(actions, 0)
        beginTap()
        controller.pageTransitioning = false
        controller.programmaticPageTransition = false
        controller.tappedBody(tap)
        XCTAssertEqual(actions, 1)
        beginTap()
        controller.pageTransitioning = false
        controller.programmaticPageTransition = false
        controller.pageEditMenuVisible = true
        controller.tappedBody(tap)
        XCTAssertEqual(actions, 1)
        controller.pageEditMenuVisible = false
        beginTap()
        configure(1)
        XCTAssertFalse(controller.pageTransitioning)
        controller.tappedBody(tap)
        XCTAssertEqual(actions, 1)
        beginTap()
        host.frame.size = CGSize(width: 874, height: 402)
        controller.view.frame = host.bounds
        controller.viewDidLayoutSubviews()
        XCTAssertFalse(controller.pageTransitioning)
        controller.tappedBody(tap)
        XCTAssertEqual(actions, 1)
        XCTAssertTrue(controller.acceptsBodyGesture(tap, on: controller.activeTextView))
        controller.tappedBody(tap)
        XCTAssertEqual(actions, 2)
    }

    @MainActor func testSingleCurlKeepsTextInsetsAndUsesItsOwnBack() throws {
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        let canvas = CGRect(x: 0, y: 0, width: 400, height: 800)
        let body = CGRect(x: 8, y: 82, width: 384, height: 684)
        controller.view.frame = canvas
        controller.readingSurface.frame = body
        controller.leafFrames = [controller.readingSurface.bounds]
        var settings = defaultReaderSettings()
        settings.mode = .pages
        settings.pageTurnEffect = .curl
        controller.settings = settings
        controller.pages = syntheticPages(ReadingWindow.preview(chunks: readingChunks()))
        controller.installPager(for: .body(PageIndex(0)))

        let pager = try XCTUnwrap(controller.pageController)
        XCTAssertTrue(pager.isDoubleSided)
        XCTAssertEqual(pager.view.frame, canvas.offsetBy(dx: -body.minX, dy: -body.minY))
        let front = try XCTUnwrap(pager.viewControllers?.first as? CurlFaceController)
        XCTAssertEqual(front.leaf?.view.frame, body)
        let back = try XCTUnwrap(controller.pageViewController(pager, viewControllerAfter: front) as? CurlBackController)
        XCTAssertEqual(back.sourceStart, controller.pages[0].start)
        XCTAssertTrue(back.view.accessibilityElementsHidden)
        XCTAssertFalse(back.view.isUserInteractionEnabled)
        let next = try XCTUnwrap(controller.pageViewController(pager, viewControllerAfter: back) as? CurlFaceController)
        XCTAssertEqual(next.leaf?.index, 1)
        let reverseBack = try XCTUnwrap(controller.pageViewController(pager, viewControllerBefore: next) as? CurlBackController)
        let previous = try XCTUnwrap(controller.pageViewController(pager, viewControllerBefore: reverseBack) as? CurlFaceController)
        XCTAssertEqual(previous.leaf?.index, 0)
    }

    @MainActor func testCurlSpreadRetainsLeafOrderAndEffectSwitchRetainsActiveLeaf() throws {
        let controller = ReadingController()
        controller.loadViewIfNeeded()
        let size = CGSize(width: 664, height: 600)
        controller.readingSurface.frame = CGRect(origin: .zero, size: size)
        controller.leafFrames = [CGRect(x: 0, y: 0, width: 320, height: 600), CGRect(x: 344, y: 0, width: 320, height: 600)]
        var settings = defaultReaderSettings()
        settings.mode = .pages
        settings.pageTurnEffect = .curl
        controller.settings = settings
        controller.pages = syntheticPages(ReadingWindow.preview(chunks: readingChunks()))
        controller.installPager(for: .body(PageIndex(0)))

        let pager = try XCTUnwrap(controller.pageController)
        XCTAssertEqual(pager.transitionStyle, .pageCurl)
        XCTAssertEqual(pager.spineLocation, .mid)
        XCTAssertTrue(pager.isDoubleSided)
        XCTAssertEqual(controller.currentLeaves.map(\.index), [0, 1])
        let firstSpread = try XCTUnwrap(pager.viewControllers)
        let third = try XCTUnwrap(controller.pageViewController(pager, viewControllerAfter: firstSpread[1]) as? CurlFaceController)
        XCTAssertEqual(third.leaf?.index, 2)
        XCTAssertTrue(third.view.accessibilityElementsHidden)
        let fourth = try XCTUnwrap(controller.pageViewController(pager, viewControllerAfter: third) as? CurlFaceController)
        XCTAssertEqual(fourth.leaf?.index, 3)
        let second = try XCTUnwrap(controller.pageViewController(pager, viewControllerBefore: third) as? CurlFaceController)
        XCTAssertEqual(second.leaf?.index, 1)
        let first = try XCTUnwrap(controller.pageViewController(pager, viewControllerBefore: second) as? CurlFaceController)
        XCTAssertEqual(first.leaf?.index, 0)

        let anchor = try XCTUnwrap(controller.currentLeaves.last)
        controller.activateLeaf(try XCTUnwrap(anchor.view as? UITextView))
        controller.reduceMotion = true
        controller.synchronizePageTurnEffect()
        XCTAssertEqual(controller.installedPageTurnEffect, .none)
        XCTAssertEqual(controller.currentLeaves.map(\.index), [0, 1])
        XCTAssertEqual(controller.anchorLeaf?.index, 1)
        XCTAssertEqual(controller.settings?.pageTurnEffect, .curl)

        func usePageAction(_ name: String) throws {
            let action = try XCTUnwrap(controller.anchorLeaf?.view.accessibilityCustomActions?.first { $0.name == name })
            let handler = try XCTUnwrap(action.actionHandler)
            XCTAssertTrue(handler(action))
        }
        try usePageAction(ReadingController.pageActionNames[1])
        XCTAssertEqual(controller.currentLeaves.map(\.index), [2, 3])
        XCTAssertEqual(controller.anchor, controller.pages[2].firstVisibleOffset)
        try usePageAction(ReadingController.pageActionNames[0])
        XCTAssertEqual(controller.currentLeaves.map(\.index), [0, 1])
        XCTAssertEqual(controller.anchor, controller.pages[0].firstVisibleOffset)
    }
}
