import CryptoKit
import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadLibrary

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
    private let service: AppDataService
    private let lock = NSLock()
    private var cancelled = false
    private var control: ImportControl?

    init(core: ReaderIndex, candidate: RecentRestorationPolicy.Candidate, contentKey: String, mayDownload: Bool, service: AppDataService) {
        self.core = core
        self.candidate = candidate
        self.contentKey = contentKey
        fileID = candidate.file.id
        self.mayDownload = mayDownload
        self.service = service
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
        let decoding = try await service.prepareSourceDecoding(raw: raw)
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

extension AppDataService {
    func positionSourceHint(_ id: String) -> PositionSourceHint? {
        guard let fileID = readingWork.sourceFileID(for: id), let file = try? indexStore().sourceFileSnapshots(fileId: fileID).first,
            let shelf = try? libraryShelf(file.shelfId)
        else { return nil }
        let kind: PositionSourceHint.Kind = shelf.builtin ? (shelf.location == "icloud" ? .managedICloud : .managedLocal) : .external
        let actual = (try? indexStore().importSourceByteCount(bookId: id)) ?? 0
        let size = actual > 0 ? actual : file.size
        return PositionSourceHint(
            source_kind: kind, relative_path: file.relativePath, file_name: file.name, byte_size: size > 0 ? size : nil,
            decoding: file.decoding)
    }
}

extension Notification.Name { static let recentReadingRestored = Notification.Name("Moonread.recentReadingRestored") }

extension AppDataService {
    func scheduleRecentRestoration(retry: Bool = false) {
        if retry { recentRestorationAttempts.removeAll() }
        recentRestorationRequested = true
        guard recentRestorationActive, recentRestorationTask == nil else { return }
        recentRestorationTask = Task { [weak self] in
            guard let self else { return }
            await self.runRecentRestoration()
        }
    }
    func cancelRecentRestoration() {
        recentRestorationGeneration = UUID()
        recentRestorationWork?.cancel()
        recentRestorationTask?.cancel()
    }
    func waitForRecentRestoration() async { await recentRestorationTask?.value }
    private func runRecentRestoration() async {
        defer {
            recentRestorationWork = nil
            recentRestorationTask = nil
            if recentRestorationRequested && recentRestorationActive { scheduleRecentRestoration() }
        }
        repeat {
            recentRestorationRequested = false
            do { try await restoreRecentReadingPass() } catch
            { /* Missing/unsupported records and files stay untouched; only metadata changes or explicit refresh retry. */  }
        } while recentRestorationRequested && recentRestorationActive && !Task.isCancelled
    }
    private func restorationCandidates() throws -> [RecentRestorationPolicy.Candidate] {
        let core = try indexStore()
        let roots = Dictionary(uniqueKeysWithValues: try shelves().filter { $0.error == nil }.map { ($0.id, $0) })
        return try core.sourceFileSnapshots(fileId: nil).compactMap { file in
            guard let shelf = roots[file.shelfId] else { return nil }
            return RecentRestorationPolicy.Candidate(file: file, shelf: shelf)
        }
    }
    private func restorationCandidate(_ id: String) throws -> RecentRestorationPolicy.Candidate? {
        guard let file = try indexStore().sourceFileSnapshots(fileId: id).first,
            let shelf = try shelves().first(where: { $0.id == file.shelfId && $0.error == nil })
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
        let core = try relationalUserIndex()
        let generation = recentRestorationGeneration
        let limit = RecentRestorationPolicy.recentKeyLimit
        let decodings = try currentSourceDecodings()
        let positions = try core.recentRestorationPositions(limit: limit)
        func stillSelected(_ position: ReadingPositionRows.RestorationPosition) throws -> Bool {
            try core.recentRestorationPositions(limit: limit).contains(position)
        }
        let keys = Set(positions.map(\.contentKey))
        recentRestorationAttempts = recentRestorationAttempts.filter { keys.contains($0.key) }
        let all = try restorationCandidates()
        for position in positions {
            try Task.checkCancellation()
            guard recentRestorationActive, let hint = position.hint else { continue }
            if let id = try? core.textIdForSha(sha: position.contentKey), all.contains(where: { $0.file.bookId == id }) { continue }
            let candidates = RecentRestorationPolicy.candidates(hint: hint, files: all)
            let fingerprint = restorationFingerprint(candidates, position: position, decodings: decodings)
            guard recentRestorationAttempts[position.contentKey] != fingerprint else { continue }
            var interrupted = false
            for candidate in candidates {
                try Task.checkCancellation()
                try await waitForReadingIdle()
                try Task.checkCancellation()
                guard recentRestorationActive, generation == recentRestorationGeneration, try stillSelected(position) else {
                    interrupted = true
                    break
                }
                let work = RecentRestorationWork(
                    core: core, candidate: candidate, contentKey: position.contentKey,
                    mayDownload: RecentRestorationPolicy.canAutomaticallyDownload(hint: hint, candidate: candidate, files: all),
                    service: self)
                recentRestorationWork = work
                do {
                    if let recentRestorationBeforeRead { await recentRestorationBeforeRead(candidate.file.id) }
                    let result = try await withReadingIdleWork(cancel: { work.cancel() }) { try await work.run() }
                    try Task.checkCancellation()
                    try work.checkCancellation()
                    if let recentRestorationBeforeCommit { await recentRestorationBeforeCommit() }
                    try Task.checkCancellation()
                    try work.checkCancellation()
                    try await work.validateResult(result)
                    guard recentRestorationActive, !work.isCancelled, generation == recentRestorationGeneration,
                        try stillSelected(position),
                        !readingWork.isReadingSource(candidate.file.id),
                        identityMayRun(),
                        let fresh = try restorationCandidate(candidate.file.id),
                        restorationFingerprint([fresh], position: position, decodings: decodings)
                            == restorationFingerprint([candidate], position: position, decodings: decodings)
                    else {
                        interrupted = true
                        break
                    }
                    guard
                        try core.linkRestoredLibraryFile(
                            file: candidate.file, decoding: result.decoding, bookId: result.bookID, contentSha256: position.contentKey)
                    else {
                        interrupted = true
                        break
                    }
                    NotificationCenter.default.post(name: .recentReadingRestored, object: nil)
                    break
                } catch is CancellationError {
                    if !Task.isCancelled { recentRestorationRequested = true }
                    interrupted = true
                    break
                } catch {
                    if Task.isCancelled || work.isCancelled {
                        if !Task.isCancelled { recentRestorationRequested = true }
                        interrupted = true
                        break
                    }
                    // Wrong text/decoding/provider errors do not broaden the admitted set.
                }
                recentRestorationWork = nil
            }
            recentRestorationWork = nil
            if !interrupted { recentRestorationAttempts[position.contentKey] = fingerprint }
        }
    }
}
