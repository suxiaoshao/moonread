import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import MoonreadLibrary
import MoonreadReader
import MoonreadSettings

extension BackupCoordinator {
    func readingDataInventory() async throws -> ReadingDataInventory {
        let admission = try await reads.admission()
        let inventory = try await admission.index.readingDataInventory()
        var value = try await BlockingWork.background.run {
            try Self.describeReadingData(inventory, index: admission.index)
        }
        guard admission.configuration == scope.configuration else { throw ReadingDataError.changed }
        try scope.validate(admission)
        value.configuration = admission.configuration
        return value
    }

    private nonisolated static func describeReadingData(_ inventory: ReadingDataInventory, index core: ReaderIndex) throws
        -> ReadingDataInventory
    {
        var value = inventory
        for i in value.items.indices {
            let key = value.items[i].id
            do {
                if let source = try core.sourceFilesForSha(sha: key).first {
                    value.items[i].title = source.title
                    value.items[i].linked = true
                    if value.items[i].sourceHint == nil {
                        let shelf = try core.libraryShelf(source.shelfId)
                        value.items[i].sourceHint = PositionSourceHint(
                            source_kind: shelf.builtin ? (shelf.location == "icloud" ? .managedICloud : .managedLocal) : .external,
                            relative_path: source.relativePath, file_name: source.name, byte_size: source.size, decoding: source.decoding)
                    }
                }
                if let offset = value.items[i].positionUtf8 {
                    value.items[i].percentage = try core.readingDataPercentage(sha: key, offset: offset)
                }
            } catch {
                value.diagnostics.append(.init(bookKey: key, title: value.items[i].title, recordType: "source", reason: .readFailure))
                value.unsupported += 1
            }
        }
        for i in value.diagnostics.indices {
            guard let key = value.diagnostics[i].bookKey else { continue }
            if let item = value.items.first(where: { $0.id == key }), !item.title.isEmpty {
                value.diagnostics[i].title = item.title
                continue
            }
            do {
                switch try parseReadingKey(value: key) {
                case .pending(let id):
                    do { value.diagnostics[i].title = try core.importStatus(bookId: id).text.title } catch DataError.notFound
                    { /* The source is no longer available on this device. */  }
                case .formal:
                    if let source = try core.sourceFilesForSha(sha: key).first {
                        value.diagnostics[i].title = source.title
                        value.diagnostics[i].source = source.relativePath
                    }
                }
            } catch {
                // Keep the original reason; the source lookup has its own diagnosis.
                if !value.diagnostics.contains(where: { $0.bookKey == key && $0.recordType == "source" && $0.reason == .readFailure }) {
                    value.diagnostics.append(.init(bookKey: key, recordType: "source", reason: .readFailure))
                    value.unsupported += 1
                }
            }
        }
        value.diagnostics = Dictionary(value.diagnostics.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values.sorted {
            $0.id < $1.id
        }
        value.pending = Set(value.diagnostics.filter { $0.reason == .pending }.compactMap(\.bookKey)).count
        value.unsupported = value.diagnostics.filter { $0.reason != .pending }.count
        for key in Set(value.diagnostics.filter { $0.reason == .pending }.compactMap(\.bookKey)).sorted() {
            let id: String
            guard case let .pending(bookID) = try parseReadingKey(value: key) else { continue }
            id = bookID
            var item: PendingReadingData
            do { item = try pendingReadingData(key, index: core) } catch {
                item = PendingReadingData(id: key, bookID: id)
                let diagnostic = ReadingDataDiagnostic(bookKey: key, recordType: "source", reason: .readFailure)
                if !value.diagnostics.contains(where: { $0.id == diagnostic.id }) { value.diagnostics.append(diagnostic) }
            }
            item.readable = !value.diagnostics.contains { $0.bookKey == key && $0.reason != .pending }
            if item.title.isEmpty { item.title = value.diagnostics.first { $0.bookKey == key && !$0.title.isEmpty }?.title ?? "" }
            value.pendingItems.append(item)
        }
        value.unsupported = value.diagnostics.filter { $0.reason != .pending }.count
        return value
    }
    /// Inspect only task/source metadata; never materialize or open the original.
    private nonisolated static func pendingReadingData(_ key: String, index: ReaderIndex) throws -> PendingReadingData {
        guard case let .pending(id) = try parseReadingKey(value: key) else { throw ReadingDataError.invalid }
        var result = PendingReadingData(id: key, bookID: id)
        do {
            let status = try index.importStatus(bookId: id)
            result.title = status.text.title
            result.phase = status.phase
        } catch DataError.notFound { return result }
        // A completed task can transfer its facts without the original file.
        // Stale or missing source descriptors must not block that attempt.
        if result.phase == .complete { return result }
        guard let source = try index.importSource(id) else { return result }
        result.source = source.relativePath
        let rootBookmark: Data
        if let fileID = source.fileID {
            do {
                let file = try index.sourceFileLocation(fileId: fileID)
                let shelf = try index.libraryShelf(file.shelfId)
                result.shelfID = shelf.builtin ? nil : shelf.id
                result.shelfName = shelf.name
                result.source = file.relativePath
                rootBookmark = Data(shelf.bookmark)
            } catch DataError.notFound { return result }
        } else {
            rootBookmark = source.rootBookmark
        }
        try validateRelativePath(path: result.source, allowRoot: false)
        do {
            let source = try ProtectedFileAccess.Source(bookmark: rootBookmark, relativePath: result.source)
            defer { withExtendedLifetime(source) {} }
            guard try source.availableDirectory() else {
                result.sourceState = result.shelfID == nil ? .missing : .reconnect
                return result
            }
            let file = source.url
            do {
                let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                result.sourceState = metadata.isRegularFile == true && metadata.isSymbolicLink != true ? .available : .missing
            } catch { result.sourceState = .missing }
        } catch {
            result.sourceState = result.shelfID == nil ? .missing : .reconnect
        }
        return result
    }
    func continuePendingReadingData(_ key: String) async throws {
        let admission = try await reads.admission()
        let item = try await reads.run(on: admission, lane: BlockingWork.background) { try Self.pendingReadingData(key, index: $0) }
        _ = try await reads.run(on: admission, lane: BlockingWork.background) { try $0.requirePendingReadable(item.id) }
        guard item.canResume else { throw ReadingDataError.changed }
        try await imports.resumeImport(item.bookID, admission: admission)
    }
    func deleteReadingData(_ keys: Set<String>, configuration expected: UUID? = nil) async throws -> Bool {
        guard !keys.isEmpty else { return true }
        let configuration = expected ?? scope.configuration
        guard configuration == scope.configuration else { throw ReadingDataError.changed }
        let selectedSHAs = Set<String>(
            try keys.compactMap {
                if case let .formal(sha) = try parseReadingKey(value: $0) { return sha }
                return nil
            })
        // Finish writes before checking live readers; completed/failed batches
        // no longer own reading leases or need a separate discard operation.
        await managementStatisticsWriter().drain()
        try await userDataGate.acquireCancellable()
        defer { userDataGate.release() }
        try Task.checkCancellation()
        guard configuration == scope.configuration else { throw ReadingDataError.changed }
        let admission = try await reads.admission()
        let deletion = Task.detached(executorPreference: BlockingWork.background) { [imports, readerGate, scope] in
            try imports.withSourceAdmission {
                try readerGate.withReadersFrozen { readers, opening in
                    guard !opening else { throw ReadingDataError.busy }
                    return try scope.withCurrentIndex(admission) {
                        try Task.checkCancellation()
                        return try $0.deleteUserBooks(keys, activeReadingIDs: readers) { ReadingDataError.busy }
                    }
                }
            }
        }
        let deleted = try await withTaskCancellationHandler {
            try await deletion.value
        } onCancel: {
            deletion.cancel()
        }
        deletionTokens.clear(deleted)
        restorations.cancel()
        publishReadingDataChange()
        NotificationCenter.default.post(name: .statisticsChanged, object: nil, userInfo: ["reset": true])
        // User data is already committed. Only the original formal selection
        // authorizes offline cache eviction, never an expanded alias or SHA.
        do {
            guard try await imports.reclaimAfterDeletion(admission) else { return selectedSHAs.isEmpty }
            return try await clearDeletedReadingBodyCaches(selectedSHAs, admission: admission)
        } catch { return selectedSHAs.isEmpty }
    }
    private func managementStatisticsWriter() async -> StatisticsWriter {
        if let dataManagementWriter { return dataManagementWriter }
        return await StatisticsWriter.shared
    }
    private func backupRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(userDirectoryName).appendingPathComponent("ReadingBackups", isDirectory: true)
    }
    private var currentBackupImport: BackupStaging? {
        guard let activeBackupImport, activeBackupImport.configuration == scope.configuration else { return nil }
        return activeBackupImport
    }

    func cleanupOldBackupExports() async throws {
        let root = try backupRoot()
        let directories = try await BlockingWork.background.perform {
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        }
        let activeImport = currentBackupImport?.ownedRoot
        let candidates = directories.filter { directory in
            (directory.lastPathComponent.hasPrefix("export-") || directory.lastPathComponent.hasPrefix("import-"))
                && directory != activeBackupExport && directory != activeImport
                && !inFlightBackupDirectories.contains(directory) && !cleaningBackupDirectories.contains(directory)
                && backupDirectoryUses[directory, default: 0] == 0
        }
        guard !candidates.isEmpty else { return }
        cleaningBackupDirectories.formUnion(candidates)
        defer { cleaningBackupDirectories.subtract(candidates) }
        try await BlockingWork.background.perform {
            for directory in candidates {
                let attributes: URLResourceValues
                do { attributes = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) } catch CocoaError
                    .fileReadNoSuchFile
                { continue }
                guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { continue }
                do { try FileManager.default.removeItem(at: directory) } catch CocoaError.fileNoSuchFile { continue }
            }
        }
    }
    private func backupDirectory(_ purpose: String) throws -> URL {
        let directory = try backupRoot().appendingPathComponent(purpose + "-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
    private func snapshotReadingDataForBackup(directory: URL, writerVersion: String) async throws -> BackupManifest {
        await userDataGate.acquire()
        defer { userDataGate.release() }
        try Task.checkCancellation()
        let admission = try await reads.admission()
        return try await admission.index.exportReadingDataSnapshot(directory: directory, writerVersion: writerVersion)
    }

    private func usingBackupDirectory<Value>(_ directory: URL, _ operation: () async throws -> Value) async throws -> Value {
        guard !cleaningBackupDirectories.contains(directory) else { throw CocoaError(.fileReadNoSuchFile) }
        backupDirectoryUses[directory, default: 0] += 1
        defer {
            backupDirectoryUses[directory, default: 0] -= 1
            if backupDirectoryUses[directory] == 0 { backupDirectoryUses[directory] = nil }
        }
        return try await operation()
    }

    func readingBackupShareCopy(_ url: URL) async throws -> ShareFiles {
        // Reuse the ordinary file share lifetime: the system consumes its own
        // disposable copy, never an export directory that the next export cleans.
        return try await usingBackupDirectory(url.deletingLastPathComponent()) {
            try await BlockingWork.background.perform {
                try ShareFiles { directory in
                    let copy = directory.appendingPathComponent(url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: copy)
                    return [copy]
                }
            }
        }
    }
    /// Settings keeps its export until the user shares or closes the result;
    /// a Shortcuts export (`retain: false`) is read once and removed by its caller.
    func exportReadingData(retain: Bool = true) async throws -> URL {
        let revision = scope.configuration
        // Reserve before the first suspension so Shortcuts see the export as running.
        let directory = try backupDirectory("export")
        inFlightBackupDirectories.insert(directory)
        defer { inFlightBackupDirectories.remove(directory) }
        // Drain before acquiring the operation: the writer itself saves through
        // that operation. Acquiring it first would deadlock an in-flight batch.
        do {
            try await cleanupOldBackupExports()
            await managementStatisticsWriter().drain()
            let stage = directory.appendingPathComponent("snapshot", isDirectory: true)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2"
            let manifest = try await snapshotReadingDataForBackup(directory: stage, writerVersion: version)
            guard revision == scope.configuration else { throw ReadingDataError.changed }
            let output = directory.appendingPathComponent("Moonread.moonread-backup")
            try await BlockingWork.background.run(priority: .utility) {
                try JSONEncoder().encode(manifest).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
                try writeBackup(stagingDirectory: stage.path, destination: output.path)
                try FileManager.default.removeItem(at: stage)
            }
            try Task.checkCancellation()
            guard revision == scope.configuration else { throw ReadingDataError.changed }
            if retain { activeBackupExport = directory }
            return output
        } catch {
            try? await BlockingWork.background.perform { try FileManager.default.removeItem(at: directory) }
            throw error
        }
    }
    func stageReadingBackup(_ source: ProtectedFileAccess.Source) async throws -> BackupStaging {
        let revision = scope.configuration
        let directory = try backupDirectory("import")
        inFlightBackupDirectories.insert(directory)
        defer { inFlightBackupDirectories.remove(directory) }
        let cancellation = BackupCancellation()
        let access = ProtectedFileAccess()
        do {
            let info = try await withTaskCancellationHandler {
                try await access.readAsync(at: source.url) { readable in
                    try withExtendedLifetime(source) {
                        try inspectBackup(archivePath: readable.path, stagingRoot: directory.path, cancellation: cancellation)
                    }
                }
            } onCancel: {
                cancellation.cancel()
            }
            try Task.checkCancellation()
            let manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(info.manifestJson.utf8))
            guard revision == scope.configuration else { throw ReadingDataError.changed }
            let staging = BackupStaging(
                directory: URL(fileURLWithPath: info.directory), manifest: manifest, configuration: revision, ownedRoot: directory)
            activeBackupImport = staging
            return staging
        } catch {
            try? await BlockingWork.background.perform { try FileManager.default.removeItem(at: directory) }
            throw error
        }
    }

    func previewReadingBackup(_ staging: BackupStaging) async throws -> ReadingBackupPreview {
        let cancellation = BackupCancellation()
        return try await withTaskCancellationHandler {
            guard staging.configuration == scope.configuration else { throw ReadingDataError.changed }
            return try await usingBackupDirectory(staging.ownedRoot) {
                let admission = try await reads.admission()
                guard staging.configuration == admission.configuration else { throw ReadingDataError.changed }
                let review = try await reads.run(on: admission, lane: BlockingWork.background) { core in
                    try cancellation.check()
                    let plan = try UserBackupRestore(directory: staging.directory, manifest: staging.manifest, cancellation: cancellation)
                    let review = try core.previewReadingBackup(plan, cancellation: cancellation)
                    try cancellation.check()
                    let sources = try core.firstSources(forSHAs: Set(review.books.keys))
                    var books = [ReadingBackupReview.Book]()
                    for (key, changes) in review.books {
                        try cancellation.check()
                        let source = sources[key]
                        books.append(
                            .init(id: key, title: staging.manifest.titles[key] ?? source?.title, linked: source != nil, changes: changes))
                    }
                    books.sort {
                        if $0.linked != $1.linked { return $0.linked }
                        let comparison = ($0.title ?? "").localizedStandardCompare($1.title ?? "")
                        return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
                    }
                    try cancellation.check()
                    return ReadingBackupReview(books: books, global: review.global)
                }
                return ReadingBackupPreview(staging: staging, review: review)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    func importReadingBackup(_ preview: ReadingBackupPreview) async throws {
        let staging = preview.staging
        guard staging.configuration == scope.configuration else { throw ReadingDataError.changed }
        guard preview.review.needsRestore else { return }
        let cancellation = BackupCancellation()
        try await withTaskCancellationHandler {
            try await usingBackupDirectory(staging.ownedRoot) {
                try cancellation.check()
                let previous = try await reads.admission(requiresUsers: false)
                guard staging.configuration == previous.configuration else { throw ReadingDataError.changed }
                let plan = try await BlockingWork.background.run {
                    try UserBackupRestore(directory: staging.directory, manifest: staging.manifest, cancellation: cancellation)
                }
                try await userDataGate.acquireCancellable()
                defer { userDataGate.release() }
                try cancellation.check()
                guard staging.configuration == scope.configuration else { throw ReadingDataError.changed }
                let admission = try await reads.admission()
                guard admission.configuration == staging.configuration, admission.index.lease == previous.index.lease else {
                    throw ReadingDataError.changed
                }
                // Report a committed restore even if cancellation races its return.
                let reclaimed = try await BlockingWork.background.perform { [cloudSyncIntent, scope] in
                    try cancellation.check()
                    try scope.validate(admission)
                    return try admission.index.restoreReadingBackup(
                        plan, syncRequested: { cloudSyncIntent.requested }, cancellation: cancellation)
                }
                await removeReclaimedCoverCopies(reclaimed, index: admission.index)
            }
        } onCancel: {
            cancellation.cancel()
        }
        publishReadingDataChange()
        NotificationCenter.default.post(name: .statisticsChanged, object: nil)
        // Reuse the existing received-data refresh (including ThemeStore.load).
        NotificationCenter.default.post(name: .cloudDataReceived, object: nil)
        // Reader metadata has one invalidation event, shared with CloudKit imports.
        NotificationCenter.default.post(name: .bookMetadataChanged, object: nil)
    }
}

// MARK: - Shortcuts

/// The outcome of one Shortcuts backup import, kept on this device for review in Settings.
struct ShortcutBackupImportOutcome: Sendable {
    let books: [ShortcutBackupImportRecord.Book]
    let kept: Int
    let globalUpdated: Bool
}

extension BackupCoordinator {
    /// Shortcuts never queue behind, or replace, a Settings export/import task.
    var readingBackupBusy: Bool { !inFlightBackupDirectories.isEmpty || currentBackupImport != nil }

    func shortcutReadingBackup() async throws -> Data {
        guard !readingBackupBusy else { throw ShortcutBackupBusy() }
        let output = try await exportReadingData(retain: false)
        // Same actor turn as the export's return: no cleanup can interleave before the read.
        defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
        return try Data(contentsOf: output)
    }

    /// Applies the backup with the existing merge rules and no preview confirmation.
    func importShortcutReadingBackup(_ archive: URL) async throws -> ShortcutBackupImportOutcome {
        guard !readingBackupBusy else { throw ShortcutBackupBusy() }
        let staging = try await stageReadingBackup(.init(selectedFile: archive))
        let preview = try await previewReadingBackup(staging)
        let review = preview.review
        try await importReadingBackup(preview)
        let books = review.books.filter { $0.disposition == .restore }.map { book in
            ShortcutBackupImportRecord.Book(
                title: book.title, linked: book.linked,
                restored: BackupDataKind.allCases.filter { book.changes.contains(.init(kind: $0, disposition: .restore)) }.map(\.rawValue))
        }
        return .init(books: books, kept: review.kept, globalUpdated: review.hasGlobalChanges)
    }
}

struct ShortcutBackupBusy: LocalizedError {
    var errorDescription: String? { String(localized: "月读正在导入或导出阅读数据，请稍后再试。", table: "DataManagement") }
}
