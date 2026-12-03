import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary

/// Shared identity for listeners that subscribe on a particular app service.
struct LibraryIndexEvents: Sendable {
    let facade: ReaderFacadeLink

    func publish(shelfID: String?) {
        guard let service = facade.service else { return }
        NotificationCenter.default.post(
            name: .libraryIndexChanged, object: service, userInfo: shelfID.map { ["shelfID": $0] })
    }
}

actor ShelfSourceCoordinator {
    private nonisolated let executor = BlockingActorExecutor("moonread.data.shelf")
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    nonisolated let launchEnvironment: LaunchEnvironment
    let libraryDirectoryOverride: URL?
    let libraryDeletion: @Sendable (URL, Bool) throws -> Void
    nonisolated let libraryScan: (@Sendable (URL, [CloudDocumentItem]) throws -> [ScannedLibraryItem])?

    let reads: ScopedReads
    let events: LibraryIndexEvents
    let imports: ImportCoordinator
    let userDataGate: UserDataWriteGate
    // File writes remain ordered until their index effects have been published.
    let fileMutations = UserDataWriteGate()

    var cloudLibraryRoot: URL?
    var cloudDocumentItems: [CloudDocumentItem] = []
    var cloudLibraryMessage: String?
    var cloudLibraryConflict: String?
    var cloudLibraryUpdating = false
    var cloudLibraryTask: Task<Void, Never>?
    var cloudLibraryReplacements = Set<String>()
    var cloudLibraryCheckNeeded = true
    var cloudLibraryRetryAfterImport = false
    var cloudLibraryRetryRequested = false
    var cloudLibraryPublicationCount = 0

    var libraryObservers: [String: LibraryDirectoryObserver] = [:]
    var libraryScans: [String: UUID] = [:]
    var indexScanFiles: [String: Set<String>] = [:]
    var indexScanRoots: [String: URL] = [:]
    var indexScanRevisions: [String: UUID] = [:]
    // Completion includes index publication; mutation invalidation alone is not joinable.
    var libraryScanTasks: [String: (id: UUID, task: Task<Bool, Error>)] = [:]

    init(
        reads: ScopedReads, events: LibraryIndexEvents, imports: ImportCoordinator, userDataGate: UserDataWriteGate,
        launchEnvironment: LaunchEnvironment, libraryDirectory: URL?,
        libraryDeletion: @escaping @Sendable (URL, Bool) throws -> Void,
        libraryScan: (@Sendable (URL, [CloudDocumentItem]) throws -> [ScannedLibraryItem])?
    ) {
        self.reads = reads
        self.events = events
        self.imports = imports
        self.userDataGate = userDataGate
        self.launchEnvironment = launchEnvironment
        libraryDirectoryOverride = libraryDirectory
        self.libraryDeletion = libraryDeletion
        self.libraryScan = libraryScan
    }

    deinit { for observer in libraryObservers.values { observer.stop() } }

    var testSession: String? { launchEnvironment.uiTestSession?.uuidString }
    var scope: DataScopeAuthority { reads.scope }

    func indexScanRevision(_ id: String) -> UUID? { indexScanRevisions[id] }
}

extension ReaderIndex {
    func libraryShelf(_ id: String) throws -> LibraryShelf {
        guard let shelf = try libraryShelves().first(where: { $0.id == id }) else { throw LibraryFileError.missingShelf }
        return shelf
    }
}
