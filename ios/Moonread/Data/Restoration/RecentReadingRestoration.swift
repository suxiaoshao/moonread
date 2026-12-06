import CryptoKit
import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadLibrary
import Synchronization

extension SourceFileSnapshot {
    var name: String { (relativePath as NSString).lastPathComponent }
    var title: String { (name as NSString).deletingPathExtension }
}

/// Limits apply to content keys, not every historical position or file in the library.
enum RecentRestorationPolicy {
    static let recentKeyLimit = 10
    static let candidatesPerKey = 3
    static let automaticDownloadByteLimit: UInt64 = 50_000_000

    struct Candidate: Sendable {
        let file: SourceFileSnapshot
        let shelf: LibraryShelf
    }
    private static func matching(hint: PositionSourceHint, files: [Candidate]) -> [Candidate] {
        guard hint.isValid else { return [] }
        let exact = files.filter { candidate in
            let scope: Bool
            switch hint.source_kind {
            // The managed shelf may switch between local and iCloud on a new
            // device; external roots never participate in its exact-path match.
            case .managedICloud, .managedLocal: scope = candidate.shelf.builtin
            case .external: scope = !candidate.shelf.builtin
            }
            return scope && candidate.file.relativePath == hint.relative_path
        }
        let selected: [Candidate]
        if !exact.isEmpty {
            selected = exact
        } else if let size = hint.byte_size {
            selected = files.filter { $0.file.name == hint.file_name && $0.file.size == size }
        } else {
            return []
        }
        // Do not silently truncate an ambiguous set then download arbitrary files.
        guard selected.count <= candidatesPerKey else { return [] }
        return selected
    }
    static func canAutomaticallyDownload(hint: PositionSourceHint, candidate: Candidate, files: [Candidate]) -> Bool {
        let matches = matching(hint: hint, files: files)
        return matches.count == 1 && matches.first?.file.id == candidate.file.id && candidate.shelf.location == "icloud"
            && candidate.file.size <= automaticDownloadByteLimit && hint.byte_size.map { $0 <= automaticDownloadByteLimit } == true
    }
    static func candidates(hint: PositionSourceHint, files: [Candidate]) -> [Candidate] {
        matching(hint: hint, files: files).filter { candidate in
            if !candidate.file.needsDownload { return true }
            return canAutomaticallyDownload(hint: hint, candidate: candidate, files: files)
        }.sorted { $0.file.id < $1.file.id }
    }
}

/// Owns only disposable cache work. It never calls a user-data API, makes a
/// reading lease, publishes a draft association, or changes the preferred source.
final class RecentRestorationWork: @unchecked Sendable {
    struct Result: Sendable {
        let bookID: String
        let sourceSize: UInt64
        let modified: Date?
        let decoding: String
    }
    let fileID: String
    private let core: ReaderIndex
    private let candidate: RecentRestorationPolicy.Candidate
    private let contentKey: String
    private let mayDownload: Bool
    private let read = SourceDecodingRead()
    private let lane = BlockingWork.serial("moonread.restoration", qos: .utility)
    private let imports: ImportCoordinator
    private let lock = NSLock()
    private var cancelled = false
    private var control: ImportControl?

    init(core: ReaderIndex, candidate: RecentRestorationPolicy.Candidate, contentKey: String, mayDownload: Bool, imports: ImportCoordinator)
    {
        self.core = core
        self.candidate = candidate
        self.contentKey = contentKey
        fileID = candidate.file.id
        self.mayDownload = mayDownload
        self.imports = imports
    }
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() {
        let current = lock.withLock {
            cancelled = true
            return control
        }
        read.cancel()
        current?.pause()
    }
    func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
    func run() async throws -> Result {
        try await withTaskCancellationHandler {
            try await Task.detached(executorPreference: lane, priority: .utility) { [self] in try await prepare() }.value
        } onCancel: {
            cancel()
        }
    }
    private func prepare() async throws -> Result {
        try checkCancellation()
        let source = try ProtectedFileAccess.Source(bookmark: Data(candidate.shelf.bookmark), relativePath: candidate.file.relativePath)
        defer { withExtendedLifetime(source) {} }
        try source.validateRestoration()
        let file = source.url
        let availability = try file.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if availability.isUbiquitousItem == true, availability.ubiquitousItemDownloadingStatus != .current, !mayDownload {
            throw ReaderError.NotFound
        }
        let raw = try await read.hash(at: file)
        guard raw.size == candidate.file.size, raw.modifiedMilliseconds == candidate.file.modified else { throw ReaderError.SourceChanged }
        let decoding = try await imports.prepareSourceDecoding(raw: raw)
        let identity = try await read.identify(at: file, raw: raw, decoding: decoding)
        guard identity.contentSha256 == contentKey else { throw ReaderError.NotFound }
        return try await read.coordinate(at: file) { [self] url in
            try checkCancellation()
            try source.validateRestoration(url)
            let before = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard before.fileSize.map(UInt64.init) == raw.size, before.contentModificationDate == raw.modified else {
                throw ReaderError.SourceChanged
            }
            try checkCancellation()
            let task = try core.createRestorationImport(title: candidate.file.title)
            lock.withLock { control = task }
            defer {
                try? core.discardRestorationImport(control: task)
                lock.withLock { control = nil }
            }
            try checkCancellation()
            guard try core.hashImportSource(control: task, filePath: url.path) == raw.sha else { throw ReaderError.SourceChanged }
            let key = SourceContentKey(rawSha256: identity.rawSha256, decoding: decoding)
            try core.validateImportSource(control: task, key: key)
            let preparedID: String
            if let cached = try core.sourceBook(key: key), cached.readingKey == .formal(sha256: contentKey) {
                try core.reuseImport(control: task, existingId: cached.id)
                preparedID = cached.id
            } else {
                try core.streamImport(
                    control: task, filePath: url.path, expectedRawSha256: identity.rawSha256,
                    encodingOverride: decoding == "auto" ? nil : decoding)
                preparedID = try core.finishImport(control: task)
            }
            try checkCancellation()
            // An unrelated cold-start reclaim may already have removed a
            // completed alias. Validate canonical text, not that alias.
            let canonical = try core.textIdForSha(sha: contentKey)
            let after = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard preparedID == canonical,
                before.fileSize == after.fileSize, before.contentModificationDate == after.contentModificationDate
            else { throw ReaderError.SourceChanged }
            // Canonical text, not the unpublished draft/alias.
            return Result(
                bookID: canonical, sourceSize: identity.sourceBytes,
                modified: after.contentModificationDate, decoding: decoding)
        }
    }
    func validateResult(_ result: Result) async throws {
        try await Task.detached(executorPreference: lane, priority: .utility) { [self] in
            try checkCancellation()
            let source = try ProtectedFileAccess.Source(bookmark: Data(candidate.shelf.bookmark), relativePath: candidate.file.relativePath)
            defer { withExtendedLifetime(source) {} }
            try source.validateRestoration()
            var file = source.url
            file.removeAllCachedResourceValues()
            let current = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard current.fileSize.map(UInt64.init) == result.sourceSize, current.contentModificationDate == result.modified else {
                throw ReaderError.SourceChanged
            }
        }.value
    }
}

extension Notification.Name { static let recentReadingRestored = Notification.Name("Moonread.recentReadingRestored") }

/// Synchronous invalidation shared by launch, open and deletion.
final class RestorationHandle: Sendable {
    private struct State {
        var generation = UUID()
        var work: RecentRestorationWork?
        var task: Task<Void, Never>?
    }
    private let state = Mutex(State())

    var generation: UUID { state.withLock { $0.generation } }

    #if DEBUG
        var workCancelled: Bool { state.withLock { $0.work }?.isCancelled == true }
    #endif

    func setTask(_ task: Task<Void, Never>?) { state.withLock { $0.task = task } }

    func setWork(_ work: RecentRestorationWork) { state.withLock { $0.work = work } }
    func clearWork() { state.withLock { $0.work = nil } }

    func cancel() {
        let (work, task) = state.withLock {
            $0.generation = UUID()
            return ($0.work, $0.task)
        }
        work?.cancel()
        task?.cancel()
    }

    func cancelCurrentWork() { state.withLock { $0.work }?.cancel() }

    func cancel(fileID: String) {
        let work = state.withLock { $0.work?.fileID == fileID ? $0.work : nil }
        work?.cancel()
    }
}

actor RestorationScheduler {
    private nonisolated let executor = BlockingActorExecutor("moonread.data.restoration", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    private let reads: ScopedReads
    private let imports: ImportCoordinator
    private let readerGate: ReadingWorkGate
    private let handle: RestorationHandle
    private var task: Task<Void, Never>?
    private var requested = false
    private var attempts: [String: String] = [:]
    private var beforeRead: (@Sendable (String) async -> Void)?
    private var beforeCommit: (@Sendable () async -> Void)?

    init(reads: ScopedReads, imports: ImportCoordinator, readerGate: ReadingWorkGate, handle: RestorationHandle) {
        self.reads = reads
        self.imports = imports
        self.readerGate = readerGate
        self.handle = handle
    }

    private var active: Bool {
        #if DEBUG
            if let fixtureActive, !fixtureActive { return false }
        #endif
        return imports.appActive && !reads.scope.changing
    }

    nonisolated func requestSchedule() { Task { await schedule() } }

    func schedule(retry: Bool = false) {
        if retry { attempts.removeAll() }
        requested = true
        guard active, task == nil else { return }
        let next = Task { [weak self] in await self?.run() ?? () }
        task = next
        handle.setTask(next)
    }

    func resetAttempts() { attempts.removeAll() }
    func waitIdle() async { await task?.value }

    #if DEBUG
        private var fixtureActive: Bool?

        func setFixtureHooks(
            active: Bool, beforeRead: (@Sendable (String) async -> Void)? = nil,
            beforeCommit: (@Sendable () async -> Void)? = nil
        ) {
            fixtureActive = active
            self.beforeRead = beforeRead
            self.beforeCommit = beforeCommit
        }

        func stopFixtureFollowUp() { requested = false }
    #endif

    private func run() async {
        defer {
            handle.clearWork()
            task = nil
            handle.setTask(nil)
            if requested && active { schedule() }
        }
        repeat {
            requested = false
            do { try await restoreRecentReadingPass() } catch
            { /* Missing/unsupported records and files stay untouched; only metadata changes or explicit refresh retry. */  }
        } while requested && active && !Task.isCancelled
    }

    private func restorationCandidates(_ core: ReaderIndex) throws -> [RecentRestorationPolicy.Candidate] {
        let roots = Dictionary(uniqueKeysWithValues: try core.libraryShelves().filter { $0.error == nil }.map { ($0.id, $0) })
        return try core.sourceFileSnapshots(fileId: nil).compactMap { file in
            guard let shelf = roots[file.shelfId] else { return nil }
            return RecentRestorationPolicy.Candidate(file: file, shelf: shelf)
        }
    }
    private func restorationCandidate(_ id: String, index: ReaderIndex) throws -> RecentRestorationPolicy.Candidate? {
        guard let file = try index.sourceFileSnapshots(fileId: id).first,
            let shelf = try index.libraryShelves().first(where: { $0.id == file.shelfId && $0.error == nil })
        else { return nil }
        return .init(file: file, shelf: shelf)
    }
    private func restorationFingerprint(
        _ files: [RecentRestorationPolicy.Candidate], position: ReadingPositionRows.RestorationPosition, decodings: SourceDecodingSnapshot
    ) -> String {
        var hash = SHA256()
        hash.update(data: Data(position.token.utf8))
        // A newly synced decoding can make an earlier failed candidate readable.
        // Repeated imports of the same winners still perform no additional I/O.
        for key in decodings.values.keys.sorted() {
            guard let value = decodings.values[key] else { continue }
            for text in [key, String(value.updated), value.token] {
                hash.update(data: Data(text.utf8))
                hash.update(data: Data([0]))
            }
        }
        for key in decodings.blocked.sorted() {
            hash.update(data: Data(key.utf8))
            hash.update(data: Data([0]))
        }
        for candidate in files.sorted(by: { $0.file.id < $1.file.id }) {
            let f = candidate.file
            for text in [
                f.id, f.shelfId, f.relativePath, f.bookId ?? "", String(f.size), String(f.modified),
                String(f.needsDownload), candidate.file.decoding, candidate.shelf.location,
            ] {
                hash.update(data: Data(text.utf8))
                hash.update(data: Data([0]))
            }
            hash.update(data: Data(candidate.shelf.bookmark))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func restoreRecentReadingPass() async throws {
        let service = try reads.facade.requireService()
        let admission = try await reads.admission()
        let core = admission.index
        let generation = handle.generation
        let limit = RecentRestorationPolicy.recentKeyLimit
        let decodings = try core.sourceDecodings()
        let positions = try core.recentRestorationPositions(limit: limit)
        func stillSelected(_ position: ReadingPositionRows.RestorationPosition) throws -> Bool {
            try core.recentRestorationPositions(limit: limit).contains(position)
        }
        let keys = Set(positions.map(\.contentKey))
        attempts = attempts.filter { keys.contains($0.key) }
        let all = try restorationCandidates(core)
        for position in positions {
            try Task.checkCancellation()
            guard active, let hint = position.hint else { continue }
            if let id = try? core.textIdForSha(sha: position.contentKey), all.contains(where: { $0.file.bookId == id }) { continue }
            let candidates = RecentRestorationPolicy.candidates(hint: hint, files: all)
            let fingerprint = restorationFingerprint(candidates, position: position, decodings: decodings)
            guard attempts[position.contentKey] != fingerprint else { continue }
            var interrupted = false
            for candidate in candidates {
                try Task.checkCancellation()
                try await readerGate.waitUntilIdle(background: false)
                try Task.checkCancellation()
                guard active, generation == handle.generation, try stillSelected(position) else {
                    interrupted = true
                    break
                }
                let work = RecentRestorationWork(
                    core: core, candidate: candidate, contentKey: position.contentKey,
                    mayDownload: RecentRestorationPolicy.canAutomaticallyDownload(hint: hint, candidate: candidate, files: all),
                    imports: imports)
                handle.setWork(work)
                do {
                    if let beforeRead { await beforeRead(candidate.file.id) }
                    let result = try await service.withReadingIdleWork(cancel: { work.cancel() }) { try await work.run() }
                    try Task.checkCancellation()
                    try work.checkCancellation()
                    if let beforeCommit { await beforeCommit() }
                    try Task.checkCancellation()
                    try work.checkCancellation()
                    try await work.validateResult(result)
                    let linked = try imports.withSourceAdmission {
                        guard active else { return false }
                        return try readerGate.withSourcesFrozen { foreground, sources in
                            guard !foreground, !sources.values.contains(candidate.file.id) else { return false }
                            return try reads.scope.withCurrentIndex(admission) { index in
                                guard !work.isCancelled, generation == handle.generation, try stillSelected(position),
                                    let fresh = try restorationCandidate(candidate.file.id, index: index),
                                    restorationFingerprint([fresh], position: position, decodings: decodings)
                                        == restorationFingerprint([candidate], position: position, decodings: decodings)
                                else { return false }
                                return try index.linkRestoredLibraryFile(
                                    file: candidate.file, decoding: result.decoding, bookId: result.bookID,
                                    contentSha256: position.contentKey)
                            }
                        }
                    }
                    guard linked else {
                        interrupted = true
                        break
                    }
                    NotificationCenter.default.post(name: .recentReadingRestored, object: nil)
                    break
                } catch is CancellationError {
                    if !Task.isCancelled { requested = true }
                    interrupted = true
                    break
                } catch {
                    if Task.isCancelled || work.isCancelled {
                        if !Task.isCancelled { requested = true }
                        interrupted = true
                        break
                    }
                    // Wrong text/decoding/provider errors do not broaden the admitted set.
                }
                handle.clearWork()
            }
            handle.clearWork()
            if !interrupted { attempts[position.contentKey] = fingerprint }
        }
    }
}

extension ReaderDataCoordinator {
    func positionSourceHint(_ id: String, index: ReaderIndex) -> PositionSourceHint? {
        guard let fileID = readingWork.sourceFileID(for: id), let file = try? index.sourceFileSnapshots(fileId: fileID).first,
            let shelf = try? index.libraryShelf(file.shelfId)
        else { return nil }
        let kind: PositionSourceHint.Kind = shelf.builtin ? (shelf.location == "icloud" ? .managedICloud : .managedLocal) : .external
        let actual = (try? index.importSourceByteCount(bookId: id)) ?? 0
        let size = actual > 0 ? actual : file.size
        return PositionSourceHint(
            source_kind: kind, relative_path: file.relativePath, file_name: file.name, byte_size: size > 0 ? size : nil,
            decoding: file.decoding)
    }
}
