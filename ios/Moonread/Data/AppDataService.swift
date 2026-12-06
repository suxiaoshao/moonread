import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary
import MoonreadReader
import SwiftData

/// Owns account authority, scope transitions and cross-domain admission.
actor AppDataService {
    private nonisolated let executor = BlockingActorExecutor("moonread.data.scope")
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    nonisolated let coverResources: CoverResourceLoader
    static let shared = AppDataServiceFactory.make(launchEnvironment: MoonreadApp.launchEnvironment)
    nonisolated let launchEnvironment: LaunchEnvironment
    #if DEBUG
        nonisolated let storeShotCapture: StoreShotCapture?
    #endif
    nonisolated let reader: ReaderDataCoordinator
    nonisolated let importer: ImportCoordinator
    nonisolated let restorations: RestorationHandle
    nonisolated let restoration: RestorationScheduler
    nonisolated let deletionTokens: ReadingDeletionTokens
    nonisolated let writes: ScopedWrites
    nonisolated let themeData: ThemeDataAccess
    nonisolated let metadata: BookMetadataCoordinator
    nonisolated let aiPreparation: AIPreparationCoordinator
    nonisolated let publication: SystemPublicationCoordinator
    nonisolated let readingWork: ReadingWorkGate
    nonisolated let scopeAuthority: DataScopeAuthority
    nonisolated let scopedReads: ScopedReads
    private var core: ReaderIndex? {
        get { scopeAuthority.index }
        set { scopeAuthority.index = newValue }
    }
    private var dataSession: DataSession?
    private(set) var changingUserScope: Bool {
        get { scopeAuthority.changing }
        set { scopeAuthority.changing = newValue }
    }
    private var prepareUserScopePresentation: (@MainActor @Sendable () async throws -> Void)?
    private var finishUserScopePresentation: (@MainActor @Sendable (Bool) -> Void)?

    nonisolated let settingsCache: ReaderSettingsCache
    private(set) var userCloudConfigurationRevision: UUID {
        get { scopeAuthority.configuration }
        set { scopeAuthority.configuration = newValue }
    }
    #if DEBUG
        var injectedLegacyReadFailure = false
    #endif
    nonisolated let userDirectoryName: String
    nonisolated let readingCloudEnvironment: DataScope.Environment
    nonisolated let backup: BackupCoordinator
    nonisolated let userDataGate: UserDataWriteGate
    let sourceDefaults: UserDefaults
    nonisolated var userDevice: String { scopeAuthority.deviceAuthor }
    nonisolated let cloudSyncIntent: CloudSyncIntent
    nonisolated let shelf: ShelfSourceCoordinator
    nonisolated let libraryEvents: LibraryIndexEvents
    nonisolated let libraryDirectoryOverride: URL?
    init(
        core: ReaderIndex? = nil, libraryDirectory: URL? = nil, sourceDefaultsSuite: String? = nil,
        dataManagementWriter: StatisticsWriter? = nil, launchEnvironment: LaunchEnvironment = .production,
        readingCloudEnvironment: DataScope.Environment = .production,
        libraryDeletion: @escaping @Sendable (URL, Bool) throws -> Void = { url, permanently in
            if permanently {
                try FileManager.default.removeItem(at: url)
            } else {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        },
        libraryScan: (@Sendable (URL, [CloudDocumentItem]) throws -> [ScannedLibraryItem])? = nil
    ) {
        let scope = DataScopeAuthority(index: core, deviceAuthor: (try? core?.deviceAuthor()) ?? UUID().uuidString)
        let facade = ReaderFacadeLink()
        let reads = ScopedReads(scope: scope, facade: facade)
        let gate = ReadingWorkGate()
        let userDataGate = UserDataWriteGate()
        let events = LibraryIndexEvents(facade: facade)
        let restorations = RestorationHandle()
        let importer = ImportCoordinator(
            reads: reads, gate: gate, userDataGate: userDataGate, events: events,
            environment: launchEnvironment, restorations: restorations)
        self.restorations = restorations
        restoration = RestorationScheduler(reads: reads, imports: importer, readerGate: gate, handle: restorations)
        let deletionTokens = ReadingDeletionTokens()
        self.deletionTokens = deletionTokens
        scopeAuthority = scope
        scopedReads = reads
        readingWork = gate
        self.importer = importer
        self.userDataGate = userDataGate
        libraryEvents = events
        shelf = ShelfSourceCoordinator(
            reads: reads, events: events, imports: importer, userDataGate: userDataGate,
            launchEnvironment: launchEnvironment, libraryDirectory: libraryDirectory,
            libraryDeletion: libraryDeletion, libraryScan: libraryScan)
        dataSession = core?.session
        libraryDirectoryOverride = libraryDirectory
        self.readingCloudEnvironment = readingCloudEnvironment
        self.launchEnvironment = launchEnvironment
        #if DEBUG
            let capture = StoreShotCapture.decode(launchEnvironment.storeCapture)
            storeShotCapture = capture
            let storageFixtureShelf =
                capture?.selectedScene == .storageOverview && launchEnvironment.uiTestSession != nil ? libraryDirectory : nil
        #else
            let storageFixtureShelf: URL? = nil
        #endif
        let userDirectoryName =
            launchEnvironment.sessionArgument.map { "Moonread-UITests-\($0)" } ?? sourceDefaultsSuite.map { "Moonread-\($0)" }
            ?? (core == nil ? "Moonread" : "Moonread-Tests-\(UUID().uuidString)")
        self.userDirectoryName = userDirectoryName
        let defaults = sourceDefaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        sourceDefaults = defaults
        let sharedDefaults = DataSourceDefaults(value: defaults)
        let reader = ReaderDataCoordinator(
            reads: reads, facade: facade, importer: importer, readingWork: gate,
            userDataGate: userDataGate, restorations: restorations, defaults: sharedDefaults)
        self.reader = reader
        aiPreparation = AIPreparationCoordinator(reader: reader)
        let cloudSyncIntent = CloudSyncIntent(defaults: defaults, environment: readingCloudEnvironment)
        self.cloudSyncIntent = cloudSyncIntent
        let coverResources = CoverResourceLoader()
        self.coverResources = coverResources
        backup = BackupCoordinator(
            userDirectoryName: userDirectoryName, reads: reads, userDataGate: userDataGate,
            readerGate: gate, imports: importer, coverResources: coverResources, cloudSyncIntent: cloudSyncIntent,
            deletionTokens: deletionTokens, restorations: restorations,
            dataManagementWriter: dataManagementWriter, storageFixtureShelf: storageFixtureShelf)
        let writes = ScopedWrites(reads: reads, gate: userDataGate)
        self.writes = writes
        themeData = ThemeDataAccess(reads: reads, writes: writes, defaults: sharedDefaults)
        let metadata = BookMetadataCoordinator(
            reads: reads, writes: writes, tokens: deletionTokens, coverResources: coverResources, userDirectoryName: userDirectoryName)
        self.metadata = metadata
        publication = SystemPublicationCoordinator(
            reads: reads, defaults: sharedDefaults, launchEnvironment: launchEnvironment, libraryDirectoryOverride: libraryDirectory,
            metadata: metadata, cloudSyncIntent: cloudSyncIntent)
        settingsCache = ReaderSettingsCache(defaults: defaults)
        facade.attach(self)
    }
    func identityMayRun() -> Bool { !readingWork.hasForeground }

    func acquireUserDataOperation() async { await userDataGate.acquire() }
    func acquireCancellableUserDataOperation() async throws { try await userDataGate.acquireCancellable() }
    func releaseUserDataOperation() { userDataGate.release() }

    func installUserScopePresentation(
        prepare: @escaping @MainActor @Sendable () async throws -> Void,
        finish: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        prepareUserScopePresentation = prepare
        finishUserScopePresentation = finish
    }

    /// Rebind the App's existing authority, never create a parallel GRDB
    /// pool. The cloud owner has already retired the old transport.
    func selectReadingCloudScope(
        _ status: DataIdentityStatus,
        approval: CloudSyncCoordinator.Account?,
        lookup: @Sendable () async -> CloudSyncCoordinator.Identity,
        beforeRebind: (@MainActor @Sendable () async throws -> Void)? = nil,
        afterRebind: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) async throws -> DataScopeSelection {
        let cancellation = CloudScopeCancellation()
        return try await withTaskCancellationHandler {
            try cancellation.check()
            guard !changingUserScope else { throw ReadingDataError.busy }
            let old = try relationalUserIndex()
            let session = old.session
            let destination = try session.destination(status)
            if let approval {
                guard case .confirmed(let scope, true, _) = status, approval.scope == scope, scope != .local else {
                    throw ReaderError.CloudAccountChanged
                }
            }
            let releasedChange: ReadingDataLayoutUpgrade.AccountChange?
            let inheritedApproval: DataScope?
            if case .confirmed(let scope, _, let recordName?) = status {
                releasedChange = try releasedAccountChange(to: scope, recordName: recordName)
                inheritedApproval = releasedApproval(for: scope, change: releasedChange)
            } else {
                releasedChange = nil
                inheritedApproval = nil
            }
            let accountChange = try releasedChange.flatMap { change in
                let ownsAccount = try session.stillUsesReleasedAccount(change.old)
                return ownsAccount || (try? publishedUserSource()) == change.old ? change : nil
            }
            let claim = old.lease.scope == .local ? approval?.scope : nil
            let rebind = accountChange != nil || claim != nil || old.lease.scope != destination.scope
            let preparePresentation = beforeRebind ?? prepareUserScopePresentation
            let finishPresentation = afterRebind ?? finishUserScopePresentation
            if !rebind, approval == nil {
                try cancellation.check()
                let (_, selected) = try session.activate(status)
                if let inheritedApproval { cloudSyncIntent.approve(inheritedApproval) }
                await updateReadingScopePublication(status, selected)
                return selected
            }

            var handoffStarted = false
            var installed = false
            var ownsWriteGate = false
            do {
                if rebind {
                    scopeAuthority.publicationPending = true
                    await publication.setSystemReadingAccountPending(true)
                    handoffStarted = true
                    // Existing readers finish their own accepted position and
                    // statistics writes while they still have their old lease.
                    try await preparePresentation?()
                    try cancellation.check()
                    try await drainReadingScopeWork()
                }

                try await acquireCancellableUserDataOperation()
                ownsWriteGate = true
                try cancellation.check()
                let intent = cloudSyncIntent
                if let approval {
                    guard intent.requested, case .confirmed(let current) = await lookup(), current == approval else {
                        throw ReaderError.CloudAccountChanged
                    }
                    try cancellation.check()
                    guard intent.requested else { throw CancellationError() }
                } else if let accountChange {
                    guard case .confirmed(let current) = await lookup(), current.scope == accountChange.new else {
                        throw ReaderError.CloudAccountChanged
                    }
                    try cancellation.check()
                }

                if rebind {
                    // Seal only this installation's known active segments
                    // in the OLD file, after its reader/worker tasks finish.
                    let installation = try session.readingInstallationID()
                    try old.sealOwnedReadingSegments(installation: installation)
                    try cancellation.check()
                    userCloudConfigurationRevision = UUID()
                    await resetUserScopeMemory()
                    // On errors/cancel, retain the same session owner for
                    // D1 recovery; never hand out the old invalidated index.
                    core = nil
                }
                if let accountChange { try session.changeReleasedAccount(accountChange) }
                if let claim {
                    _ = try session.activate(.confirmed(claim, syncRequested: false))
                    try session.claimLocal(for: claim)
                    // A legal commit must finish its original owner's
                    // interrupted-move recovery. No other target can inherit it.
                }
                try cancellation.check()
                let (lease, selected) = try session.activate(status)
                if rebind {
                    let index = ReaderIndex(session: session, lease: lease)
                    try session.prepareIndex(dataDirectoryURL().appending(path: "reader.sqlite3"), token: lease)
                    try prepareUserIndex(index)
                    try session.prepareReadingHistory(lease, owner: session.readingInstallationID())
                    try cancellation.check()
                    scopeAuthority.installPrepared(index, deviceAuthor: userDevice)
                    installed = true
                }
                if let approval, selected.scope == approval.scope, selected.maySync {
                    try cancellation.check()
                    guard intent.requested else { throw CancellationError() }
                    intent.approve(approval.scope)
                } else if let inheritedApproval {
                    intent.approve(inheritedApproval)
                }
                await updateReadingScopePublication(status, selected)
                releaseUserDataOperation()
                ownsWriteGate = false
                if handoffStarted {
                    finishReadingScopeHandoff(invalidate: true)
                    await finishPresentation?(true)
                }
                return selected
            } catch {
                if handoffStarted {
                    if changingUserScope && (installed || core == nil) {
                        // This also finishes an already committed D1 move;
                        // it never retries or publishes an uncommitted claim.
                        core = nil
                        if let (lease, _) = try? session.activate(.unknown),
                            (try? session.prepareIndex(dataDirectoryURL().appending(path: "reader.sqlite3"), token: lease)) != nil
                        {
                            let index = ReaderIndex(session: session, lease: lease)
                            if (try? prepareUserIndex(index)) != nil { scopeAuthority.installPrepared(index, deviceAuthor: userDevice) }
                        }
                    }
                }
                if ownsWriteGate { releaseUserDataOperation() }
                if handoffStarted {
                    let rebound = installed || core?.lease != old.lease
                    // A refusal at the presentation preflight did not
                    // retire the old lease or any editor/observation.
                    if changingUserScope { finishReadingScopeHandoff(invalidate: rebound) }
                    await finishPresentation?(rebound)
                }
                throw error
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    func recoverReadingCloudZone(
        _ account: CloudSyncCoordinator.Account,
        presence: CloudAccountZoneRecovery.Presence?,
        lookup: @Sendable () async -> CloudSyncCoordinator.Identity,
        beforeClear: (@MainActor @Sendable () async throws -> Void)? = nil,
        afterClear: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) async throws -> CloudAccountZoneRecovery.Outcome {
        let cancellation = CloudScopeCancellation()
        return try await withTaskCancellationHandler {
            try cancellation.check()
            let index = try relationalUserIndex()
            guard index.lease.scope == account.scope, account.scope != .local else { throw DataV2Error.leaseExpired }
            let needsClear = try index.pendingCloudZoneClear()
            let finish = afterClear ?? finishUserScopePresentation
            let intent = cloudSyncIntent
            do {
                if needsClear {
                    scopeAuthority.publicationPending = true
                    await publication.setSystemReadingAccountPending(true)
                    let prepare = beforeClear ?? prepareUserScopePresentation
                    try await prepare?()
                    try cancellation.check()
                    try await drainReadingScopeWork()
                }
                let result: CloudAccountZoneRecovery.Outcome
                do {
                    try await acquireCancellableUserDataOperation()
                    defer { releaseUserDataOperation() }
                    try cancellation.check()
                    guard core === index, intent.requested, isReadingCloudApproved(account.scope),
                        case .confirmed(let current) = await lookup(), current == account
                    else {
                        throw ReaderError.CloudAccountChanged
                    }
                    try cancellation.check()
                    result = try index.recoverCloudZone(presence: presence, scope: account.scope, preparedToClear: needsClear) {
                        try cancellation.check()
                        guard intent.requested else { throw CancellationError() }
                    }
                }
                if needsClear {
                    if result == .reset {
                        userCloudConfigurationRevision = UUID()
                        await resetUserScopeMemory()
                        scopeAuthority.publicationPending = false
                        await publication.setSystemReadingAccountPending(false)
                    }
                    finishReadingScopeHandoff(invalidate: result == .reset)
                    await finish?(result == .reset)
                }
                return result
            } catch {
                if needsClear {
                    if changingUserScope { finishReadingScopeHandoff(invalidate: false) }
                    await finish?(false)
                }
                throw error
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func drainReadingScopeWork() async throws {
        importer.withSourceAdmission { changingUserScope = true }
        restorations.cancel()
        readingWork.cancelBackground()
        await importer.pauseForScopeChange()
        try await importer.waitForImportsIdle()
        await restoration.waitIdle()
        await importer.waitForUserRecovery()
        try await waitForReadingIdle(includingBackground: true)
        // Publication tokens are already retired; join submitted work.
        await publication.joinSubmissions()
    }

    private func resetUserScopeMemory() async {
        importer.resetScope()
        readingWork.clearSources()
        await reader.resetScope()
        await restoration.resetAttempts()
        deletionTokens.removeAll()
    }

    private func finishReadingScopeHandoff(invalidate: Bool) {
        changingUserScope = false
        if core != nil {
            importer.startUserRecovery()
            restoration.requestSchedule()
            publication.requestScopeResume()
        }
        if invalidate { NotificationCenter.default.post(name: .readingContinuationInvalidated, object: self) }
    }

    private func updateReadingScopePublication(_ status: DataIdentityStatus, _ selected: DataScopeSelection) async {
        if case .paused = status { return }
        let pending: Bool = if case .unknown = status { selected.scope != .local } else { false }
        scopeAuthority.publicationPending = pending
        await publication.setSystemReadingAccountPending(pending)
    }

    func waitForReadingIdle(includingBackground: Bool = false) async throws {
        try await readingWork.waitUntilIdle(background: includingBackground)
        // The last release may have cleared its hold before its cache reclaim finished.
        importer.withSourceAdmission {}
        try Task.checkCancellation()
    }

    func withReadingIdleWork<T: Sendable>(
        cancel: @escaping @Sendable () -> Void,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        while true {
            try await readingWork.waitUntilIdle()
            try Task.checkCancellation()
            guard !changingUserScope else { throw CancellationError() }
            if readingWork.tryStartBackground(cancel: cancel) { break }
        }
        defer { readingWork.finishBackground() }
        return try await operation()
    }

    func withForegroundOpening<T: Sendable>(operation: @Sendable () async throws -> T) async throws -> T {
        guard !changingUserScope else { throw CancellationError() }
        readingWork.holdOpening()
        restorations.cancelCurrentWork()
        defer { readingWork.releaseOpening() }
        try await readingWork.waitUntilIdle(foreground: false)
        try Task.checkCancellation()
        return try await operation()
    }

    nonisolated var testSession: String? { launchEnvironment.uiTestSession?.uuidString }
    // The normal app remains Moonread; injected stores and UI sessions own their caches.
    nonisolated var dataDirectoryName: String { userDirectoryName }
    nonisolated func dataDirectoryURL() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        .appending(path: dataDirectoryName, directoryHint: .isDirectory)
    }
    func legacyProductionDefaults() -> [String: Any] {
        guard libraryDirectoryOverride == nil, testSession == nil, let domain = Bundle.main.bundleIdentifier else { return [:] }
        return sourceDefaults.persistentDomain(forName: domain) ?? [:]
    }

    /// The released stores retain their original scope across account changes.
    func publishedUserSource() throws -> DataScope {
        guard let dataSession else { throw DataV2Error.migrationNotVerified }
        return try dataSession.legacyUserScope()
    }

    var releasedReadingLayout: ReadingDataLayoutUpgrade.Source? { dataSession?.releasedLayout }

    func removeAdoptedReleasedStoreAfterStartup() {
        guard !Task.isCancelled else { return }
        dataSession?.removeAdoptedReleasedStoreAfterStartup()
    }

    private func legacyBootstrapScope() throws -> DataScope? {
        guard let value = sourceDefaults.object(forKey: "Moonread.userOwner") else { return nil }
        guard let name = value as? String, !name.isEmpty else { throw DataV2Error.invalidOwnerState }
        return try .confirmed(container: CloudConfiguration.containerID, environment: readingCloudEnvironment, recordName: name)
    }

    func indexStore() throws -> ReaderIndex {
        guard !changingUserScope else { throw CancellationError() }
        if let core {
            return core
        }
        let directory = try dataDirectoryURL()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session: DataSession
        if let dataSession {
            session = dataSession
        } else {
            session = try DataSession(
                layout: DataLayout(applicationSupport: directory, environment: readingCloudEnvironment),
                confirmedLegacyOwner: try legacyBootstrapScope(),
                releasedDevelopmentApproval: cloudSyncIntent.releasedDevelopmentApproval)
            dataSession = session
        }
        let (lease, _) = try session.activate(.unknown)
        try session.prepareIndex(directory.appending(path: "reader.sqlite3"), token: lease, legacyDefaults: legacyProductionDefaults())
        let value = ReaderIndex(session: session, lease: lease)
        scopeAuthority.installIndex(value, deviceAuthor: try value.deviceAuthor())
        return value
    }

    nonisolated func settings() throws -> ReaderSettings { try settingsCache.get() }
    nonisolated func saveSettings(_ value: ReaderSettings) throws {
        try settingsCache.persist(value)
        publishReadingDataChange()
    }
    // Synthetic fixture uses an isolated UI-test store and the real file import
    // path. It is never created during normal app use or bundled as a novel.
    #if DEBUG
        func importFixture() async throws {
            guard testSession != nil, launchEnvironment.has(.progressive) else { return }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-\(testSession!)", isDirectory: true)
                .appendingPathComponent("渐进导入测试", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("月光下的归途.txt")
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil)
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.write(contentsOf: Data("第一章 月光入窗\n\n".utf8))
                let paragraph =
                    "　　林舟走出车站时，最后一班公交刚刚离开。风把路旁的树叶吹得沙沙作响，他在路灯下站了一会儿，终于认出了通往老街的方向。\n\n　　小店的灯还亮着。柜台后的老人抬起头，看见他手里的旧书，笑着往旁边挪了挪水杯。\n\n　　“回来啦？”\n\n　　他点点头，把书放在桌上。翻开的那一页里，夹着一张已经泛黄的车票。月光从窗沿慢慢移过来，照见了上面模糊的日期。\n\n"
                let block = Data(String(repeating: paragraph, count: 100).utf8)
                for _ in 0..<1000 { try handle.write(contentsOf: block) }
            }
            let shelfID = try await self.shelf.registerLibraryShelf(directory)
            try await self.shelf.refreshLibraryShelf(shelfID)
        }
    #endif

    func prepareReadAdmission(requiresUsers: Bool = true) throws -> DataScopeAuthority.Admission {
        if let admission = try scopeAuthority.readAdmission(requiresUsers: requiresUsers) { return admission }
        if requiresUsers { _ = try relationalUserIndex() } else { _ = try indexStore() }
        guard let admission = try scopeAuthority.readAdmission(requiresUsers: requiresUsers) else { throw CancellationError() }
        return admission
    }

}

extension AppDataService {
    func pauseImports() async { await importer.pauseImports() }

    func resumePausedImports() async { await importer.resumePausedImports() }
}
