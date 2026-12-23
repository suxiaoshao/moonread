import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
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
    var incompletePaths: Set<Data> = []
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
