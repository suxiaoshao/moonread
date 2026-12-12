import AVFoundation
import MoonreadCoreBindings
import MoonreadDataTypes
import Synchronization
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadReader

@MainActor final class ListeningTests: ReaderIntegrationFixture {

    func testPreviousSentenceUsesSourceBeforeAnUnheardMidSentenceStart() async throws {
        let (root, service, core, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let firstHeading = "第一章 合成\n"
        let first = firstHeading + String(repeating: "甲", count: 650) + "。\n"
        let separator = String(repeating: " \n", count: 40_000)
        let second = "第二章 合成\n这是当前句的后半。\n"
        let file = root.appendingPathComponent("listening-skip.txt")
        try (first + separator + second).write(to: file, atomically: true, encoding: .utf8)
        let book = try importBookFixture(core, filePath: file.path, title: "Synthetic")
        let lease = try await service.reader.openReading(book.id, diagnostic: nil)
        defer { Task { await service.reader.releaseReading(lease.id) } }
        let provider = ListeningTextProvider(service: service.reader)
        let middle = UInt64((first + separator + "第二章 合成\n这是").utf8.count)
        let reading = try await provider.next(bookID: lease.id, offset: middle, start: .exact, indent: .smart)
        let spoken = try XCTUnwrap(reading.segment)
        let heading = try await provider.adjacent(.backward, to: spoken, bookID: lease.id, indent: .smart)
        let headingUnit = try XCTUnwrap(heading.segment)
        XCTAssertEqual(headingUnit.start, UInt64((first + separator).utf8.count))
        let previous = try await provider.adjacent(.backward, to: headingUnit, bookID: lease.id, indent: .smart)
        let previousUnit = try XCTUnwrap(previous.segment)
        XCTAssertEqual(previousUnit.start, UInt64(firstHeading.utf8.count + 500 * "甲".utf8.count))
        let firstPart = try await provider.adjacent(.backward, to: previousUnit, bookID: lease.id, indent: .smart)
        XCTAssertEqual(firstPart.segment?.start, UInt64(firstHeading.utf8.count))
    }

    func testSelectionStartsAtSourceSentenceAndKeepsTheExistingDeadline() async throws {
        let (root, service, core, _, _, _, suite) = try singleBookFixture()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let heading = "第一章 合成\n"
        let first = "　　第一句结束。"
        let second = "第二句带有😀和原文。"
        let long = String(repeating: "长句😀", count: 14_000) + "。"
        let text = heading + first + second + long + "\n"
        let file = root.appendingPathComponent("listening-selection.txt")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let book = try importBookFixture(core, filePath: file.path, title: "Synthetic")
        let audio = FakeListeningAudio()
        let reader = ReaderSession(
            service: service,
            makeListening: { owner in
                owner.makeListeningSession(defaults: defaults, voiceAvailable: { _ in true }, audio: { audio })
            })
        // The preference is set in an earlier listening session on this device.
        reader.makeListeningSession(defaults: defaults, voiceAvailable: { _ in true }).setTimer(15)
        await reader.open(.book(book.id))
        await awaitState { reader.window != nil }
        reader.coverVisibilityChanged(false)

        let firstStart = UInt64((heading + first).utf8.count)
        let initial = expectation(description: "first selection queued")
        initial.expectedFulfillmentCount = 2
        audio.enqueued = { initial.fulfill() }
        reader.toolsSession.send(.startListening(fromSelection: firstStart + UInt64("第二句带有".utf8.count)))
        await fulfillment(of: [initial], timeout: 3)
        let player = try XCTUnwrap(reader.activeListening)
        let firstItem = try XCTUnwrap(audio.items.first)
        XCTAssertEqual(firstItem.text, second)
        audio.event?(.began(firstItem.id))
        XCTAssertEqual(player.safeOffset, firstStart)
        XCTAssertEqual(player.timerMinutes, 15)
        let deadline = try XCTUnwrap(player.timerDeadline)

        let longStart = firstStart + UInt64(second.utf8.count)
        let restarted = expectation(description: "long sentence queued from its beginning")
        restarted.expectedFulfillmentCount = 2
        audio.enqueued = { restarted.fulfill() }
        player.userNavigated()
        reader.toolsSession.send(.selectionChanged)
        XCTAssertEqual(player.phase, .paused)
        // The selection is after the first bounded speech unit and across
        // chunks in the same source paragraph.
        let selected = longStart + UInt64(String(repeating: "长句😀", count: 12_000).utf8.count)
        reader.toolsSession.send(.startListening(fromSelection: selected))
        await fulfillment(of: [restarted], timeout: 3)
        let newItem = try XCTUnwrap(audio.items.first)
        XCTAssertLessThanOrEqual(newItem.text.utf16.count, 500)
        XCTAssertTrue(long.hasPrefix(newItem.text))
        XCTAssertEqual(player.following, .following)
        XCTAssertEqual(player.timerDeadline, deadline)
        audio.event?(.began(newItem.id))
        audio.event?(.range(firstItem.id, NSRange(location: 0, length: 1)))
        XCTAssertEqual(player.safeOffset, longStart)
        reader.stopListening()
        await reader.flush()
        let saved = try await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(saved, longStart)
        await reader.leave().value
    }

    func testReaderCheckpointsKeepAudioAnchorAcrossBrowsingWindowsAndStop() async throws {
        let (root, service, core, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let paragraph = "原创正文，春风照亮前路，夜色温柔。\n"
        let text = "第一章 合成\n" + String(repeating: paragraph, count: 8000)
        let file = root.appendingPathComponent("listening.txt")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let book = try importBookFixture(core, filePath: file.path, title: "Synthetic")
        let audio = FakeListeningAudio(), queued = expectation(description: "bounded units prepared")
        queued.expectedFulfillmentCount = 2
        audio.enqueued = { queued.fulfill() }
        let reader = ReaderSession(
            service: service,
            makeListening: { owner in
                owner.makeListeningSession(defaults: defaults, voiceAvailable: { _ in true }, audio: { audio })
            })
        await reader.open(.book(book.id))
        await awaitState { reader.window != nil }
        reader.coverVisibilityChanged(false)
        let listening = reader.selectListening()
        listening.start()
        await fulfillment(of: [queued], timeout: 3)
        let first = try XCTUnwrap(audio.items.first)
        audio.event?(.began(first.id))
        audio.event?(.range(first.id, NSRange(location: 1, length: 1)))
        let spoken = try XCTUnwrap(listening.safeOffset)
        let far = book.byteCount - UInt64(paragraph.utf8.count * 2)
        reader.beganReadingInteraction()
        reader.window = ReadingWindow(frame: try await service.reader.frame(book.id, offset: far))
        reader.moved(to: far, settled: true, userInitiated: false)
        listening.tick(uptime: 100)
        await reader.flush()
        XCTAssertTrue(listening.running)
        XCTAssertEqual(listening.following, .detached)
        XCTAssertEqual(reader.anchor, far, "Checkpoint cannot pull a browsed viewport back")
        let saved = try await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(saved, spoken, "Browse reports never replace the audio position")
        let ids = audio.items.map(\.id)
        let returned = await reader.returnToListening()
        XCTAssertTrue(returned)
        await reader.listeningWindowTask?.value
        XCTAssertEqual(audio.items.map(\.id), ids, "Returning reloads only the reading frame, never speech")
        XCTAssertTrue(try XCTUnwrap(reader.window).start <= spoken && spoken < reader.window!.end)

        let opening = try XCTUnwrap(reader.opening.request?.id)
        let nativeRoot = ListeningTestModal(), controller = ReadingController()
        nativeRoot.addChild(controller)
        reader.viewportAccess.controller = controller
        let tool = ListeningTestModal(), preview = ListeningTestModal()
        let owner = reader.toolsSession
        let registry = owner.host.nativeLayers
        registry.register(tool, origin: .readerTool(opening: opening, visit: nil))
        registry.register(preview, origin: .readerTool(opening: opening, visit: nil))
        nativeRoot.modal = tool
        tool.modal = preview
        owner.sampleNativePresentation()
        listening.tick(uptime: 115)
        XCTAssertTrue(listening.running, "Owned reader tools and their previews must survive a tick")
        XCTAssertEqual(reader.viewportAccess.nativeListeningFacts(registry: registry, opening: UUID(), requestingDock: false), .external)
        preview.modal = UIViewController()
        owner.sampleNativePresentation()
        listening.tick(uptime: 120)
        XCTAssertEqual(listening.phase, .paused, "An unknown native child still blocks")
        preview.modal = nil
        owner.sampleNativePresentation()
        XCTAssertEqual(listening.phase, .paused, "Closing a native task never starts speech")

        reader.stopListening()
        await reader.navigationTask?.value
        XCTAssertEqual(reader.anchor, spoken)
        reader.moved(to: far, settled: true, userInitiated: false)
        XCTAssertEqual(reader.anchor, spoken, "A late pre-stop viewport cannot undo the final reveal")
        await reader.flush()
        let stopped = try await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(stopped, spoken)
        audio.event?(.range(first.id, NSRange(location: 0, length: 1)))
        await reader.leave().value
        let afterExit = try await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(afterExit, spoken)
    }

    func testListeningJumpHandoffReturnsPausedOrAdoptsAndStarts() async throws {
        let (root, service, _, _, book, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let audio = FakeListeningAudio()
        let reader = ReaderSession(
            service: service,
            makeListening: { owner in owner.makeListeningSession(defaults: defaults, voiceAvailable: { _ in true }, audio: { audio }) })
        await reader.open(.book(book.id))
        await awaitState { reader.window != nil }
        reader.coverVisibilityChanged(false)
        let tool = reader.toolsSession
        tool.send(.openListening)
        tool.send(.timer(15))
        tool.send(.startListening())
        await awaitState { !audio.items.isEmpty }
        let player = try XCTUnwrap(reader.activeListening)
        audio.event?(.began(try XCTUnwrap(audio.items.first).id))
        let spoken = try XCTUnwrap(player.safeOffset)
        let deadline = try XCTUnwrap(player.timerDeadline)
        let target = UInt64("第一章 合成甲\n春风吹过合成的书页。\n".utf8.count)

        reader.browse(to: target)
        await awaitState { tool.render.compact == .browse }
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.safeOffset, spoken)
        tool.send(.returnToPreview)
        await awaitState { tool.render.compact == .listening && reader.browseOrigin == nil }
        XCTAssertEqual(reader.anchor, spoken)
        XCTAssertEqual(player.phase, .paused)

        reader.browse(to: target)
        await awaitState { tool.render.compact == .browse }
        tool.send(.continueHere)
        await awaitState { tool.render.compact == .listening && player.running }
        XCTAssertNil(reader.browseOrigin)
        XCTAssertEqual(player.safeOffset, target)
        XCTAssertEqual(player.timerDeadline, deadline)
        let adopted = try await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(adopted, target)
        await reader.leave().value
    }

    func testContinueReadingAfterListeningBrowseSavesManualPositionAcrossReopen() async throws {
        let (root, service, _, _, book, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let target = UInt64("第一章 合成甲\n春风吹过合成的书页。\n".utf8.count)
        let manual = book.byteCount - UInt64("。\n".utf8.count)
        // Chapter jumps and search results share browse(); only search adds a focus range.
        for searchResult in [false, true] {
            let audio = FakeListeningAudio()
            let queued = expectation(description: "speech prepared before browsing")
            audio.enqueued = { if audio.items.count == 1 { queued.fulfill() } }
            let reader = ReaderSession(
                service: service,
                makeListening: { owner in
                    owner.makeListeningSession(defaults: defaults, voiceAvailable: { _ in true }, audio: { audio })
                })
            await reader.open(.book(book.id))
            await awaitState { reader.window != nil }
            reader.coverVisibilityChanged(false)
            reader.moved(to: 0, settled: true)
            await reader.flush()
            let listening = reader.selectListening()
            listening.start()
            await fulfillment(of: [queued], timeout: 3)
            let first = try XCTUnwrap(audio.items.first)
            audio.event?(.began(first.id))
            audio.event?(.range(first.id, NSRange(location: 1, length: 1)))
            let spoken = try XCTUnwrap(listening.safeOffset)

            reader.browse(to: target, end: searchResult ? target + 3 : nil)
            await reader.navigationTask?.value
            XCTAssertEqual(listening.phase, .paused)
            XCTAssertTrue(listening.ownsPosition, "Unconfirmed browsing retains the audio anchor")
            XCTAssertEqual(reader.anchor, target)
            if searchResult {
                audio.enqueued = nil
                listening.start()
                XCTAssertTrue(listening.running)
                XCTAssertEqual(listening.safeOffset, spoken, "Resume speaks from the audio anchor")
                XCTAssertEqual(listening.following, .detached)
                XCTAssertNotNil(reader.browseOrigin, "Resume preserves the selected reading position")
                XCTAssertEqual(reader.anchor, target)
            }
            await reader.continueReading()
            XCTAssertFalse(listening.ownsPosition, "Explicit continuation hands position back to manual reading")
            XCTAssertNil(reader.browseOrigin)
            XCTAssertNil(reader.focusRange)
            XCTAssertEqual(reader.anchor, target)
            let continued = try await service.reader.snapshot(book.id).book.positionUtf8
            XCTAssertEqual(continued, target, "Continue must immediately save the selected location")

            reader.moved(to: manual, settled: true)
            await reader.saveTask?.value
            // Neither a late speech event nor leaving may restore the old audio anchor.
            audio.event?(.range(first.id, NSRange(location: 0, length: 1)))
            listening.tick(uptime: 100)
            let saved = try await service.reader.snapshot(book.id).book.positionUtf8
            XCTAssertEqual(saved, manual)
            XCTAssertNotEqual(saved, spoken)
            await reader.leave().value
            let reopened = ReaderSession(service: service)
            await reopened.open(.book(book.id))
            await awaitState { reopened.window != nil }
            XCTAssertEqual(reopened.anchor, manual)
            await reopened.leave().value
        }
    }

    func testAcceptSyncedContinuationDuringListeningKeepsLaterManualPositionAcrossReopen() async throws {
        let (root, service, _, _, book, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let settingsWriting = expectation(description: "settings write holds the old audio flush")
        let gate = SourceReadinessGate(entered: settingsWriting)
        let settingsStore = ReaderSettingsStore(service: service, persist: { _ in await gate.wait() })
        let audio = FakeListeningAudio()
        let queued = expectation(description: "first speech segment ready")
        audio.enqueued = { if audio.items.count == 1 { queued.fulfill() } }
        let reader = ReaderSession(
            service: service, settingsStore: settingsStore,
            makeListening: { owner in
                owner.makeListeningSession(defaults: defaults, voiceAvailable: { _ in true }, audio: { audio })
            })
        await reader.open(.book(book.id))
        await awaitState { reader.window != nil }
        reader.coverVisibilityChanged(false)
        let listening = reader.selectListening()
        listening.start()
        await fulfillment(of: [queued], timeout: 3)
        let first = try XCTUnwrap(audio.items.first)
        audio.event?(.began(first.id))
        audio.event?(.range(first.id, NSRange(location: 1, length: 1)))
        let spoken = try XCTUnwrap(listening.safeOffset)
        XCTAssertTrue(listening.ownsPosition)

        let target = UInt64("第一章 合成甲\n春风吹过合成的书页。\n".utf8.count)
        let frame = try await service.reader.frame(book.id, offset: target)
        let accepted = frame.projectionAnchor ?? target
        let manual = book.byteCount - UInt64("。\n".utf8.count)
        reader.presentContinuation(
            .init(
                contentSHA: try XCTUnwrap(reader.book?.fixtureSHA256),
                token: "synthetic-continuation", configuration: await service.userCloudConfigurationRevision,
                location: .init(offsetUtf8: target, percentage: 50, chapter: nil)))

        var settings = try XCTUnwrap(reader.settings)
        settings.autoReadingSpeed = settings.autoReadingSpeed == 10 ? 11 : 10
        settingsStore.update(settings)
        await fulfillment(of: [settingsWriting], timeout: 2)
        let flushStarted = expectation(description: "flush captured the audio position before acceptance")
        let staleFlush = Task {
            flushStarted.fulfill()
            await reader.flush()
        }
        await fulfillment(of: [flushStarted], timeout: 2)

        await reader.acceptSyncedContinuation()
        XCTAssertFalse(listening.ownsPosition)
        XCTAssertEqual(listening.phase, .idle)
        XCTAssertNil(reader.continuation)
        XCTAssertEqual(reader.anchor, accepted)
        let adopted = try? await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(adopted, accepted)

        reader.moved(to: manual, settled: true)
        await reader.saveTask?.value
        audio.event?(.range(first.id, NSRange(location: 0, length: 1)))
        await gate.release()
        await staleFlush.value
        let afterFlush = try await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(afterFlush, manual)
        XCTAssertNotEqual(afterFlush, spoken)

        await reader.leave().value
        let reopened = ReaderSession(service: service)
        await reopened.open(.book(book.id))
        await awaitState { reopened.window != nil }
        XCTAssertEqual(reopened.anchor, manual)
        await reopened.leave().value
    }

    func testNativeFollowUsesVisiblePagesAndPaintOnlyRanges() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = ReadingController()
        if UIDevice.current.userInterfaceIdiom == .pad {
            window.frame.size.height = min(window.bounds.height, window.bounds.width * 0.68)
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        var text = "", starts: [UInt64] = []
        for index in 0..<160 {
            starts.append(UInt64(text.utf8.count))
            text += "原创第\(index)段，春风轻拂，星光照亮书页。 Original words 😀 continue here.\n"
        }
        let source = ReadingWindow.preview(
            chunks: [.init(index: 0, startUtf8: 0, endUtf8: UInt64(text.utf8.count), text: text)], trailing: .end)
        for dark in [false, true] {
            for mode in [ReadingMode.scroll, .pages] {
                var settings = defaultReaderSettings()
                settings.mode = mode
                controller.contentGeometry =
                    UIDevice.current.userInterfaceIdiom == .pad ? ReadingContentGeometry(size: controller.view.bounds.size) : nil
                controller.configure(
                    window: source, settings: settings, anchor: 0, dark: dark, typeSize: .large,
                    compactHeaderHeight: 0, controlsVisible: false, toggleControls: {}, readingBegan: {}, changed: { _, _ in })
                controller.guideHeight = 90
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                if let scroll = controller.scrollText {
                    let before = scroll.textStorage.string
                    let unit = SourceSpan(startUtf8: starts[80], endUtf8: starts[80] + 3)
                    controller.updateListening(
                        cursor: ListeningCursor(sentence: SourceSpan(startUtf8: starts[80], endUtf8: starts[81]), unit: unit),
                        following: true)
                    XCTAssertGreaterThan(scroll.contentOffset.y, 0)
                    let y = scroll.contentOffset.y
                    controller.updateListening(
                        cursor: ListeningCursor(
                            sentence: SourceSpan(startUtf8: starts[80], endUtf8: starts[81]),
                            unit: SourceSpan(startUtf8: starts[80] + 3, endUtf8: starts[80] + 6)), following: true)
                    XCTAssertEqual(scroll.contentOffset.y, y, "A visible word does not repeatedly scroll")
                    let layout = try XCTUnwrap(scroll.layoutManager as? ReadingLayoutManager)
                    XCTAssertNotNil(layout.listeningDecoration)
                    XCTAssertEqual(scroll.textStorage.string, before)
                    controller.updateListening(cursor: nil, following: false)
                    XCTAssertNil(layout.listeningDecoration)
                } else {
                    let leaves = controller.currentLeaves
                    if UIDevice.current.userInterfaceIdiom == .pad { XCTAssertEqual(leaves.count, 2) }
                    let right = try XCTUnwrap(leaves.last)
                    let positions = leaves.map { $0.page.start }, pageCount = controller.pages.count
                    let offset = right.page.firstVisibleOffset
                    controller.updateListening(
                        cursor: ListeningCursor(
                            sentence: SourceSpan(startUtf8: right.page.start, endUtf8: right.page.end),
                            unit: SourceSpan(startUtf8: offset, endUtf8: offset + 3)), following: true)
                    XCTAssertEqual(controller.currentLeaves.map { $0.page.start }, positions, "The right visible leaf stays in this spread")
                    let nextIndex = try XCTUnwrap(leaves.map(\.index).max()) + 1
                    XCTAssertLessThan(nextIndex, controller.pages.count)
                    let next = controller.pages[nextIndex]
                    controller.updateListening(
                        cursor: ListeningCursor(
                            sentence: SourceSpan(startUtf8: next.start, endUtf8: next.end),
                            unit: SourceSpan(startUtf8: next.firstVisibleOffset, endUtf8: next.firstVisibleOffset + 3)), following: true)
                    XCTAssertTrue(
                        controller.currentLeaves.contains { $0.page.start == next.start }, "Crossing the visible group advances once")
                    XCTAssertEqual(controller.pages.count, pageCount, "Following changes the visible group without repagination")
                }
                let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
                    controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "listening-\(mode)-\(dark ? "dark" : "light")"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

}
