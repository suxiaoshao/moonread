import CryptoKit
import Darwin
import Foundation
import MoonreadAI
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import MoonreadLibrary

enum MetadataRenameAdmissionError: Error { case deleted }

extension Notification.Name {
    static let libraryFilesChanged = Notification.Name("Moonread.libraryFilesChanged")
    static let libraryIndexChanged = Notification.Name("Moonread.libraryIndexChanged")
}

/// A successful filesystem deletion is final even when its index refresh fails.
struct LibraryDeletionResult: Sendable {
    var refreshError: (any Error)?
}

struct LibraryScanSnapshot: Sendable {
    var items: [ScannedLibraryItem]
    var failedPaths: [String] = []
    var failures: [String] = []
    var staleCloudPaths: Set<Data> = []
}

func catalogueScope(_ location: LibraryLocation?, recursive: Bool) -> CatalogueScope {
    location.map { .shelf(shelfId: $0.shelfID, parentPath: $0.path, recursive: recursive) } ?? .all
}

extension ScopedReads {
    func shelves() async throws -> [LibraryShelf] { try await run(requiresUsers: false) { try $0.libraryShelves() } }

    func libraryEntries(_ location: LibraryLocation, sort: LibrarySort = .reading) async throws -> [LibraryEntry] {
        try await fixedFolderEntries(location, sort: sort)
    }

    func allLibraryBooks(_ shelfID: String) async throws -> [LibraryEntry] {
        try await run { try $0.catalogue(shelfID, grouping: .name).entries }
    }

    /// One-shot consumers use the same fixed query without a page observation.
    func recentLibrary(_ limit: UInt32 = 1000) async throws -> [LibraryEntry] {
        try await run { try $0.recentLibrary(limit: limit) }
    }
}

extension ScopedWrites {
    func hideRecent(_ value: String) async throws {
        let admission = try await reads.admission()
        try await commit(admission) { index in
            let key =
                if let parsed = try? parseReadingKey(value: value) {
                    serializeReadingKey(key: parsed)
                } else {
                    try index.resolveBookIdentity(bookId: value).key.storageKey
                }
            try index.hideRecent(key)
        }
        publishReadingDataChange()
    }
}

extension ScopedReads {
    func libraryEntry(_ id: String) async throws -> LibraryEntry {
        try await run { try $0.libraryEntry(fileID: id) }
    }
}

extension AppDataService {
    /// Deterministic latency for UI checks; release builds never delay queries.
    nonisolated func libraryTestLatency() async throws {
        #if DEBUG
            if launchEnvironment.has(.slowLibrary) {
                try await Task.sleep(for: .seconds(2))
            }
        #endif
        try Task.checkCancellation()
    }

    nonisolated func publishLibraryIndexChange(shelfID: String? = nil) {
        libraryEvents.publish(shelfID: shelfID)
    }

    nonisolated static func libraryDirectoryItems(_ directory: URL, cloudItems: [CloudDocumentItem] = []) throws -> [ScannedLibraryItem] {
        try ShelfSourceCoordinator.libraryDirectoryItems(directory, cloudItems: cloudItems)
    }
    #if DEBUG
        func prepareShelfFixtures(at url: URL) async throws -> Bool {
            if launchEnvironment.has(.storeScreenshots) {
                try await createLocalizedStoreShotFixture()
                return true
            }
            if ReaderSmokeFixture.enabled(in: launchEnvironment) {
                try await createSmokeFixture()
                if launchEnvironment.has(.syncContinuation) { try await createContinuationFixture() }
                try await createShelfRecoveryFixture()
                return true
            }
            try await importFixture()
            if launchEnvironment.has(.onboardingLocal), testSession != nil {
                try "第一章 合成\n已存在的本机测试内容。".write(to: url.appendingPathComponent("本机已有合成.txt"), atomically: true, encoding: .utf8)
                try await shelf.refreshLibraryShelf("builtin")
            }
            if launchEnvironment.has(.bookshelf) { try await createLibraryFixture() }
            if launchEnvironment.has(.readerFixture) { try await createReaderFixture() }
            if launchEnvironment.has(.statisticsFixture) { try await createStatisticsFixture() }
            if launchEnvironment.has(.chapterCatalogue) { try await createChapterCatalogueFixture() }
            if launchEnvironment.has(.recentRestoration) { try await createRecentRestorationFixture() }
            return false
        }

        func prepareAITaskShelfFixture() async throws {
            if launchEnvironment.has(.aiTasks), testSession != nil {
                try await createAITaskLibraryFixture()
                NotificationCenter.default.post(name: .aiTaskFixtureReady, object: nil)
            }
        }
    #endif
}

extension ShelfSourceCoordinator {
    func prepareLocalLibrary(restoreRoot: @Sendable (isolated ShelfSourceCoordinator) -> Void = { $0.restoreCloudLibraryRoot() })
        async throws
    {
        let admission = try await reads.admission(requiresUsers: false)
        restoreRoot(self)
        // Normal cached startup is identical in Debug and Release; isolated
        // fixtures still need full preparation to seed their temporary library.
        if testSession == nil, libraryDirectoryOverride == nil,
            try admission.index.libraryShelves().contains(where: { $0.builtin })
        {
            return
        }
        try await prepareLibrary(localOnly: true)
    }
    func prepareLibrary(localOnly: Bool = false) async throws {
        let admission = try await reads.admission(requiresUsers: false)
        let core = admission.index
        let service = try reads.facade.requireService()
        try await service.importer.migrateKnownSourceDecodings()
        try scope.validate(admission)
        if !localOnly { restoreCloudLibraryRoot() }
        try await fileMutations.acquireCancellable()
        let url: URL
        do {
            defer { fileMutations.release() }
            try scope.validate(admission)
            url = try builtinLibraryURL()
            let firstLibrary = try core.libraryShelves().allSatisfy { !$0.builtin }
            let environment = launchEnvironment, usesTestSession = testSession != nil
            let lane = BlockingWork.serial("moonread.library-prepare", qos: .userInitiated)
            let prepared = try await lane.perform {
                try Self.prepareBuiltinFolder(url, firstLibrary: firstLibrary, environment: environment, hasTestSession: usesTestSession)
            }
            try scope.validate(admission)
            guard try builtinLibraryURL() == url else { throw ReaderError.SourceChanged }
            try core.saveLibraryShelf(
                id: "builtin", name: "我的书架", bookmark: prepared.bookmark,
                location: cloudLibraryRoot == nil ? "local" : "icloud", builtin: true)
            if let story = prepared.story {
                try core.scanLibraryShelf(shelfId: "builtin", items: [story])
                if let file = try core.sourceFiles(shelfId: "builtin").first(where: { $0.relativePath == story.relativePath }) {
                    try core.markExampleFile(file.id)
                }
            }
        }
        #if DEBUG
            if try await service.prepareShelfFixtures(at: url) { return }
        #endif
        if !localOnly { scheduleCloudLibraryUpdate() }
        #if DEBUG
            try await service.prepareAITaskShelfFixture()
        #endif
    }

    private nonisolated static func prepareBuiltinFolder(
        _ url: URL, firstLibrary: Bool, environment: LaunchEnvironment, hasTestSession: Bool
    ) throws -> (bookmark: Data, story: ScannedLibraryItem?) {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var usesFixture = false
        #if DEBUG
            usesFixture =
                hasTestSession
                && [LaunchEnvironment.Fixture.smoke, .bookshelf, .progressive, .readerFixture, .onboardingCloud, .recentRestoration]
                    .contains(where: environment.has)
        #endif
        var story: URL?
        let maySeedLocal =
            !CloudConfiguration.available(launchEnvironment: environment) || FileManager.default.ubiquityIdentityToken == nil
        if firstLibrary && !usesFixture && maySeedLocal {
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            if files.isEmpty {
                guard let source = Bundle.main.url(forResource: "WelcomeStory", withExtension: "txt") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let target = url.appendingPathComponent("月光下的归途.txt")
                try FileManager.default.copyItem(at: source, to: target)
                story = target
            }
        }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let item = try story.map { file in
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return ScannedLibraryItem(
                relativePath: file.lastPathComponent, directory: false, size: UInt64(values.fileSize ?? 0),
                modified: Int64((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000), needsDownload: false)
        }
        return (bookmark, item)
    }
    /// Called only after the introduction has acknowledged initial discovery.
    /// Recheck the root and real directory before copying; do not seed a newly
    /// switched account or overwrite an existing file.
    func welcomeStory(expectedRoot: URL?) async throws -> LibraryEntry? {
        let admission = try await reads.admission(requiresUsers: false)
        guard expectedRoot == cloudLibraryRoot else { throw LibraryFileError.missingShelf }
        let core = admission.index
        let existing = try core.sourceFiles(shelfId: "builtin")
        if let id = try core.exampleFileID(),
            existing.contains(where: { $0.id == id })
        {
            return try await reads.run { try $0.libraryEntry(fileID: id) }
        }
        guard existing.isEmpty else { return nil }
        let copied = try await copyWelcomeStory(expectedRoot: expectedRoot)
        guard copied else { return nil }
        if try await scanLibraryShelf("builtin") == false {
            // A presenter/foreground scan may take ownership after the copy.
            // Join each successor through publication, not just enumeration.
            while let scan = libraryScanTasks["builtin"] {
                _ = try await scan.task.value
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        try scope.validate(admission)
        guard expectedRoot == cloudLibraryRoot else { throw LibraryFileError.missingShelf }
        guard let story = try core.sourceFiles(shelfId: "builtin").first(where: { $0.relativePath == "月光下的归途.txt" }) else {
            throw LibraryFileError.missingShelf
        }
        try core.markExampleFile(story.id)
        return try await reads.run { try $0.libraryEntry(fileID: story.id) }
    }

    private func copyWelcomeStory(expectedRoot: URL?) async throws -> Bool {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        guard expectedRoot == cloudLibraryRoot else { throw LibraryFileError.missingShelf }
        let root = try builtinLibraryURL()
        let lane = BlockingWork.serial("moonread.library-welcome", qos: .userInitiated)
        return try await lane.perform {
            let children = try FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            guard children.isEmpty else { return false }
            guard let source = Bundle.main.url(forResource: "WelcomeStory", withExtension: "txt") else {
                throw CocoaError(.fileNoSuchFile)
            }
            try FileManager.default.copyItem(at: source, to: root.appendingPathComponent("月光下的归途.txt"))
            return true
        }
    }

    func hasUserImportedBooks() async throws -> Bool {
        let core = try await reads.admission(requiresUsers: false).index
        let example = try core.exampleFileID()
        return try core.sourceFiles(shelfId: "builtin").contains { !$0.directory && $0.id != example }
    }
    func builtinLibraryURL() throws -> URL {
        if let cloudLibraryRoot { return cloudLibraryRoot }
        if let libraryDirectoryOverride { return libraryDirectoryOverride }
        if let testSession {
            return FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-Library-\(testSession)", isDirectory: true)
        }
        return try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }

    /// Structural index only: no user-data projection, reading position or transient import alias.
    func libraryStructure() async throws -> [SourceFileLocation] {
        let core = try await reads.admission(requiresUsers: false).index
        return try core.libraryShelves().flatMap { try core.sourceFiles(shelfId: $0.id) }
            .map { SourceFileLocation(id: $0.id, directory: $0.directory, shelfId: $0.shelfId, relativePath: $0.relativePath, bookId: nil) }
            .sorted { $0.id < $1.id }
    }

    func registerLibraryShelf(_ url: URL, replacing shelfID: String? = nil) async throws -> String {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let admission = try await reads.admission(requiresUsers: false)
        return try await registerLibraryShelfAdmitted(url, replacing: shelfID, admission: admission)
    }

    func registerLibraryShelfAdmitted(_ url: URL, replacing shelfID: String?, admission: DataScopeAuthority.Admission) async throws
        -> String
    {
        let index = admission.index
        let lane = BlockingWork.serial("moonread.library-register", qos: .userInitiated)
        let ubiquitous = try await lane.run {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw LibraryFileError.invalidDestination }
            return values.isUbiquitousItem == true
        }
        try scope.validate(admission)
        for existing in try index.libraryShelves() {
            if let resolved = try? resolveShelf(existing, index: index), resolved.standardizedFileURL == url.standardizedFileURL {
                return existing.id
            }
        }
        if shelfID == "builtin" { throw LibraryFileError.invalidDestination }
        let bookmark = try await lane.run {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        try scope.validate(admission)
        let id = shelfID ?? UUID().uuidString
        try index.saveLibraryShelf(
            id: id, name: url.lastPathComponent, bookmark: bookmark,
            location: ubiquitous ? "icloud" : "external", builtin: false)
        return id
    }

    func removeLibraryShelf(_ id: String) async throws {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let admission = try await reads.admission(requiresUsers: false)
        try admission.index.removeLibraryShelf(shelfId: id)
        if let users = try? await reads.admission(), users.index === admission.index, users.configuration == admission.configuration {
            try? forgetShelfReference(id, index: users.index)
        }
        indexScanFiles[id] = nil
        indexScanRoots[id] = nil
        indexScanRevisions[id] = nil
        libraryScans[id] = nil
        libraryObservers[id]?.stop()
        libraryObservers[id] = nil
    }

    func refreshLibrary() async throws {
        if libraryDirectoryOverride == nil, testSession == nil { try await prepareLibrary() }
        for shelf in try await reads.admission(requiresUsers: false).index.libraryShelves() {
            try Task.checkCancellation()
            do { try await scanLibraryShelf(shelf.id) } catch is CancellationError { throw CancellationError() } catch
            { /* Each shelf keeps its own error and remains retryable. */  }
        }
    }

    /// Publish the shelf before scanning. Enumeration must not occupy this
    /// actor: cached entries and the newly opened page remain available.
    @discardableResult
    func scanLibraryShelf(_ id: String) async throws -> Bool {
        try await fileMutations.acquireCancellable()
        let request = UUID()
        libraryScans[id] = request
        let task = Task { try await self.performLibraryScan(id, request: request) }
        libraryScanTasks[id] = (request, task)
        fileMutations.release()
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func prepareIndexScan(_ id: String) async throws {
        let admission = try await reads.admission(requiresUsers: false)
        // A scan can be superseded or finish after the bookmark resolves elsewhere.
        for _ in 0..<3 {
            try Task.checkCancellation()
            if let scan = libraryScanTasks[id], libraryScans[id] == scan.id {
                do {
                    if try await scan.task.value, indexScanIsCurrent(id, index: admission.index) { return }
                } catch is CancellationError { try Task.checkCancellation() }
            } else if try await scanLibraryShelf(id), indexScanIsCurrent(id, index: admission.index) {
                return
            }
        }
        try Task.checkCancellation()
        throw LibraryFileError.fileWorkBusy
    }

    private func performLibraryScan(_ id: String, request: UUID) async throws -> Bool {
        defer {
            if libraryScans[id] == request { libraryScans[id] = nil }
            if libraryScanTasks[id]?.id == request { libraryScanTasks[id] = nil }
        }
        let admission = try await reads.admission(requiresUsers: false)
        let core = admission.index
        do {
            let shelf = try core.libraryShelf(id), root = try resolveShelf(shelf, index: core)
            let cloudItems = shelf.builtin && root == cloudLibraryRoot ? cloudDocumentItems : []
            let lane = BlockingWork.serial("moonread.library-scan", qos: .userInitiated)
            let access = ProtectedFileAccess()
            let scan = Task.detached(executorPreference: lane, priority: .userInitiated) { [self] in
                try Task.checkCancellation()
                #if DEBUG
                    if launchEnvironment.has(.slowScan) {
                        try await Task.sleep(for: .seconds(6))
                    }
                #endif
                return try scanLibraryDirectory(root, cloudItems: cloudItems, access: access)
            }
            let items = try await withTaskCancellationHandler {
                let result = await scan.result
                try Task.checkCancellation()
                return try result.get()
            } onCancel: {
                scan.cancel()
                access.cancel()
            }
            try await fileMutations.acquireCancellable()
            defer { fileMutations.release() }
            try Task.checkCancellation()
            guard libraryScans[id] == request else { return false }
            try scope.validate(admission)
            try applyLibraryScan(id, root: root, scan: items, index: core)
            await reads.facade.service?.restoration.requestSchedule()
            return true
        } catch is CancellationError { throw CancellationError() } catch {
            try await fileMutations.acquireCancellable()
            defer { fileMutations.release() }
            if libraryScans[id] == request {
                indexScanFiles[id] = nil
                indexScanRoots[id] = nil
                indexScanRevisions[id] = nil
                try scope.validate(admission)
                try core.setLibraryShelfError(shelfId: id, message: ReaderMessages.error(error))
            }
            throw error
        }
    }

    enum ShelfSource {
        enum ExternalAccess {
            case usable(URL, stale: Bool)
            case needsAuthorization
            case unavailable(any Error)
        }
        case managedLocal(URL)
        case managedCloud(URL)
        case external(ExternalAccess)
    }

    func shelfSource(_ shelf: LibraryShelf) throws -> ShelfSource {
        if shelf.builtin {
            if let cloudLibraryRoot { return .managedCloud(cloudLibraryRoot) }
            return .managedLocal(try builtinLibraryURL())
        }
        guard !shelf.bookmark.isEmpty else { return .external(.needsAuthorization) }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: Data(shelf.bookmark), options: .withoutUI, bookmarkDataIsStale: &stale)
            // Bookmarks can follow folders into Trash without becoming stale.
            guard !url.standardizedFileURL.pathComponents.contains(".Trash") else { return .external(.needsAuthorization) }
            return .external(.usable(url, stale: stale))
        } catch {
            return .external(.unavailable(error))
        }
    }

    func resolveShelf(_ shelf: LibraryShelf, index: ReaderIndex) throws -> URL {
        switch try shelfSource(shelf) {
        case .managedLocal(let url), .managedCloud(let url): return url
        case .external(.needsAuthorization): throw LibraryFileError.missingShelf
        case .external(.unavailable(let error)): throw error
        case .external(.usable(let url, let stale)):
            if stale {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                try index.saveLibraryShelf(
                    id: shelf.id, name: url.lastPathComponent, bookmark: data, location: shelf.location, builtin: false)
            }
            return url
        }
    }

    func refreshLibraryShelf(_ id: String) async throws {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        try await refreshLibraryShelfAdmitted(id)
    }

    private func refreshLibraryShelfAdmitted(_ id: String) async throws {
        let request = UUID()
        libraryScans[id] = request
        let admission = try await reads.admission(requiresUsers: false)
        let index = admission.index
        let shelf = try index.libraryShelf(id), root = try resolveShelf(shelf, index: index)
        let cloudItems = shelf.builtin && root == cloudLibraryRoot ? cloudDocumentItems : []
        let lane = BlockingWork.serial("moonread.library-refresh", qos: .userInitiated)
        let scan = try await lane.perform { try self.scanLibraryDirectory(root, cloudItems: cloudItems) }
        try scope.validate(admission)
        guard libraryScans[id] == request else { throw ReaderError.SourceChanged }
        try applyLibraryScan(id, root: root, scan: scan, index: index)
        await reads.facade.service?.restoration.requestSchedule()
    }

    nonisolated private func scanLibraryDirectory(
        _ root: URL, cloudItems: [CloudDocumentItem] = [], access: ProtectedFileAccess = ProtectedFileAccess()
    ) throws -> LibraryScanSnapshot {
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        if let libraryScan { return try LibraryScanSnapshot(items: libraryScan(root, cloudItems)) }
        return try access.read(at: root) { directory in try Self.libraryDirectoryScan(directory, cloudItems: cloudItems) }
    }

    /// The caller already holds a coordination claim (handoff publication).
    nonisolated static func libraryDirectoryItems(_ directory: URL, cloudItems: [CloudDocumentItem] = []) throws -> [ScannedLibraryItem] {
        let scan = try libraryDirectoryScan(directory, cloudItems: cloudItems)
        // Publication/handoff callers need a complete source inventory.
        guard scan.failedPaths.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return scan.items
    }
    nonisolated static func libraryDirectoryScan(_ directory: URL, cloudItems: [CloudDocumentItem] = []) throws -> LibraryScanSnapshot {
        try Task.checkCancellation()
        // FileManager can enumerate /private/var paths even when the
        // coordinated root uses /var. Compare the same filesystem spelling.
        let directory = directory.resolvingSymlinksInPath()
        let prefix = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey,
            .fileSizeKey, .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
        ]
        guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw LibraryFileError.missingShelf }
        var failedPaths: [String] = [], failures: [String] = []
        func record(_ url: URL, _ error: Error) {
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : ""
            failedPaths.append(relative)
            failures.append(url.lastPathComponent + ": " + error.localizedDescription)
        }
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, error in
                    record(url, error)
                    return true
                })
        else {
            throw CocoaError(.fileReadNoPermission)
        }
        var result: [ScannedLibraryItem] = []
        var staleCloudPaths = Set<Data>()
        var unknownCloudPaths = Set<Data>()
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            let value: URLResourceValues
            do { value = try file.resourceValues(forKeys: keys) } catch {
                record(file, error)
                enumerator.skipDescendants()
                continue
            }
            if value.isSymbolicLink == true || value.isPackage == true {
                enumerator.skipDescendants()
                continue
            }
            let folder = value.isDirectory == true
            guard folder || (value.isRegularFile == true && file.pathExtension.lowercased() == "txt") else { continue }
            let path = file.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { throw LibraryFileError.invalidDestination }
            let relative = String(path.dropFirst(prefix.count))
            let availability = SourceCopyAvailability(value)
            if !folder {
                if availability == .stale { staleCloudPaths.insert(Data(relative.utf8)) }
                if availability == .unknown { unknownCloudPaths.insert(Data(relative.utf8)) }
            }
            result.append(
                ScannedLibraryItem(
                    relativePath: relative, directory: folder,
                    size: UInt64(max(0, value.fileSize ?? 0)),
                    modified: Int64((value.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000),
                    needsDownload: !folder && availability != .current))
        }
        var paths = Set(result.map(\.relativePath))
        for item in cloudItems {
            try Task.checkCancellation()
            let path = item.url.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            let relativeBytes = Data(relative.utf8)
            guard !relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { continue }
            if paths.insert(relative).inserted {
                result.append(
                    ScannedLibraryItem(
                        relativePath: relative, directory: false,
                        size: item.size, modified: item.modified, needsDownload: item.needsDownload))
                if item.stale { staleCloudPaths.insert(relativeBytes) }
            } else if item.stale && unknownCloudPaths.contains(relativeBytes) {
                staleCloudPaths.insert(relativeBytes)
            }
            var parent = (relative as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                if paths.insert(parent).inserted {
                    result.append(
                        ScannedLibraryItem(
                            relativePath: parent, directory: true,
                            size: 0, modified: item.modified, needsDownload: false))
                }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return LibraryScanSnapshot(items: result, failedPaths: failedPaths, failures: failures, staleCloudPaths: staleCloudPaths)
    }

    func applyLibraryScan(_ id: String, root: URL, scan: LibraryScanSnapshot, index: ReaderIndex) throws {
        try index.scanLibraryShelfPartial(
            shelfId: id, items: scan.items, failedPaths: scan.failedPaths, staleCloudPaths: scan.staleCloudPaths)
        if !scan.failures.isEmpty { try index.setLibraryShelfError(shelfId: id, message: scan.failures.joined(separator: "\n")) }
        observeLibraryRoot(id, root: root)
        publishIndexScan(id, root: root, items: scan.items)
    }

    func applyLibraryScan(_ id: String, root: URL, scan: LibraryScanSnapshot) async throws {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let index = try await reads.admission(requiresUsers: false).index
        try applyLibraryScan(id, root: root, scan: scan, index: index)
        await reads.facade.service?.restoration.requestSchedule()
    }

    func applyLibraryScan(_ id: String, root: URL, items: [ScannedLibraryItem], observe: Bool = true) async throws {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let index = try await reads.admission(requiresUsers: false).index
        try index.scanLibraryShelf(shelfId: id, items: items)
        if observe { observeLibraryRoot(id, root: root) }
        publishIndexScan(id, root: root, items: items)
        await reads.facade.service?.restoration.requestSchedule()
    }

    func indexScanIsCurrent(_ id: String, index: ReaderIndex) -> Bool {
        guard let shelf = try? index.libraryShelf(id), let root = try? resolveShelf(shelf, index: index) else { return false }
        return indexScanRoots[id] == root.standardizedFileURL
    }
    func publishIndexScan(_ id: String, root: URL, items: [ScannedLibraryItem]) {
        let revision = UUID(), files = Set(items.filter { !$0.directory }.map(\.relativePath))
        indexScanFiles[id] = files
        indexScanRoots[id] = root.standardizedFileURL
        indexScanRevisions[id] = revision
        events.publish(shelfID: id)
        NotificationCenter.default.post(
            name: .libraryIndexScanCommitted, object: LibraryIndexScan(shelfID: id, revision: revision, files: files))
    }

    func observeLibraryRoot(_ id: String, root: URL) {
        if libraryObservers[id]?.presentedItemURL != root {
            libraryObservers[id]?.stop()
            libraryObservers[id] = LibraryDirectoryObserver(url: root)
        }
    }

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
