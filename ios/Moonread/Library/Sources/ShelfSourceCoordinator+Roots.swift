import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary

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
}
