import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary
import MoonreadReader
import SwiftData

/// Serializes blocking Rust and file-provider calls away from the main actor.
actor AppDataService {
    nonisolated let coverResources: CoverResourceLoader
    static let shared = AppDataServiceFactory.make(launchEnvironment: MoonreadApp.launchEnvironment)
    nonisolated let launchEnvironment: LaunchEnvironment
    #if DEBUG
        nonisolated let storeShotCapture: StoreShotCapture?
    #endif
    var systemPublication = SystemReadingPublication()
    nonisolated let reader: ReaderDataCoordinator
    nonisolated let importer: ImportCoordinator
    let readingWork: ReadingWorkGate
    nonisolated let scopeAuthority: DataScopeAuthority
    let scopedReads: ScopedReads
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
    var recentRestorationTask: Task<Void, Never>?
    var recentRestorationWork: RecentRestorationWork?
    var recentRestorationRequested = false
    var recentRestorationActive = true
    var recentRestorationGeneration = UUID()
    var recentRestorationAttempts: [String: String] = [:]
    var recentRestorationBeforeRead: (@Sendable (String) async -> Void)?
    var recentRestorationBeforeCommit: (@Sendable () async -> Void)?

    nonisolated let settingsCache: ReaderSettingsCache
    private(set) var userCloudConfigurationRevision: UUID {
        get { scopeAuthority.configuration }
        set { scopeAuthority.configuration = newValue }
    }
    #if DEBUG
        var injectedLegacyReadFailure = false
    #endif
    nonisolated let userDirectoryName: String
    let readingCloudEnvironment: DataScope.Environment
    nonisolated let backup: BackupCoordinator
    nonisolated let userDataGate: UserDataWriteGate
    var metadataImportDeletionTokens: [String: UUID] = [:]
    var shownCandidates: [String: MarkBaseline] = [:]
    var undoCandidates: [String: MarkUndo] = [:]
    let sourceDefaults: UserDefaults
    private(set) var userDevice: String
    nonisolated let cloudSyncIntent: CloudSyncIntent
    nonisolated let shelf: ShelfSourceCoordinator
    nonisolated let libraryEvents: LibraryIndexEvents
    let libraryDirectoryOverride: URL?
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
        let scope = DataScopeAuthority(index: core)
        let facade = ReaderFacadeLink()
        let reads = ScopedReads(scope: scope, facade: facade)
        let gate = ReadingWorkGate()
        let userDataGate = UserDataWriteGate()
        let events = LibraryIndexEvents(facade: facade)
        let importer = ImportCoordinator(scope: scope, gate: gate)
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
        reader = ReaderDataCoordinator(reads: reads, facade: facade, importer: importer)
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
        userDevice = (try? core?.deviceAuthor()) ?? UUID().uuidString
        let cloudSyncIntent = CloudSyncIntent(defaults: defaults, environment: readingCloudEnvironment)
        self.cloudSyncIntent = cloudSyncIntent
        let coverResources = CoverResourceLoader()
        self.coverResources = coverResources
        backup = BackupCoordinator(
            userDirectoryName: userDirectoryName, reads: reads, userDataGate: userDataGate,
            readerGate: gate, imports: importer, coverResources: coverResources, cloudSyncIntent: cloudSyncIntent,
            dataManagementWriter: dataManagementWriter, storageFixtureShelf: storageFixtureShelf)
        settingsCache = ReaderSettingsCache(defaults: defaults)
        facade.attach(self)
    }
    var aiPreparations: [String: AIPreparationEntry] = [:]
    func identityMayRun() -> Bool { !readingWork.hasForeground }

    func acquireUserDataOperation() async { await userDataGate.acquire() }
    func acquireCancellableUserDataOperation() async throws { try await userDataGate.acquireCancellable() }
    func releaseUserDataOperation() { userDataGate.release() }

    func localReadingWriteLease(_ key: String) -> UUID {
        let key = DataIdentity.canonical(key)
        if let token = metadataImportDeletionTokens[key] { return token }
        let token = UUID()
        metadataImportDeletionTokens[key] = token
        return token
    }

    /// Called with the write gate held, before metadata can use an old preview.
    func finishReadingDataDeletion(_ deleted: Set<String>) {
        for key in deleted { metadataImportDeletionTokens[key] = nil }
        cancelRecentRestoration()
    }

    func reclaimImportsAfterReadingDataDeletion(_ admission: DataScopeAuthority.Admission) throws -> Bool {
        guard identityMayRun(), try indexStore() === admission.index else { return false }
        try scopeAuthority.validate(admission)
        try importer.reclaimImports(admission.index, on: self)
        return true
    }

    func continuePendingReadingData(_ item: PendingReadingData, admission: DataScopeAuthority.Admission) throws {
        try scopeAuthority.validate(admission)
        try relationalUserIndex().requirePendingReadable(item.id)
        guard item.canResume else { throw ReadingDataError.changed }
        try importer.resumeImport(item.bookID, on: self)
    }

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
                updateReadingScopePublication(status, selected)
                return selected
            }

            var handoffStarted = false
            var installed = false
            var ownsWriteGate = false
            do {
                if rebind {
                    systemPublication.verifiedScopePublicationPending = true
                    setSystemReadingAccountPending(true)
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
                    resetUserScopeMemory()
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
                    scopeAuthority.installPrepared(index)
                    installed = true
                }
                if let approval, selected.scope == approval.scope, selected.maySync {
                    try cancellation.check()
                    guard intent.requested else { throw CancellationError() }
                    intent.approve(approval.scope)
                } else if let inheritedApproval {
                    intent.approve(inheritedApproval)
                }
                updateReadingScopePublication(status, selected)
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
                            if (try? prepareUserIndex(index)) != nil { scopeAuthority.installPrepared(index) }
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
                    systemPublication.verifiedScopePublicationPending = true
                    setSystemReadingAccountPending(true)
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
                        resetUserScopeMemory()
                        systemPublication.verifiedScopePublicationPending = false
                        setSystemReadingAccountPending(false)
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
        changingUserScope = true
        recentRestorationActive = false
        cancelRecentRestoration()
        readingWork.cancelBackground()
        importer.pauseForScopeChange(on: self)
        try await waitForImportsIdle()
        await waitForRecentRestoration()
        await importer.waitForUserRecovery(on: self)
        while readingWork.hasForeground || readingWork.hasBackground {
            try await readingWork.waitForChange(on: self)
        }
        // Publication tokens are already retired; join submitted work.
        await systemPublication.spotlightTask?.value
        await systemPublication.exposureTask?.value
    }

    private func resetUserScopeMemory() {
        importer.resetScope(on: self)
        readingWork.clearSources()
        shownCandidates.removeAll()
        undoCandidates.removeAll()
        recentRestorationAttempts.removeAll()
        metadataImportDeletionTokens.removeAll()
    }

    private func finishReadingScopeHandoff(invalidate: Bool) {
        changingUserScope = false
        recentRestorationActive = importer.appActive
        if core != nil {
            startUserRecovery()
            scheduleRecentRestoration()
        }
        if invalidate { NotificationCenter.default.post(name: .readingContinuationInvalidated, object: self) }
    }

    private func updateReadingScopePublication(_ status: DataIdentityStatus, _ selected: DataScopeSelection) {
        if case .paused = status { return }
        let pending: Bool = if case .unknown = status { selected.scope != .local } else { false }
        systemPublication.verifiedScopePublicationPending = pending
        setSystemReadingAccountPending(pending)
    }

    func waitForReadingIdle() async throws {
        while readingWork.hasForeground { try await readingWork.waitForChange(on: self) }
        try Task.checkCancellation()
    }

    func withReadingIdleWork<T: Sendable>(
        cancel: @escaping @Sendable () -> Void,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        while readingWork.hasForeground || readingWork.hasBackground { try await readingWork.waitForChange(on: self) }
        try Task.checkCancellation()
        guard !changingUserScope else { throw CancellationError() }
        readingWork.startBackground(cancel: cancel)
        defer { readingWork.finishBackground() }
        return try await operation()
    }

    func withForegroundOpening<T: Sendable>(operation: @Sendable () async throws -> T) async throws -> T {
        guard !changingUserScope else { throw CancellationError() }
        readingWork.holdOpening()
        recentRestorationWork?.cancel()
        defer { readingWork.releaseOpening() }
        while readingWork.hasBackground { try await readingWork.waitForChange(on: self) }
        try Task.checkCancellation()
        return try await operation()
    }

    var testSession: String? { launchEnvironment.uiTestSession?.uuidString }
    // The normal app remains Moonread; injected stores and UI sessions own their caches.
    nonisolated var dataDirectoryName: String { userDirectoryName }
    func dataDirectoryURL() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        .appending(path: dataDirectoryName, directoryHint: .isDirectory)
    }
    // Internal text/file capability. UI-facing user data comes from domain
    // queries below; index tasks never build shared user projections.
    func persistSystemCatalogScope(_ scope: String) throws {
        guard let dataSession else { throw DataV2Error.migrationNotVerified }
        try dataSession.updateSystemCatalogueScope(scope)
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
        userDevice = try value.deviceAuthor()
        core = value
        return value
    }

    func sample() async throws -> BookInfo {
        let text = try await fixedReaderRead { try $0.prepareSample() }
        return try await book(text.id)
    }
    func book(_ id: String) async throws -> BookInfo { try await snapshot(id).book }
    nonisolated func settings() throws -> ReaderSettings { try settingsCache.get() }
    func saveSettings(_ value: ReaderSettings) throws {
        let json = try encodeReaderSettings(value: value)
        _ = try decodeReaderSettings(json: json)
        sourceDefaults.set(json, forKey: "Moonread.readerSettings")
        settingsCache.set(value)
        dataChanged()
    }
    func correctChapter(_ id: String, offset: UInt64, title: String, level: UInt32, excluded: Bool = false) async throws {
        guard level <= 1, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 80,
            !title.contains("\n"), !title.contains("\r")
        else { throw ReaderError.InvalidRange }
        let admission = try indexStore().lease
        try await acquireCancellableUserDataOperation()
        defer { releaseUserDataOperation() }
        try Task.checkCancellation()
        let index = try relationalUserIndex()
        guard admission == index.lease else { throw CancellationError() }
        try index.correctChapter(
            bookID: id, offset: offset, title: title, level: level, excluded: excluded,
            device: userDevice, now: { userValueClock })
        dataChanged()
    }
    func restoreChapterCorrections(_ id: String) async throws {
        let admission = try indexStore().lease
        try await acquireCancellableUserDataOperation()
        defer { releaseUserDataOperation() }
        try Task.checkCancellation()
        let index = try relationalUserIndex()
        guard admission == index.lease else { throw CancellationError() }
        try index.restoreChapterCorrections(bookID: id, device: userDevice, now: { userValueClock })
        dataChanged()
    }
    func savePosition(bookID: String, offset: UInt64, at now: Int64? = nil, admission: DataSessionLease? = nil) async throws {
        try await writePosition(bookID, offset: offset, at: now, admission: admission)
    }

    func window(book: BookInfo, offset: UInt64) async throws -> ReadingWindow {
        let frame = try await reader.frame(book.id, offset: offset)
        return ReadingWindow(frame: frame)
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

    func fixedReaderRead<Value: Sendable>(_ read: @escaping @Sendable (ReaderIndex) throws -> Value) async throws -> Value {
        try await scopedReads.run(on: prepareReadAdmission(), read)
    }

    func snapshot(_ id: String) async throws -> ReadingSnapshot {
        try await scopedReads.snapshot(id, on: prepareReadAdmission())
    }

    func marks(_ id: String, kind: MarkKind, offset: UInt32, snapshot: NoteCandidates? = nil) async throws -> MarkPage {
        let values = try await userMarks(id, kind: kind, snapshot: snapshot), start = min(Int(offset), values.count),
            end = min(start + 60, values.count)
        return MarkPage(items: Array(values[start..<end]), hasMore: end < values.count)
    }
    func annotations(_ id: String, start: UInt64, end: UInt64) async throws -> [ReaderMark] {
        try await annotationWindow(id, start: start, end: end).marks
    }
    func bookmarkPositions(_ id: String, start: UInt64, end: UInt64) async throws -> [UInt64] {
        try await userMarks(id, kind: .bookmark).filter { $0.startUtf8 >= start && $0.startUtf8 < end }.map(\.startUtf8)
    }
    func toggleBookmark(_ id: String, at offset: UInt64, admission: DataSessionLease? = nil) async throws -> Bool {
        try await changeBookmark(id, offset: offset, ensure: false, admission: admission) != nil
    }
    func ensureBookmark(_ id: String, at offset: UInt64, admission: DataSessionLease? = nil) async throws -> ReaderMark {
        guard let mark = try await changeBookmark(id, offset: offset, ensure: true, admission: admission)
        else { throw ReaderError.InvalidRange }
        return mark
    }
    func hasBookmark(_ id: String, at offset: UInt64) async throws -> Bool {
        try await userMarks(id, kind: .bookmark).contains { $0.startUtf8 == offset }
    }
    func textContext(_ id: String, at offset: UInt64, before: UInt32, after: UInt32) async throws -> TextRange {
        try await scopedReads.run(on: prepareReadAdmission(requiresUsers: false)) {
            try $0.textContext(bookId: id, offsetUtf8: offset, beforeParagraphs: before, afterParagraphs: after)
        }
    }
    func paragraph(_ id: String, containing offset: UInt64) async throws -> TextRange {
        try await scopedReads.run(on: prepareReadAdmission(requiresUsers: false)) {
            try $0.paragraphRange(bookId: id, containingUtf8: offset)
        }
    }
    func annotate(_ id: String, start: UInt64, end: UInt64, admission: DataSessionLease? = nil) async throws -> ReaderMark {
        let edit = try await prepareUserAnnotation(id, start: start, end: end, admission: admission)
        if edit.baselines.values.contains(where: AnnotationReduction.conflicts) {
            throw UserDataConflict(candidates: edit.baselines.values.flatMap { $0 })
        }
        return try await saveUserNote(edit, text: edit.note)
    }
    func mark(_ id: String) async throws -> ReaderMark { try readAnnotationMark(id) }
    func prepareAnnotation(_ id: String, start: UInt64, end: UInt64, admission: DataSessionLease? = nil) async throws -> AnnotationEdit {
        try await prepareUserAnnotation(id, start: start, end: end, admission: admission)
    }
    func saveNote(_ edit: AnnotationEdit, text: String) async throws -> ReaderMark { try await saveUserNote(edit, text: text) }
    func deleteMarks(_ ids: [String], deleted: Bool, expected: NoteCandidates? = nil) async throws {
        try await userDeleteMarks(ids, deleted: deleted, expected: expected)
    }
    /// Verify access for callers that need the original without opening a reader.
    func prepareSourceFile(_ file: SourceFile, progress: @escaping @Sendable (Double?) -> Void = { _ in }) async throws {
        try await withForegroundOpening {
            try await self.importer.prepareOriginalSourceFile(file, progress: progress, on: self)
        }
    }

    func openSourceFile(
        _ file: SourceFile, diagnostic: ReaderOpenTrace? = nil,
        progress: (@Sendable (Double?) -> Void)? = nil
    ) async throws -> ReadingLease {
        try await importer.openSourceFile(file, diagnostic: diagnostic, progress: progress, on: self)
    }

    func openSourceFile(_ file: SourceFile, trackReadingSource: Bool) async throws -> ReadingLease {
        readingWork.holdOpening()
        recentRestorationWork?.cancel()
        defer { readingWork.releaseOpening() }
        return try await importer.readSourceForOpening(file, trackReadingSource: trackReadingSource, progress: nil, on: self)
    }

    func prepareColdLaunchReading(_ record: ColdLaunchReading.Record) async throws -> (LibraryEntry, ReadingLease) {
        try await withForegroundOpening {
            try await self.readColdLaunchSource(record)
        }
    }

    private func readColdLaunchSource(_ record: ColdLaunchReading.Record) async throws -> (LibraryEntry, ReadingLease) {
        let index = try indexStore()
        guard record.environment == readingCloudEnvironment, record.source.scope == index.lease.scope,
            systemPublication.verifiedScopePublicationPending != true
        else { throw ReaderError.NotFound }
        let sources = try await fixedReaderRead { try $0.systemBookSources(sha: record.source.sha) }
        guard let entry = sources.first(where: { $0.entry.id == record.source.fileID && !$0.reconnect })?.entry,
            try indexStore() === index
        else { throw ReaderError.NotFound }
        let lease = try await importer.readSourceForOpening(
            entry.source, trackReadingSource: true, progress: nil, currentCopyOnly: true, on: self)
        try await waitForImportFinish(lease.id)
        let snapshot = try await snapshot(lease.id)
        guard snapshot.preparation.isComplete, snapshot.readablePrefix == .readable,
            snapshot.book.readingKey.formalSHA256 == record.source.sha,
            lease.writeAdmission == index.lease, try indexStore() === index,
            systemPublication.verifiedScopePublicationPending != true
        else { throw ReaderError.NotFound }
        return (entry, lease)
    }

    func openReading(_ id: String, diagnostic: ReaderOpenTrace? = nil) throws -> ReadingLease {
        readingWork.holdOpening()
        recentRestorationWork?.cancel()
        defer { readingWork.releaseOpening() }
        diagnostic?.mark("lease.actor.begin")
        defer { diagnostic?.mark("lease.actor.return") }
        // Check the body and register its lease in the same admission as a source open.
        return try importer.withSourceAdmission {
            let index = try indexStore()
            _ = try index.importStatus(bookId: id)
            return retainReading(id, index: index)
        }
    }

    func retainReading(_ id: String, index: ReaderIndex, sourceFileID: String? = nil) -> ReadingLease {
        readingWork.holdReader(id, sourceFileID: sourceFileID)
        recentRestorationWork?.cancel()
        return ReadingLease(id: id, service: reader, writeAdmission: index.lease)
    }

    func releaseReading(_ id: String) {
        readingWork.releaseReader(id)
        importer.reclaimReleasedImport(id, on: self)
        scheduleRecentRestoration()
    }

}

extension AppDataService {
    func startUserRecovery() { importer.startUserRecovery(on: self) }
    func resumeImport(_ id: String) throws { try importer.resumeImport(id, on: self) }
    func waitForImportFinish(_ id: String) async throws { try await importer.waitForImportFinish(id, on: self) }
    func waitForImportsIdle() async throws { try await importer.waitForImportsIdle(on: self) }
    func reclaimImports(_ index: ReaderIndex) throws { try importer.reclaimImports(index, on: self) }
    func promoteUserData(_ id: String, retry: Bool = false) async throws {
        try await importer.promoteUserData(id, retry: retry, on: self)
    }

    func pauseFileImports(_ ids: Set<String>) { importer.pauseFileImports(ids, on: self) }

    func pauseImports() {
        recentRestorationActive = false
        cancelRecentRestoration()
        importer.pauseImports(on: self)
    }

    func resumePausedImports() {
        importer.markAppActive(on: self)
        guard !changingUserScope else { return }
        recentRestorationActive = true
        scheduleRecentRestoration()
        importer.resumePausedImports(on: self)
    }
}
