import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadReader

@MainActor class ReaderSelectionFixture: XCTestCase {
    #if READER_OPEN_DIAGNOSTICS
    #endif

    func window(_ text: String) throws -> ReadingWindow {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("合成空行.txt")
        try Data(text.utf8).write(to: file)
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let book = try importBookFixture(core, filePath: file.path, title: "合成空行")
        let frame = try core.readerFrame(book.id, offset: 0)
        return ReadingWindow(frame: frame)
    }

}

actor SourceReadinessGate {
    let entered: XCTestExpectation
    var continuation: CheckedContinuation<Void, Never>?
    init(entered: XCTestExpectation) { self.entered = entered }
    func wait() async {
        await withCheckedContinuation {
            continuation = $0
            entered.fulfill()
        }
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}

actor EncodingRestartProbe {
    let gate: SourceReadinessGate
    let holdAfterCreation: Bool
    private(set) var calls = 0
    private(set) var createdIDs: [String] = []
    init(gate: SourceReadinessGate, holdAfterCreation: Bool = false) {
        self.gate = gate
        self.holdAfterCreation = holdAfterCreation
    }
    func run(service: AppDataService, id: String, encoding: String?) async throws -> ReadingLease {
        calls += 1
        if !holdAfterCreation { await gate.wait() }
        let lease = try await service.reader.restartImport(id, encoding: encoding)
        createdIDs.append(lease.id)
        if holdAfterCreation { await gate.wait() }
        return lease
    }
}

actor LibraryRefreshProbe {
    private(set) var passes = 0
    private(set) var cancellations = 0
    private(set) var peakConcurrentPasses = 0
    private var activePasses = 0
    let started: [XCTestExpectation]
    let releases: [AsyncStream<Void>]

    init(started: [XCTestExpectation], releases: [AsyncStream<Void>]) {
        self.started = started
        self.releases = releases
    }

    func refresh() async throws {
        let pass = passes
        passes += 1
        activePasses += 1
        defer { activePasses -= 1 }
        peakConcurrentPasses = max(peakConcurrentPasses, activePasses)
        if releases.indices.contains(pass) {
            started[pass].fulfill()
            for await _ in releases[pass] {}
        }
        if Task.isCancelled {
            cancellations += 1
            throw CancellationError()
        }
    }
}

actor LibraryInitializationProbe {
    private(set) var attempts = 0
    let gate: SourceReadinessGate
    init(gate: SourceReadinessGate) { self.gate = gate }
    func prepare(_ service: AppDataService) async throws {
        attempts += 1
        if attempts == 1 { throw CocoaError(.fileWriteOutOfSpace) }
        await gate.wait()
        try await service.shelf.prepareLibrary()
    }
}

class ReaderIntegrationFixture: XCTestCase {

    @MainActor func singleBookFixture() throws -> (
        URL, AppDataService, ReaderIndex, UserRowsFixture, ImportText, ImportText, String
    ) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let rows = UserRowsFixture(index: core)
        let suite = "SingleBook.\(UUID().uuidString)"
        let service = AppDataService(core: core, libraryDirectory: root, sourceDefaultsSuite: suite)
        let a = root.appendingPathComponent("a.txt")
        let b = root.appendingPathComponent("b.txt")
        try "第一章 合成甲\n春风吹过合成的书页。\n第二章 合成\n继续正文。\n".write(to: a, atomically: true, encoding: .utf8)
        try "第一章 合成乙\n仅用于回归的第二本书。\n".write(to: b, atomically: true, encoding: .utf8)
        let first = try importBookFixture(core, filePath: a.path, title: "甲")
        let second = try importBookFixture(core, filePath: b.path, title: "乙")
        try core.saveLibraryShelf(
            id: "builtin", name: "我的书架",
            bookmark: a.deletingLastPathComponent().bookmarkData(
                options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
            location: "local", builtin: true)
        try core.scanLibraryShelf(
            shelfId: "builtin",
            items: [
                .init(
                    relativePath: "a.txt", directory: false, size: first.byteCount, modified: 0,
                    needsDownload: false),
                .init(
                    relativePath: "b.txt", directory: false, size: second.byteCount, modified: 0,
                    needsDownload: false),
            ])
        for file in try core.sourceFiles(shelfId: "builtin") {
            try core.linkLibraryFile(
                fileId: file.id, bookId: file.relativePath == "a.txt" ? first.id : second.id)
        }
        return (root, service, core, rows, first, second, suite)
    }

    @MainActor func introductionFixture(
        scan: (@Sendable (URL, [CloudDocumentItem]) throws -> [ScannedLibraryItem])? = nil
    ) throws -> (URL, AppDataService, ReaderIndex, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let suite = "Introduction-" + UUID().uuidString
        let service = AppDataService(
            core: core, libraryDirectory: directory,
            sourceDefaultsSuite: suite, libraryScan: scan)
        try core.saveLibraryShelf(
            id: "builtin", name: "我的书架",
            bookmark: directory.bookmarkData(
                options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
            location: "local", builtin: true)
        return (root, service, core, suite)
    }

    /// The reader chooses a list before showing it: the first frame has the target title and
    /// never rows of the other mark kind; a new book no longer falls back to chapters.

    /// 学习…, the speech group and 共享… share one section using the supplied objects; other shapes stay as supplied.

    static func pausedSourceFixture() async throws -> (
        URL, AppDataService, ReaderIndex, SourceFile, String, UserDefaults, String
    ) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = root.appendingPathComponent("local")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let source = local.appendingPathComponent("book.txt")
        try "第一章 月光\n这是暂停语义的原创合成正文。\n".write(to: source, atomically: true, encoding: .utf8)
        let suite = "PauseIntent-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let core = try makeReaderIndexFixture(at: root.appendingPathComponent("db"))
        let service = AppDataService(core: core, libraryDirectory: local, sourceDefaultsSuite: suite)
        try await service.shelf.prepareLibrary()
        try await service.shelf.scanLibraryShelf("builtin")
        let entry = try XCTUnwrap(
            core.catalogue("builtin", grouping: .name).entries.first)
        let bookmark = try local.bookmarkData(
            options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let descriptor = ImportSource(rootBookmark: bookmark, relativePath: "book.txt", fileID: entry.id)
        let control = try core.createImport(title: "暂停语义样本", source: descriptor)
        let id = control.bookId()
        try core.streamImport(
            control: control, filePath: source.path,
            expectedRawSha256: CloudDocumentHandoff.bytesHash(source), encodingOverride: nil)
        control.pause()
        try core.failImport(control: control, error: .Paused)
        return (root, service, core, entry.source, id, defaults, suite)
    }

    @MainActor func waitForLibraryState(
        file: StaticString = #filePath, line: UInt = #line,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        await awaitState(condition)
        XCTAssertTrue(condition(), "Library state did not settle", file: file, line: line)
    }

    @MainActor func syntheticPages(
        _ window: ReadingWindow, preserving: [TextPage] = [], keeping: UInt64? = nil
    ) -> [TextPage] {
        var settings = defaultReaderSettings()
        settings.indent = .original
        return TextPage.paginate(
            ReadingTypography.prepare(window, settings: settings, ink: .black), size: .zero, preserving: preserving, keeping: keeping
        ) { projection, backward in
            let text = projection.text as NSString
            var ranges: [NSRange] = []
            var cursor = 0
            while cursor < text.length {
                let proposed = NSRange(location: cursor, length: min(37, text.length - cursor))
                let range = text.rangeOfComposedCharacterSequences(for: proposed)
                ranges.append(range)
                cursor = NSMaxRange(range)
            }
            return ranges
        }
    }

    func readingChunks() -> [TextChunk] {
        var offset: UInt64 = 0
        return (0..<5).map { index in
            let text = String(repeating: "月亮落在窗边，故事仍在继续。🌙 👨‍👩‍👧‍👦 e\u{301}，读者轻轻翻开下一页。\n", count: 2 + index)
            let end = offset + UInt64(text.utf8.count)
            defer { offset = end }
            return TextChunk(index: UInt32(index), startUtf8: offset, endUtf8: end, text: text)
        }
    }

    @MainActor
    func assertCoverage(
        _ pages: [TextPage], window: ReadingWindow, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(pages.first?.start, window.start, file: file, line: line)
        XCTAssertEqual(pages.last?.end, window.end, file: file, line: line)
        XCTAssertEqual(
            pages.map { $0.text.string }.joined(), ReadingText(window).text, file: file, line: line)
        for (page, next) in zip(pages, pages.dropFirst()) {
            XCTAssertEqual(page.end, next.start, file: file, line: line)
            XCTAssertEqual(
                UInt64(page.text.string.utf8.count), page.end - page.start, file: file, line: line)
        }
    }
}

@MainActor
final class ThemePreferenceWriterProbe {
    var snapshot = defaultThemeSnapshot()
    var requests: [ThemePreferences] = []
    var started: ((Int) -> Void)?
    var continuation: CheckedContinuation<ThemeSnapshot, Error>?

    func save(_ value: ThemePreferences) async throws -> ThemeSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            requests.append(value)
            started?(requests.count)
        }
    }

    func succeed() {
        snapshot.preferences = requests.last!
        let pending = continuation
        continuation = nil
        pending?.resume(returning: snapshot)
    }

    func fail() {
        let pending = continuation
        continuation = nil
        pending?.resume(throwing: CocoaError(.fileWriteUnknown))
    }
}

/// Offline deletion tests inject only filesystem IO/scan; no provider/account is used.
final class TrashIOProbe: @unchecked Sendable {
    let lock = NSLock()
    var calls: [String] = []
    var failure: NSError?
    var scanCount = 0
    static func move(_ url: URL) throws {
        let trash = url.deletingLastPathComponent().appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: url, to: trash.appendingPathComponent(url.lastPathComponent))
    }
    func record(_ value: String) { lock.withLock { calls.append(value) } }
    func values() -> [String] { lock.withLock { calls } }
    func setFailure(_ error: NSError?) { lock.withLock { failure = error } }
    func scanFailure() -> NSError? {
        lock.withLock {
            scanCount += 1
            return failure
        }
    }
    func scans() -> Int { lock.withLock { scanCount } }
}

final class TrashScanProbe: @unchecked Sendable {
    struct Job: @unchecked Sendable {
        let entered: XCTestExpectation
        let permit: DispatchSemaphore
        let items: [ScannedLibraryItem]
    }
    let lock = NSLock()
    var jobs: [Job] = []
    func enqueue(_ job: Job) { lock.withLock { jobs.append(job) } }
    func scan(_ root: URL) throws -> [ScannedLibraryItem] {
        let job = lock.withLock { jobs.isEmpty ? nil : jobs.removeFirst() }
        if let job {
            job.entered.fulfill()
            guard job.permit.wait(timeout: .now() + 5) == .success else {
                throw CocoaError(.userCancelled)
            }
            return job.items
        }
        return try AppDataService.libraryDirectoryItems(root)
    }
}

@MainActor class LibraryTrashFixture: XCTestCase {
    func fixture(
        _ names: [String] = ["a.txt"], deletion: @escaping @Sendable (URL, Bool) throws -> Void,
        scan: (@Sendable (URL, [CloudDocumentItem]) throws -> [ScannedLibraryItem])? = nil
    ) async throws -> (URL, ReaderIndex, AppDataService, [LibraryEntry]) {
        try await makeLibraryFileFixture(names, deletion: deletion, scan: scan)
    }
    func wait(
        _ condition: @escaping @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async {
        await awaitState(condition)
        XCTAssertTrue(condition(), file: file, line: line)
    }

}

@MainActor class ApplicationStateFixture: XCTestCase {
}

@MainActor
func makeLibraryFileFixture(
    _ names: [String] = ["a.txt"],
    deletion: @escaping @Sendable (URL, Bool) throws -> Void,
    scan: (@Sendable (URL, [CloudDocumentItem]) throws -> [ScannedLibraryItem])? = nil
) async throws -> (URL, ReaderIndex, AppDataService, [LibraryEntry]) {

    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
        "LibraryTrashFixture-" + UUID().uuidString)
    let root = temporary.appendingPathComponent("library")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for name in names {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(("第一章\n" + String(repeating: "离线删除测试。\n", count: 2)).utf8).write(to: url)
    }
    let core = try makeReaderIndexFixture(at: temporary.appendingPathComponent("db"))
    let service = AppDataService(
        core: core, libraryDirectory: root,
        sourceDefaultsSuite: "LibraryTrashFixture-" + UUID().uuidString,
        libraryDeletion: deletion, libraryScan: scan)
    try await service.shelf.prepareLibrary()
    try await service.shelf.scanLibraryShelf("builtin")
    return (
        temporary, core, service, try await service.scopedReads.libraryEntries(LibraryLocation(shelfID: "builtin"))
    )

}

extension ImportText {
    var fixtureSHA256: String { readingKey.formalSHA256! }
}

extension BookInfo {
    var fixtureSHA256: String { readingKey.formalSHA256! }
}

func requireStoreProjection(_ projection: UserDataStore.StoreProjection?) throws -> UserDataStore.StoreProjection {
    try XCTUnwrap(projection)
}

extension ReaderSession {
    convenience init(
        service: AppDataService = .shared, activity: ReadingActivityRecorder? = nil,
        settingsStore: ReaderSettingsStore? = nil,
        openSource: (@Sendable (SourceFile, ReaderOpenTrace?, @escaping @Sendable (Double?) -> Void) async throws -> ReadingLease)? = nil,
        restartReading: (@Sendable (String, String?) async throws -> ReadingLease)? = nil,
        readContinuation: (@Sendable (String, UInt64?) async throws -> ReadingResumeContext)? = nil,
        makeListening: ((ReaderSession) -> ListeningSession)? = nil
    ) {
        self.init(
            service: service.reader as any ReaderDataAccess, activity: activity,
            settingsStore: settingsStore ?? ReaderSettingsStore(service: service),
            openSource: openSource, restartReading: restartReading, readContinuation: readContinuation, makeListening: makeListening)
    }
}

extension ReadingActivityRecorder {
    convenience init() {
        self.init(preferences: { await AppDataService.shared.reader.statisticsPreferences() })
    }
}

extension ReaderToolSession {
    convenience init() { self.init(reader: nil, service: AppDataService.shared.reader) }
}
