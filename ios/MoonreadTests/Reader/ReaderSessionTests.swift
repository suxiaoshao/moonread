import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadReader

final class ReaderSessionReaderIntegrationTests: ReaderIntegrationFixture {
    @MainActor func testChapterReflowNeverSavesThePageStartOverTheReadingPosition() async throws {
        let (root, service, _, rows, book, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let offset = book.byteCount - UInt64("正文。\n".utf8.count)
        try await service.reader.savePosition(bookID: book.id, offset: offset)
        let token = try XCTUnwrap(rows.positionToken(book.fixtureSHA256))
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        await awaitState { session.window != nil }
        let window = try XCTUnwrap(session.window)
        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 690))
        let reader = ReadingController()
        host.addSubview(reader.view)
        reader.view.frame = host.bounds
        var settings = ReaderSettings(mode: .pages, fontSize: 20, lineSpacing: 8)
        settings.pageTurnEffect = .none
        var moves: [UInt64] = []
        func render(_ session: ReaderSession) {
            reader.configure(
                window: window, settings: settings, anchor: session.anchor, dark: false, typeSize: .large, compactHeaderHeight: 22,
                controlsVisible: false, toggleControls: {}, readingBegan: {},
                changed: { point, settled in
                    moves.append(point)
                    session.moved(to: point, settled: settled)
                })
            reader.viewDidLayoutSubviews()
        }
        render(session)
        let last = try XCTUnwrap(reader.anchorLeaf?.page)
        XCTAssertGreaterThan(last.start, 0)
        XCTAssertLessThan(last.start, offset)
        settings.fontSize = 26
        render(session)
        XCTAssertEqual(reader.captureViewport()?.offset, offset)
        await session.leave().value
        XCTAssertTrue(moves.isEmpty)
        XCTAssertEqual(try rows.positionToken(book.fixtureSHA256), token)

        let active = ReaderSession(service: service)
        await active.open(.book(book.id))
        await awaitState { active.window != nil }
        XCTAssertEqual(active.anchor, offset)
        render(active)
        reader.movePage(-1)
        await awaitState { moves.count == 1 }
        reader.movePage(1)
        await awaitState { moves.count == 2 }
        XCTAssertEqual(moves, [0, last.start])
        settings.portraitMargins = PageMarginOverrides(withInfo: 36, withoutInfo: nil, bottom: nil)
        settings.largeMargins = settings.portraitMargins
        settings.fontSize = 32
        render(active)
        await active.leave().value
        XCTAssertEqual(moves, [0, last.start])
        let saved = try await service.reader.snapshot(book.id)
        XCTAssertEqual(saved.book.positionUtf8, last.start)
    }

    @MainActor func testSyncedContinuationSurvivesLocalSaveButExpiresAtTarget() async throws {
        let (root, service, index, rows, book, _, suite) = try singleBookFixture()
        defer {
            try? index.session.close()
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let origin = UInt64("第一章 合成甲\n".utf8.count)
        let target = UInt64("第一章 合成甲\n春风吹过合成的书页。\n".utf8.count)
        let moved = origin + 3
        try await service.reader.writePosition(book.id, offset: origin, at: 100)
        try rows.seedPosition(book.fixtureSHA256, offset: target, time: 200, token: "backup")

        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        await awaitState { session.continuation != nil }
        XCTAssertEqual(session.anchor, origin)
        XCTAssertEqual(session.continuation?.location.offsetUtf8, target)

        let previewTarget = target + 3
        session.browse(to: previewTarget)
        await awaitState { !session.navigating }
        XCTAssertEqual(session.anchor, previewTarget)
        await session.refreshSyncedContinuation()
        XCTAssertEqual(session.continuation?.token, "backup", "Preview does not advance formal reading")
        await session.returnFromBrowse()
        session.beganReadingInteraction()
        session.moved(to: moved, settled: true, userInitiated: false)
        await session.saveTask?.value
        let saved = try await service.reader.snapshot(book.id)
        XCTAssertEqual(saved.book.positionUtf8, moved)
        let context = try await service.reader.readingResumeContext(book.id, currentOffset: moved)
        guard case .none = context else { return XCTFail("The latest winner is now the local save") }
        await session.refreshSyncedContinuation()
        XCTAssertEqual(session.continuation?.token, "backup")

        session.moved(to: target, settled: true)
        XCTAssertNil(session.continuation)
        let accepted = await session.acceptSyncedContinuation()
        XCTAssertFalse(accepted)
        XCTAssertEqual(session.history.entries.map(\.offsetUtf8), [origin, previewTarget])
        await session.saveTask?.value
        let reached = try await service.reader.snapshot(book.id)
        XCTAssertEqual(reached.book.positionUtf8, target)
        await session.leave().value
    }

    @MainActor func testContinuingFromPreviewBeyondSyncTargetExpiresTheCandidate() async throws {
        let (root, service, index, rows, book, _, suite) = try singleBookFixture()
        defer {
            try? index.session.close()
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let origin = UInt64("第一章 合成甲\n".utf8.count)
        let target = UInt64("第一章 合成甲\n春风吹过合成的书页。\n".utf8.count)
        let beyond = target + 3
        try await service.reader.writePosition(book.id, offset: origin, at: 100)
        try rows.seedPosition(book.fixtureSHA256, offset: target, time: 200, token: "remote")
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        await awaitState { session.continuation != nil }

        session.browse(to: beyond)
        await awaitState { !session.navigating }
        XCTAssertEqual(session.anchor, beyond)
        XCTAssertEqual(session.continuation?.token, "remote")
        await session.continueReading()
        XCTAssertNil(session.continuation)
        XCTAssertNil(session.browseOrigin)
        let saved = try await service.reader.snapshot(book.id)
        XCTAssertEqual(saved.book.positionUtf8, beyond)
        await session.leave().value
    }

    @MainActor func testQuarantinedSyncPositionReturnsStatusAndRemovesTheCandidate() async throws {
        let (root, service, index, rows, book, _, suite) = try singleBookFixture()
        defer {
            try? index.session.close()
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let origin = UInt64("第一章 合成甲\n".utf8.count)
        let target = UInt64("第一章 合成甲\n春风吹过合成的书页。\n".utf8.count)
        let sha = book.fixtureSHA256
        try await service.reader.writePosition(book.id, offset: origin, at: 100)
        try rows.seedPosition(sha, offset: target, time: 200, token: "remote")
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        await awaitState { session.continuation != nil }
        await session.monitorTask?.value

        try index.session.writeUsers(index.lease) { db in
            try db.execute(
                sql: """
                    INSERT INTO usr.quarantined_record(partition,source,source_id,source_type,record_id,book_key,logical_key,
                        raw_format,raw_bytes,digest,reason,completeness)
                    VALUES(0,'fixture','formal','position_candidate','future-position',?,?,'fixture',X'00','opaque','future','complete')
                    """, arguments: [sha, "position/" + sha])
            try ReadingPositionRows.settleCurrent(db, book: sha)
        }
        let context = try await service.reader.readingResumeContext(book.id, currentOffset: origin)
        guard case .quarantined(.unreadable) = context else { return XCTFail("Expected an explicit quarantine result") }
        await session.refreshSyncedContinuation()
        XCTAssertNil(session.continuation)
        XCTAssertEqual(session.anchor, origin)
        XCTAssertEqual(session.error, ReaderMessages.error(UserSyncCompatibilityError(reason: .unreadable)))
        await session.leave().value
    }

    // S317: 预览取消恢复正式位置，明确继续才提交；一次预览事务覆盖书签/重开，不为入口复制整套。
    @MainActor func testPreviewCancelContinueBookmarkAndImmediateReopenUseFormalPosition()
        async throws
    {
        let (root, service, _, _, book, other, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        await awaitState { session.window != nil }
        let origin = UInt64("第一章 合成甲\n".utf8.count)
        let target = origin + 6
        session.coverVisibilityChanged(false)
        session.moved(to: origin, settled: true)
        await session.flush()
        let added = await session.toggleBookmark()
        XCTAssertTrue(added)
        let accepted = expectation(description: "accepted formal save held before IO")
        let gate = SourceReadinessGate(entered: accepted)
        session.saveTask = Task {
            await gate.wait()
            try? await service.reader.savePosition(bookID: book.id, offset: origin)
        }
        await fulfillment(of: [accepted], timeout: 2)
        session.browse(to: target)
        await awaitState { !session.navigating }
        XCTAssertEqual(session.browseOrigin, origin)
        let preview = try await service.reader.snapshot(book.id)
        XCTAssertEqual(preview.book.positionUtf8, origin)
        XCTAssertEqual(session.history.entries.filter { session.history.isSelected($0.id) }.count, 1)
        await session.returnFromBrowse()
        XCTAssertEqual(session.anchor, origin)
        XCTAssertNil(session.browseOrigin)
        session.synchronizeHistory()
        XCTAssertEqual(session.history.entries.map(\.offsetUtf8), [origin, target])
        let nextTarget = target + 6
        session.browse(to: nextTarget)
        await awaitState { !session.navigating }
        XCTAssertEqual(session.history.entries.map(\.offsetUtf8), [origin, target, nextTarget])
        let continuing = Task { await session.continueReading() }
        await gate.release()
        await continuing.value
        XCTAssertNil(session.browseOrigin)
        XCTAssertEqual(session.history.entries.map(\.offsetUtf8), [origin, target, nextTarget])
        await session.leave().value
        session.clearTransientState()
        XCTAssertTrue(session.history.entries.isEmpty)
        let reopened = ReaderSession(service: service)
        await reopened.open(.book(book.id))
        await awaitState { reopened.window != nil }
        XCTAssertEqual(reopened.anchor, nextTarget)
        XCTAssertTrue(reopened.history.entries.isEmpty)
        await reopened.leave().value
        let previewOnly = ReaderSession(service: service)
        await previewOnly.open(.book(other.id))
        await awaitState { previewOnly.window != nil }
        previewOnly.coverVisibilityChanged(false)
        previewOnly.moved(to: 3, settled: true, userInitiated: false)
        previewOnly.browse(to: 6)
        await awaitState { !previewOnly.navigating }
        previewOnly.moved(to: 9, settled: true)
        await previewOnly.leave().value
        let untouched = try await service.reader.snapshot(other.id)
        XCTAssertFalse(untouched.hasStarted, "A preview-only visit must not create a formal reading timestamp")
    }

    // S318: 上下文任务返回原宿主路由，不破坏挂起的阅读路径或串到别的书。
    @MainActor func testContextualResultUsesHostRouteAndPreservesSuspendedReaderPath() async throws {
        let (root, service, core, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let entry = try core.catalogue("builtin", grouping: .name).entries[1]
        let model = LibraryModel(service: service)
        model.shell.path = [.folder(.init(shelfID: "builtin"))]
        let origin = model.shell.path
        let pushed = expectation(description: "Context host receives actual source route")
        var route: LibraryRoute?
        model.open(
            entry,
            push: {
                route = $0
                pushed.fulfill()
            })
        await fulfillment(of: [pushed], timeout: 3)
        XCTAssertEqual(model.shell.path, origin)
        guard case .reader(let request) = route else { return XCTFail("Missing source reader route") }
        XCTAssertEqual(request.target, .source(entry.source))
        let previousLayout = model.layout
        model.layout = .list
        XCTAssertEqual(model.shell.path, origin)
        model.layout = previousLayout
    }

    // S340: 原件暂不可用时保留已读正文并禁用不可执行编码操作，不强制退出阅读。
    @MainActor func testUnavailableEncodingSourceDoesNotBlockReadingOrExposeControls() async throws {
        for scenario in ["missing", "removed-file"] {
            let (root, service, core, _, book, _, suite) = try singleBookFixture()
            if scenario == "removed-file" {
                let file = try XCTUnwrap(
                    core.sourceFiles(shelfId: "builtin").first { $0.relativePath == "a.txt" })
                let bookmark = try root.bookmarkData(
                    options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                let source = ImportSource(rootBookmark: bookmark, relativePath: "a.txt", fileID: file.id)
                try core.linkLibraryFile(fileId: file.id, bookId: book.id)
                try core.write { try ReaderIndex.saveImportOrigin($0, id: book.id, source: source) }
                try core.scanLibraryShelf(shelfId: "builtin", items: [])
                XCTAssertThrowsError(try core.sourceFileLocation(fileId: file.id))
            }
            let activity = ReadingActivityRecorder {
                StatisticsPreferences(enabled: false, generation: 0)
            }
            let session = ReaderSession(service: service, activity: activity)
            await session.open(.book(book.id))
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in session.window?.projectionAnchor != nil }, object: nil)
            await fulfillment(of: [ready], timeout: 5)
            XCTAssertEqual(session.readingID, book.id, scenario)
            XCTAssertNotNil(session.window, "Monitoring must publish prepared text: \(scenario)")
            XCTAssertNil(session.error, scenario)
            XCTAssertNil(session.decodingPolicy, scenario)
            // Settings' This Book row and More's Change Encoding both use this gate.
            XCTAssertNil(session.encodingLabel, "No actionable encoding control: \(scenario)")
            XCTAssertTrue(session.window?.chunks.contains { !$0.text.isEmpty } == true, scenario)
            await session.leave().value
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try FileManager.default.removeItem(at: root)
        }
    }

    // S344: 阅读变更等待注册不漏唤醒，取消仅解绑自己的 waiter；显式调度，不跑毫秒 race 循环。
    func testReadingChangeWaitRegistersAtomicallyAndWakesAllWaiters() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = AppDataService(core: try makeReaderIndexFixture(at: root))
        let before = service.importer.readingChangeRevision("book")
        await service.importer.readingChanged("book")
        try await service.importer.waitForChange("book", after: before, timeout: .seconds(5))
        let revision = service.importer.readingChangeRevision("book")
        let a = Task { try await service.importer.waitForChange("book", after: revision, timeout: .seconds(5)) }
        let b = Task { try await service.importer.waitForChange("book", after: revision, timeout: .seconds(5)) }
        while service.importer.readingWaiterCount("book") != 2 { await Task.yield() }
        let count = service.importer.readingWaiterCount("book")
        XCTAssertEqual(count, 2)
        a.cancel()
        do {
            try await a.value
            XCTFail("cancelled reader must not report success")
        } catch is CancellationError {}
        let one = service.importer.readingWaiterCount("book")
        XCTAssertEqual(one, 1)
        await service.importer.readingChanged("book")
        try await b.value
        let remaining = service.importer.readingWaiterCount("book")
        XCTAssertEqual(remaining, 0)
    }

    // S400: 点击先提交阅读页；返回后的进度和 lease 不得进入旧会话。
    @MainActor func testOpeningRoutesBeforeSourceAndDiscardsLateResultAfterReturn() async throws {
        let (root, service, core, _, book, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let entries = try core.catalogue("builtin", grouping: .name).entries
        let first = try XCTUnwrap(entries.first), next = try XCTUnwrap(entries.dropFirst().first)
        let model = LibraryModel(service: service)
        model.open(first)
        let firstPath = model.shell.path
        model.open(first)
        XCTAssertEqual(model.shell.path, firstPath, "A repeat tap must not push another reader")
        model.open(next)
        XCTAssertEqual(model.shell.path.count, 1, "A later tap must replace the in-flight destination")
        guard case .reader(let opening) = model.shell.path.last else { return XCTFail("Reader route was not submitted synchronously") }
        XCTAssertEqual(opening.target, .source(next.source))
        XCTAssertNil(opening.expectedContentSHA)

        let entered = expectation(description: "source requested by the destination")
        let gate = SourceReadinessGate(entered: entered)
        let session = ReaderSession(
            service: service,
            openSource: { _, _, report in
                report(0.25)
                await gate.wait()
                report(0.9)
                return try await service.reader.openReading(book.id)
            })
        let work = Task { await session.open(opening.target, request: opening) }
        await fulfillment(of: [entered], timeout: 2)
        await awaitState { session.sourceProgress == 0.25 }
        XCTAssertTrue(session.isFetchingSource)
        XCTAssertNil(session.readingLease)
        model.shell.path.removeLast()
        let leaving = session.leave()
        await gate.release()
        await work.value
        await leaving.value
        XCTAssertNil(session.readingLease)
        XCTAssertNil(session.sourceProgress, "Cancelled progress must not return from a late callback")
        XCTAssertTrue(model.shell.path.isEmpty)

        let loading = LoadingState()
        let superseded = loading.begin()
        let current = loading.begin()
        loading.finish(superseded)
        XCTAssertEqual(
            loading.request, current, "A stale completion cannot clear a replacement request")
        loading.finish(current)
        XCTAssertFalse(loading.active)
        XCTAssertNil(SourceDownloadProgress.fraction(percent: NSNumber(value: Double.nan)))
        let cancelled = SourceFileAccess(bookmark: Data(), path: "unused.txt")
        cancelled.cancel()
        do {
            try await cancelled.prepare()
            XCTFail("Cancelled access resolved a source")
        } catch is CancellationError {}

    }

    // S402: 只查询源可用性不触发导入或记阅读，避免状态探测产生用户数据。
    func testSourceAvailabilityDoesNotImportOrRecordReading() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let core = try makeReaderIndexFixture(at: temporary.appendingPathComponent("db"))
        let root = temporary.appendingPathComponent("books")
        let service = AppDataService(core: core, libraryDirectory: root)
        try await service.shelf.prepareLibrary()
        try await service.shelf.refreshLibrary()
        let entries = try await service.scopedReads.libraryEntries(LibraryLocation(shelfID: "builtin"))
        let location = try core.sourceFileLocation(fileId: entries[0].id)
        XCTAssertTrue(try core.setSourceFileAvailability(file: location, needsDownload: true))
        let published = expectation(description: "Available index is published before preparation returns")
        published.assertForOverFulfill = true
        let token = NotificationCenter.default.addObserver(forName: .libraryIndexChanged, object: service, queue: nil) { @Sendable _ in
            XCTAssertFalse((try? core.sourceFileSnapshots(fileId: location.id).first?.needsDownload ?? false) ?? true)
            published.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try await service.reader.prepareSourceFile(entries[0].source)
        await fulfillment(of: [published], timeout: 0)
        XCTAssertFalse(try core.sourceFileSnapshots(fileId: entries[0].id).first?.needsDownload ?? false)
        try await service.reader.prepareSourceFile(entries[0].source)  // No change, no second publication.
        XCTAssertTrue(try core.sourceFiles(shelfId: "builtin").allSatisfy { $0.bookId == nil })
        let recents = try await service.scopedReads.recentLibrary(3)
        XCTAssertTrue(recents.isEmpty)
        XCTAssertTrue(try core.setSourceFileAvailability(file: location, needsDownload: true))
        try FileManager.default.removeItem(at: root.appendingPathComponent(entries[0].name))
        do {
            try await service.reader.prepareSourceFile(entries[0].source)
            XCTFail("Missing originals must fail on the shelf before opening a reader")
        } catch {}
        XCTAssertTrue(try core.sourceFileSnapshots(fileId: entries[0].id).first?.needsDownload ?? false)
        XCTAssertTrue(try core.sourceFiles(shelfId: "builtin").allSatisfy { $0.bookId == nil })
    }

    @MainActor func testAutomaticReadingRequiresExplicitResumeAndStopsAtPreparedEdges() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let reader = ReadingController()
        window.rootViewController = reader
        window.isHidden = false
        defer { window.isHidden = true }
        reader.loadViewIfNeeded()
        let scroll = ScrollReadingTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        scroll.contentInsetAdjustmentBehavior = .never  // Same policy as the real reader.
        scroll.contentInset.bottom = 20  // The final line must clear the existing fade/home area.
        reader.view.addSubview(scroll)
        scroll.textContainerInset = UIEdgeInsets(top: 8, left: 17, bottom: 4, right: 19)
        scroll.textContainer.size.width = 280
        scroll.textContainer.lineFragmentPadding = 5
        scroll.layoutIfNeeded()  // Finish empty UITextView layout before assigning this fixture's scroll range.
        scroll.contentSize = CGSize(width: 320, height: 2000)
        scroll.contentOffset = .zero
        reader.scrollText = scroll
        reader.settings = defaultReaderSettings()
        reader.window = ReadingWindow.preview(chunks: readingChunks())
        reader.needsRebuild = false
        let opening = UUID()
        reader.openingID = opening
        let session = ReaderSession()
        session.viewportAccess.controller = reader
        let automatic = session.selectAutomaticReading()
        reader.autoReading = automatic
        reader.readingBegan = { session.toolsSession.send(.endAutomatic) }
        defer { automatic.end() }
        var readable = true
        automatic.readable = { readable }
        let geometry = try XCTUnwrap(reader.automaticReadingGeometry())
        XCTAssertEqual(geometry.bodyWidth, 274, "The 320pt view minus 17+19pt external insets and 5pt padding on each side")
        UITraitCollection(preferredContentSizeCategory: .accessibilityLarge).performAsCurrent {
            let scaled = reader.automaticReadingGeometry()!
            let actual = ReadingTypography.font(reader.settings!)
            XCTAssertEqual(scaled.fontPointSize, actual.pointSize)
            XCTAssertEqual(scaled.lineAdvance, actual.lineHeight + reader.settings!.lineSpacing)
        }
        XCTAssertEqual(
            try XCTUnwrap(
                ReaderAutoReading.velocity(
                    emPerMinute: 550,
                    geometry: .init(bodyWidth: 370, fontPointSize: 20, lineAdvance: 32))), 550 / (370.0 / 20) * 32 / 60, accuracy: 0.001)
        XCTAssertNil(ReaderAutoReading.velocity(emPerMinute: 550, geometry: .init(bodyWidth: 0, fontPointSize: 20, lineAdvance: 32)))
        XCTAssertEqual(automatic.bodyTapAction(wasRunning: false), .ordinary)
        automatic.requestStart()
        automatic.startAfterDismissal(opening: opening, speed: 9)
        XCTAssertTrue(automatic.running)
        automatic.frame(at: 0)
        automatic.frame(at: 1)  // A stall advances at most one bounded frame.
        XCTAssertGreaterThan(scroll.contentOffset.y, 0)
        XCTAssertLessThanOrEqual(automatic.milliseconds, 50)
        readable = false
        automatic.frame(at: 2)
        let paused = scroll.contentOffset.y
        XCTAssertEqual(automatic.phase, .paused)
        XCTAssertEqual(automatic.bodyTapAction(wasRunning: true), .pause, "One running touch cannot pause and resume")
        XCTAssertEqual(automatic.bodyTapAction(wasRunning: false), .resume, "A subsequent plain tap uses the Continue route")
        readable = true
        automatic.frame(at: 3)
        XCTAssertEqual(scroll.contentOffset.y, paused, "Dismissing a task must not restart movement")
        automatic.requestStart()
        automatic.startAfterDismissal(opening: opening, speed: 20)
        scroll.contentOffset.y = 1620
        automatic.frame(at: 4)
        automatic.frame(at: 4.1)
        XCTAssertEqual(automatic.phase, .preparing)
        XCTAssertEqual(automatic.bodyTapAction(wasRunning: false), .ordinary)
        scroll.contentSize.height = 2400
        reader.updateAutomaticReadingEdge()
        XCTAssertEqual(automatic.phase, .ready)
        XCTAssertEqual(automatic.bodyTapAction(wasRunning: false), .resume)
        automatic.frame(at: 5)
        XCTAssertEqual(scroll.contentOffset.y, 1620, "Prepared content still waits for Continue")
        automatic.requestStart()
        automatic.startAfterDismissal(opening: opening, speed: 20)
        reader.window = ReadingWindow.preview(chunks: readingChunks(), trailing: .end)
        scroll.contentOffset.y = 2020
        automatic.frame(at: 6)
        automatic.frame(at: 6.1)
        XCTAssertEqual(automatic.phase, .finished)
        automatic.end()
        XCTAssertEqual(automatic.phase, .idle)
        XCTAssertEqual(automatic.bodyTapAction(wasRunning: false), .ordinary)
        automatic.requestStart()
        automatic.startAfterDismissal(opening: opening, speed: 9)
        reader.contentGeometry = ReadingContentGeometry(size: CGSize(width: 600, height: 400))
        XCTAssertEqual(automatic.phase, .paused, "A real size/pose input change interrupts before relayout")
        automatic.requestStart()
        automatic.startAfterDismissal(opening: opening, speed: 9)
        reader.scrollViewWillBeginDragging(scroll)
        XCTAssertEqual(automatic.phase, .idle, "Manual dragging ends the automatic session")
        automatic.requestStart()
        automatic.pause()
        automatic.startAfterDismissal(opening: opening, speed: 9)
        XCTAssertFalse(automatic.running, "An interrupted pending start is consumed")
    }

    // S414: 离开阅读冻结正式位置，晚到排版/展示事件不得再提交位置。
    @MainActor
    func testLeavingReaderFreezesProgressAndRejectsLatePresentation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let core = try makeReaderIndexFixture(at: directory)
        let book = try core.prepareSample()
        let service = AppDataService(core: core)
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        let loaded = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in session.window != nil }, object: nil)
        await fulfillment(of: [loaded], timeout: 5)
        let projection = try XCTUnwrap(session.window.map { ReadingText($0) })
        let original =
            projection.sourceStart
            + UInt64(
                try XCTUnwrap(projection.coordinates.sourcePoint(projection.text.prefix(30).utf16.count)))
        let preview =
            projection.sourceStart
            + UInt64(
                try XCTUnwrap(projection.coordinates.sourcePoint(projection.text.prefix(300).utf16.count)))
        // Enter the body before simulating a temporary preview; the cover is unread.
        session.moved(to: original, settled: true)
        XCTAssertFalse(session.showingCover)
        session.surface = .body(SourceAnchor(preview))
        session.browseState = .preview(.init(origin: original, viewport: nil, target: preview, focus: nil, history: session.history))
        session.selectionStart = original
        let mark = try await service.reader.annotate(book.id, start: 0, end: original)
        // This task has been requested but has not returned its editor yet.
        session.openAnnotation(mark.id)
        let saved = session.leave()
        XCTAssertTrue(session.isLeaving)
        session.clearTransientState()
        XCTAssertNil(session.browseOrigin)
        XCTAssertNil(session.selectionStart)
        session.moved(to: preview + 3, settled: true)
        session.browse(to: original + 3)
        session.selectText(start: 0, end: original, action: .beginRange)
        XCTAssertEqual(session.anchor, preview)
        await saved.value
        // A later background/disappearance flush must use the same frozen origin.
        await session.flush()
        XCTAssertNil(session.editor)
        XCTAssertNil(session.selectionStart)
        XCTAssertNil(session.browseOrigin)
        XCTAssertNil(session.error)
        let finalPosition = try await service.reader.snapshot(book.id).book.positionUtf8
        XCTAssertEqual(finalPosition, original)
    }

}

extension ReaderSessionReaderIntegrationTests {
    @MainActor func testAssistantReferenceRequiresCurrentVisitAndAdoptsProgressOnlyOnExplicitContinue() async throws {
        let (root, service, _, _, book, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        await awaitState { session.window != nil }
        let origin = UInt64("第一章 合成甲\n".utf8.count)
        let start = origin + 6
        session.coverVisibilityChanged(false)
        session.moved(to: origin, settled: true)
        await session.flush()
        let sha = try XCTUnwrap(session.book?.readingKey.formalSHA256)
        let context = ReaderPassageContext(
            contentSHA: sha, title: "书", chapter: nil, start: origin, end: nil, progress: nil, selection: nil)
        let tools = session.toolsSession
        tools.send(.open(.ai(context)))
        let visit = try XCTUnwrap(tools.render.visit?.id)
        tools.assistantResized(visit: visit, large: true)
        XCTAssertFalse(tools.previewReference(visit: UUID(), sha: sha, start: start, end: nil))
        XCTAssertFalse(tools.previewReference(visit: visit, sha: "another", start: start, end: nil))
        XCTAssertFalse(tools.previewReference(visit: visit, sha: sha, start: start, end: UInt64.max))
        XCTAssertNil(session.browseOrigin)
        XCTAssertTrue(tools.previewReference(visit: visit, sha: sha, start: start, end: start + 3))
        await awaitState { tools.render.compact == .browse && !session.navigating }
        XCTAssertEqual(session.browseOrigin, origin)
        XCTAssertEqual(session.focusRange, .init(startUtf8: start, endUtf8: start + 3, text: ""))
        await session.flush()
        let preview = try await service.reader.snapshot(book.id)
        XCTAssertEqual(preview.book.positionUtf8, origin)
        tools.send(.returnToPreview)
        await awaitState { tools.render.visit != nil && !session.navigating }
        XCTAssertEqual(session.anchor, origin)
        XCTAssertNil(session.browseOrigin)
        let restored = try XCTUnwrap(tools.render.visit)
        guard case .ai(let restoredContext) = restored.route else { return XCTFail("Missing conversation") }
        XCTAssertEqual(restoredContext.start, origin)
        XCTAssertEqual(tools.largeAssistantVisit, restored.id)
        XCTAssertFalse(tools.previewReference(visit: visit, sha: sha, start: start, end: nil))
        XCTAssertTrue(tools.previewReference(visit: restored.id, sha: sha, start: start, end: nil))
        await awaitState { tools.render.compact == .browse && !session.navigating }
        XCTAssertNil(session.focusRange)
        tools.send(.continueHere)
        await awaitState { session.browseOrigin == nil && !session.navigating }
        XCTAssertNil(tools.render.visit)
        await session.leave().value
        let saved = try await service.reader.snapshot(book.id)
        XCTAssertEqual(saved.book.positionUtf8, start)
    }
}
