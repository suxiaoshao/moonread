import Darwin
import Foundation
import MoonreadAI
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import MoonreadLibrary

extension ShelfSourceCoordinator {
    nonisolated private static func aiVolume(_ url: URL) -> UInt64? {
        var status = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { Darwin.lstat($0, &status) } ?? -1 }) == 0 else { return nil }
        return UInt64(status.st_dev)
    }
    nonisolated private static func requirePreparedFile(_ url: URL) throws {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let v = try fresh.resourceValues(forKeys: [.isDirectoryKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard v.isDirectory == true || v.isUbiquitousItem != true || v.ubiquitousItemDownloadingStatus == .current else {
            throw AIToolError("needs_preparation")
        }
    }
    nonisolated private static func aiSnapshot(
        _ url: URL, location: LibraryLocation,
        fileHash: (URL) throws -> String = CloudDocumentHandoff.bytesHash
    ) throws -> AIFileSnapshot {
        var status = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { Darwin.lstat($0, &status) } ?? -1 }) == 0,
            [S_IFDIR, S_IFREG].contains(status.st_mode & S_IFMT)
        else { throw AIToolError("permission_denied") }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let resources = try fresh.resourceValues(forKeys: [.isWritableKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard resources.isWritable == true else { throw AIToolError("permission_denied") }
        let directory = status.st_mode & S_IFMT == S_IFDIR
        guard directory || resources.isUbiquitousItem != true || resources.ubiquitousItemDownloadingStatus == .current else {
            throw AIToolError("needs_preparation")
        }
        let hash = directory ? nil : try fileHash(url)
        var root = url
        for _ in location.path.split(separator: "/") { root.deleteLastPathComponent() }
        return .init(
            shelfID: location.shelfID, path: location.path, root: root.resolvingSymlinksInPath().path, directory: directory, hash: hash)
    }
    nonisolated private static func aiValidateSnapshot(_ url: URL, expected: AIFileSnapshot) throws {
        guard try aiSnapshot(url, location: expected.location) == expected else { throw AIToolError("stale_reference") }
    }
    func aiFileSnapshot(_ location: LibraryLocation) async throws -> AIFileSnapshot {
        let admission = try await reads.admission(requiresUsers: false)
        let root = try rootURL(location, index: admission.index)
        let lane = BlockingWork.serial("moonread.library-file-read", qos: .userInitiated)
        let snapshot = try await lane.run {
            try Self.withLibraryURL(location, root: root) { url in
                try Self.requirePreparedFile(url)
                return try LibraryFileOperations.read(url) { try Self.aiSnapshot($0, location: location) }
            }
        }
        try scope.validate(admission)
        guard try rootURL(location, index: admission.index) == root else { throw ReaderError.SourceChanged }
        return snapshot
    }

    /// Capture the checked directory identity and its actual occupancy in one read.
    func aiDirectoryState(_ location: LibraryLocation) async throws -> (snapshot: AIFileSnapshot, names: Set<String>) {
        let admission = try await reads.admission(requiresUsers: false)
        let root = try rootURL(location, index: admission.index)
        let lane = BlockingWork.serial("moonread.library-file-read", qos: .userInitiated)
        let value = try await lane.run {
            try Self.withLibraryURL(location, root: root) { url in
                try LibraryFileOperations.read(url) { directory in
                    let snapshot = try Self.aiSnapshot(directory, location: location)
                    guard snapshot.directory else { throw AIToolError("stale_reference") }
                    let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
                    guard try Self.aiSnapshot(directory, location: location) == snapshot else { throw AIToolError("stale_reference") }
                    return (snapshot, names)
                }
            }
        }
        try scope.validate(admission)
        guard try rootURL(location, index: admission.index) == root else { throw ReaderError.SourceChanged }
        return value
    }

    func aiCreateLibraryFolder(at parent: AIFileSnapshot, name: String, id: String) async throws -> AIFileExecutionResult {
        _ = try libraryChildPath(parent: parent.path, name: name)
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        var created = false
        do {
            let admission = try await reads.admission(requiresUsers: false)
            let root = try rootURL(parent.location, index: admission.index)
            let lane = BlockingWork.serial("moonread.library-file-write", qos: .userInitiated)
            try await lane.perform {
                var wroteFolder = false
                do {
                    try Self.withLibraryURL(parent.location, root: root) { url in
                        try LibraryFileOperations.write(url) { directory in
                            try Self.aiValidateSnapshot(directory, expected: parent)
                            let target = directory.appendingPathComponent(name, isDirectory: true)
                            guard !FileManager.default.fileExists(atPath: target.path) else { throw LibraryFileError.conflict(name) }
                            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                            wroteFolder = true
                        }
                    }
                } catch {
                    throw AIFileExecutionError(stage: wroteFolder ? .movedButIndexFailed : .notMoved, underlying: error)
                }
            }
            created = true
            try scope.validate(admission)
            try await refreshLibraryShelfAdmitted(parent.shelfID)
            return .init(id: id, stage: .completed)
        } catch let failure as AIFileExecutionError {
            return .init(
                id: id, stage: failure.stage, message: AIRequestError.message(failure.underlying),
                reason: aiFailureReason(failure.underlying))
        } catch {
            return .init(
                id: id, stage: created ? .movedButIndexFailed : .notMoved, message: AIRequestError.message(error),
                reason: aiFailureReason(error))
        }
    }

    func createLibraryFolder(at location: LibraryLocation, name: String) async throws {
        _ = try libraryChildPath(parent: location.path, name: name)
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let admission = try await reads.admission(requiresUsers: false)
        let root = try rootURL(location, index: admission.index)
        let lane = BlockingWork.serial("moonread.library-file-write", qos: .userInitiated)
        try await lane.perform {
            try Self.withLibraryURL(location, root: root) { parent in
                try LibraryFileOperations.createFolder(in: parent, name: name)
            }
        }
        try scope.validate(admission)
        try await refreshLibraryShelfAdmitted(location.shelfID)
    }

    private enum RenameValidation: Sendable {
        case none
        case snapshot(AIFileSnapshot)
        case book(ReadingKey, snapshot: AIFileSnapshot, decoding: String)

        var required: Bool {
            if case .none = self { return false }
            return true
        }

        func validate(_ url: URL) throws {
            switch self {
            case .none: break
            case .snapshot(let expected):
                try ShelfSourceCoordinator.aiValidateSnapshot(url, expected: expected)
            case .book(let key, let expected, let decoding):
                let observed = try ShelfSourceCoordinator.aiSnapshot(url, location: expected.location) { file in
                    let identity: SourceTextIdentity
                    do {
                        identity = try SourceIdentityProbe().identify(filePath: file.path, decoding: decoding)
                    } catch {
                        guard let issue = ReaderError(bridging: error) else { throw error }
                        switch issue {
                        case .Decode, .EmptyBook, .BinaryContent, .TextCapacityExceeded, .GraphemeTooLong:
                            throw ReaderError.SourceChanged
                        default: throw error
                        }
                    }
                    guard ReadingKey.formal(sha256: identity.contentSha256) == key else {
                        throw ReaderError.SourceChanged
                    }
                    return identity.rawSha256
                }
                guard observed == expected else { throw ReaderError.SourceChanged }
            }
        }
    }

    func renameLibraryItem(_ entry: LibraryEntry, name: String, replace: Bool, expected: AIFileSnapshot? = nil) async throws {
        try await performLibraryMove(
            entry, to: entry.parent, name: name, replace: replace,
            renameValidation: expected.map(RenameValidation.snapshot) ?? .none)
    }

    /// Resolve the live file's decoding by raw bytes; the coordinated move then
    /// proves both those bytes and the preview's normalized reading identity.
    func renameLibraryBook(
        _ entry: MetadataExchangeFile, name: String, expected key: ReadingKey,
        configuration: UUID, lease: DataSessionLease, deletionToken: UUID?
    ) async throws {
        guard configuration == scope.configuration else { throw ReadingDataError.changed }
        guard case .formal(let sha) = key else { throw ReaderError.SourceChanged }
        let snapshot = try await aiFileSnapshot(.init(shelfID: entry.shelfId, path: entry.relativePath))
        guard !snapshot.directory, let hash = snapshot.hash else { throw ReaderError.SourceChanged }
        let service = try reads.facade.requireService()
        let decoding = try await service.importer.resolveSourceDecoding(rawSHA: hash)
        try await userDataGate.acquireCancellable()
        defer { userDataGate.release() }
        try Task.checkCancellation()
        guard configuration == scope.configuration, !scope.changing, lease == scope.index?.lease else { throw ReadingDataError.changed }
        guard deletionToken == service.deletionTokens.token(for: sha) else { throw MetadataRenameAdmissionError.deleted }
        let current: SourceFileLocation
        do { current = try await reads.admission(requiresUsers: false).index.sourceFileLocation(fileId: entry.id) } catch DataError.notFound
        {
            throw ReaderError.SourceChanged
        }
        guard !current.directory, current.shelfId == entry.shelfId, current.relativePath == entry.relativePath else {
            throw ReaderError.SourceChanged
        }
        let source = MoveSource(
            id: entry.id, shelfId: entry.shelfId, relativePath: entry.relativePath,
            name: entry.name, directory: false)
        try await performLibraryMove(
            source, to: .init(shelfID: entry.shelfId, path: entry.parentPath), name: name, replace: false,
            renameValidation: .book(key, snapshot: snapshot, decoding: decoding))
    }

    func moveLibraryItem(_ entry: LibraryEntry, to destination: LibraryLocation, name: String? = nil, replace: Bool) async throws {
        try await performLibraryMove(entry, to: destination, name: name, replace: replace)
    }
    private func aiFailureReason(_ error: Error) -> AIFileFailureReason {
        if let tool = error as? AIToolError {
            if tool.code == "stale_reference" { return .changed }
            if tool.code == "permission_denied" { return .permission }
        }
        if case LibraryFileError.conflict = error { return .occupied }
        if ReaderError(bridging: error) == .SourceChanged { return .changed }
        return .other
    }
    func aiMoveLibraryItem(_ entry: LibraryEntry, to destination: LibraryLocation, name: String, check: AIFileMoveCheck) async
        -> AIFileExecutionResult
    {
        do {
            try await performLibraryMove(entry, to: destination, name: name, replace: false, check: check)
            return .init(id: entry.id, stage: .completed)
        } catch let error as AIFileExecutionError {
            return .init(
                id: entry.id, stage: error.stage, message: AIRequestError.message(error.underlying),
                reason: aiFailureReason(error.underlying))
        } catch { return .init(id: entry.id, stage: .notMoved, message: AIRequestError.message(error), reason: aiFailureReason(error)) }
    }
    private struct MoveSource: Sendable {
        let id: String
        let shelfId: String
        let relativePath: String
        let name: String
        let directory: Bool
        var location: LibraryLocation { .init(shelfID: shelfId, path: relativePath) }
    }
    private func performLibraryMove(
        _ entry: LibraryEntry, to destination: LibraryLocation, name: String? = nil, replace: Bool, check: AIFileMoveCheck? = nil,
        renameValidation: RenameValidation = .none
    ) async throws {
        try await performLibraryMove(
            MoveSource(
                id: entry.id, shelfId: entry.shelfId, relativePath: entry.relativePath,
                name: entry.name, directory: entry.directory),
            to: destination, name: name, replace: replace, check: check, renameValidation: renameValidation)
    }
    private func performLibraryMove(
        _ entry: MoveSource, to destination: LibraryLocation, name: String?, replace: Bool, check: AIFileMoveCheck? = nil,
        renameValidation: RenameValidation = .none
    ) async throws {
        var stage: AIFileExecutionStage = .notMoved
        do {
            let target = try libraryChildPath(parent: destination.path, name: name ?? entry.name)
            if entry.shelfId == destination.shelfID {
                if target == entry.relativePath { return }
                if destination.path == entry.relativePath || destination.path.hasPrefix(entry.relativePath + "/") {
                    throw LibraryFileError.invalidDestination
                }
            }
            try await fileMutations.acquireCancellable()
            defer { fileMutations.release() }
            let admission = try await reads.admission(requiresUsers: false)
            let core = admission.index
            let children = try core.sourceFiles(shelfId: entry.shelfId)
            let affected = Set(children.filter { $0.id == entry.id || $0.relativePath.hasPrefix(entry.relativePath + "/") }.map(\.id))
            let service = try reads.facade.requireService()
            await imports.pauseFileImports(affected)
            try scope.validate(admission)
            let current = try core.sourceFileLocation(fileId: entry.id)
            guard current.shelfId == entry.shelfId, current.relativePath == entry.relativePath else { throw ReaderError.SourceChanged }
            let sourceRoot = try rootURL(entry.location, index: core)
            let destinationRoot = try rootURL(destination, index: core)
            libraryScans[entry.shelfId] = UUID()
            libraryScans[destination.shelfID] = UUID()
            let lane = BlockingWork.serial("moonread.library-file-move", qos: .userInitiated)
            try await lane.perform {
                var stage: AIFileExecutionStage = .notMoved
                do {
                    try Self.withLibraryURL(entry.location, root: sourceRoot) { source in
                        if check != nil || renameValidation.required { try Self.requirePreparedFile(source) }
                        try Self.withLibraryURL(destination, root: destinationRoot) { parent in
                            try LibraryFileOperations.move(
                                source, into: parent, name: name ?? entry.name, directory: entry.directory, replace: replace,
                                validate: { from, coordinatedParent in
                                    try renameValidation.validate(from)
                                    if let check {
                                        try Self.aiValidateSnapshot(from, expected: check.source)
                                        try Self.aiValidateSnapshot(from.deletingLastPathComponent(), expected: check.sourceParent)
                                        try Self.aiValidateSnapshot(coordinatedParent, expected: check.destination)
                                    }
                                },
                                requiresCopy: { from, coordinatedParent in
                                    check != nil
                                        && (entry.shelfId != destination.shelfID || Self.aiVolume(from) != Self.aiVolume(coordinatedParent))
                                },
                                validateCopy: { from, to in
                                    guard let check, let expectedHash = check.source.hash,
                                        try CloudDocumentHandoff.bytesHash(to) == expectedHash
                                    else { throw ReaderError.SourceChanged }
                                    try Self.aiValidateSnapshot(from, expected: check.source)
                                },
                                progress: { progress in
                                    stage =
                                        switch progress {
                                        case .uncertain: .uncertain
                                        case .copiedSourceRemains: .copiedSourceRemains
                                        case .moved: .movedButIndexFailed
                                        }
                                }
                            )
                        }
                    }
                } catch {
                    if check != nil || renameValidation.required { throw AIFileExecutionError(stage: stage, underlying: error) }
                    throw error
                }
            }
            stage = .movedButIndexFailed
            try scope.validate(admission)
            try core.relocateLibraryEntry(fileId: entry.id, targetShelf: destination.shelfID, targetPath: target)
            try await refreshLibraryShelfAdmitted(entry.shelfId)
            if destination.shelfID != entry.shelfId { try await refreshLibraryShelfAdmitted(destination.shelfID) }
        } catch let outcome as AIFileExecutionError {
            throw outcome
        } catch {
            if check != nil || renameValidation.required { throw AIFileExecutionError(stage: stage, underlying: error) }
            throw error
        }
    }

    @discardableResult
    func deleteLibraryItem(_ entry: LibraryEntry, permanently: Bool = false) async throws -> LibraryDeletionResult {
        let root = try await prepareLibraryDeletion(entry)
        let deletion = libraryDeletion
        try await LibraryFileOperations.delete(entry.location, root: root, permanently: permanently, perform: deletion)
        // A scan started during deletion loses admission before the final scan.
        await fileMutations.acquire()
        libraryScans[entry.shelfId] = UUID()
        fileMutations.release()
        do {
            guard try await reads.admission(requiresUsers: false).index.libraryShelves().contains(where: { $0.id == entry.shelfId }) else {
                return .init()
            }
            try await scanLibraryShelf(entry.shelfId)
            return .init()
        } catch { return .init(refreshError: error) }
    }

    private func prepareLibraryDeletion(_ entry: LibraryEntry) async throws -> URL {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let admission = try await reads.admission(requiresUsers: false)
        let core = admission.index
        let current = try core.sourceFileLocation(fileId: entry.id)
        guard current.shelfId == entry.shelfId, current.relativePath == entry.relativePath,
            !entry.relativePath.isEmpty
        else { throw LibraryFileError.invalidDestination }
        let children = try core.sourceFiles(shelfId: entry.shelfId)
        let affected = Set(children.filter { $0.id == entry.id || $0.relativePath.hasPrefix(entry.relativePath + "/") }.map(\.id))
        let service = try reads.facade.requireService()
        await imports.pauseFileImports(affected)
        try scope.validate(admission)
        let root = try rootURL(entry.location, index: core)
        // Invalidate before suspending: a pre-delete scan must not publish while IO waits.
        libraryScans[entry.shelfId] = UUID()
        return root
    }

    private enum CopySource: Sendable {
        case file(URL)
        case shelf(LibraryLocation, root: URL)

        var name: String {
            switch self {
            case .file(let url): url.lastPathComponent
            case .shelf(let location, _): (location.path as NSString).lastPathComponent
            }
        }

        func withURL<Value>(_ operation: (URL) throws -> Value) throws -> Value {
            switch self {
            case .file(let url):
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                return try operation(url)
            case .shelf(let location, let root):
                return try ShelfSourceCoordinator.withLibraryURL(location, root: root, operation: operation)
            }
        }
    }

    private func receiveLibraryFileID(_ source: CopySource, at destination: LibraryLocation, replace: Bool) async throws -> String {
        let name = source.name
        guard destination.shelfID == "builtin", (name as NSString).pathExtension.lowercased() == "txt" else {
            throw LibraryFileError.unsupportedFile
        }
        let relative = try libraryChildPath(parent: destination.path, name: name)
        let admission = try await reads.admission(requiresUsers: false)
        let root = try rootURL(destination, index: admission.index)
        let lane = BlockingWork.serial("moonread.library-file-copy", qos: .userInitiated)
        try await lane.perform {
            try source.withURL { url in
                try Self.withLibraryURL(destination, root: root) { parent in
                    try LibraryFileOperations.copyForImport(url, into: parent, name: name, replace: replace)
                }
            }
        }
        try scope.validate(admission)
        if cloudLibraryRoot == nil {
            cloudLibraryCheckNeeded = true
            cloudLibraryRetryAfterImport = true
        }
        try await refreshLibraryShelfAdmitted("builtin")
        guard let entry = try admission.index.sourceFiles(shelfId: destination.shelfID).first(where: { $0.relativePath == relative }) else {
            throw ReaderError.NotFound
        }
        return entry.id
    }

    func receiveLibraryFile(_ source: URL, at destination: LibraryLocation, replace: Bool) async throws -> LibraryEntry {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let id = try await receiveLibraryFileID(.file(source), at: destination, replace: replace)
        return try await reads.run { try $0.libraryEntry(fileID: id) }
    }

    func copyToBuiltin(_ entry: LibraryEntry, replace: Bool) async throws -> LibraryEntry {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let index = try await reads.admission(requiresUsers: false).index
        let root = try rootURL(entry.location, index: index)
        let id = try await receiveLibraryFileID(
            .shelf(entry.location, root: root), at: LibraryLocation(shelfID: "builtin"), replace: replace)
        return try await reads.run { try $0.libraryEntry(fileID: id) }
    }

    func exportLibraryFiles(_ entries: [LibraryEntry]) async throws -> ShareFiles {
        let admission = try await reads.admission(requiresUsers: false)
        let roots = try entries.map { try rootURL($0.location, index: admission.index) }
        let lane = BlockingWork.serial("moonread.library-file-export", qos: .userInitiated)
        let result = try await lane.run {
            try ShareFiles { directory in
                try zip(entries, roots).map { entry, root in
                    let targetDirectory = directory.appendingPathComponent(entry.id)
                    try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
                    let target = targetDirectory.appendingPathComponent(entry.name)
                    try Self.withLibraryURL(entry.location, root: root) { url in
                        try LibraryFileOperations.read(url) { try FileManager.default.copyItem(at: $0, to: target) }
                    }
                    return target
                }
            }
        }
        try scope.validate(admission)
        return result
    }

    private func rootURL(_ location: LibraryLocation, index: ReaderIndex) throws -> URL {
        try resolveShelf(index.libraryShelf(location.shelfID), index: index)
    }

    private nonisolated static func withLibraryURL<T>(_ location: LibraryLocation, root: URL, operation: (URL) throws -> T) throws -> T {
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        return try operation(LibraryFileOperations.url(location, root: root))
    }
}
