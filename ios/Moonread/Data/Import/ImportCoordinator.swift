import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadReader
import OSLog
import Synchronization

actor ImportCoordinator {
    private nonisolated let executor = BlockingActorExecutor("moonread.data.import")
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    nonisolated let reads: ScopedReads
    let userDataGate: UserDataWriteGate
    private let events: LibraryIndexEvents
    private let environment: LaunchEnvironment
    private let restorations: RestorationHandle

    private var scope: DataScopeAuthority { reads.scope }

    private struct WorkState {
        var jobs: [String: SourceImportWork] = [:]
        var automaticallyPaused: Set<String> = []
        var requestedResumes: Set<String> = []
        var appActive = true
        var recoveryTask: Task<Void, Never>?
        var recoveredImports = false
        var pendingPromotionIDs: Set<String> = []
        var promotedUserKeys: Set<String> = []
    }

    private struct ChangeWaiter {
        let continuation: CheckedContinuation<Void, Error>
        let timeout: Task<Void, Never>
    }

    private struct Changes {
        var revisions: [String: UInt64] = [:]
        var waiters: [String: [UUID: ChangeWaiter]] = [:]
    }

    // Source admission keeps registration, promotion and cache/shelf commits atomic.
    private nonisolated let work = Mutex(WorkState())
    private nonisolated let sourceAdmission = Mutex(())

    /// Keep final source validation and job registration out of the synchronous
    /// cloud handoff commit. Neither side waits for I/O while holding this gate.
    nonisolated func withSourceAdmission<Value>(_ operation: () throws -> Value) rethrows -> Value {
        try sourceAdmission.withLock { _ in try operation() }
    }
    private nonisolated let changes = Mutex(Changes())
    private nonisolated let gate: ReadingWorkGate

    init(
        reads: ScopedReads, gate: ReadingWorkGate, userDataGate: UserDataWriteGate,
        events: LibraryIndexEvents, environment: LaunchEnvironment, restorations: RestorationHandle
    ) {
        self.reads = reads
        self.gate = gate
        self.userDataGate = userDataGate
        self.events = events
        self.environment = environment
        self.restorations = restorations
    }

    private func indexStore() throws -> ReaderIndex {
        guard let admission = try scope.readAdmission(requiresUsers: false) else { throw CancellationError() }
        return admission.index
    }

    private func retainReading(_ id: String, index: ReaderIndex, sourceFileID: String?) throws -> ReadingLease {
        let reader = try reads.facade.requireService().reader
        gate.holdReader(id, sourceFileID: sourceFileID)
        restorations.cancel()
        return ReadingLease(id: id, service: reader, writeAdmission: index.lease)
    }

    nonisolated var hasRunningImports: Bool { work.withLock { !$0.jobs.isEmpty } }
    nonisolated var appActive: Bool { work.withLock { $0.appActive } }
    nonisolated var protectedImportIDs: Set<String> { work.withLock { $0.pendingPromotionIDs.union($0.jobs.keys) } }
    nonisolated var protectedBookIDs: Set<String> { gate.readingIDs.union(protectedImportIDs) }

    nonisolated func readingChangeRevision(_ id: String) -> UInt64 {
        ReaderOpenDiagnostics.worker(id, "revision.actor.begin")
        defer { ReaderOpenDiagnostics.worker(id, "revision.actor.return") }
        return changes.withLock { $0.revisions[id, default: 0] }
    }

    func readingChanged(_ id: String) {
        let waiters = changes.withLock { state in
            state.revisions[id, default: 0] += 1
            return state.waiters.removeValue(forKey: id)
        }
        for waiter in (waiters ?? [:]).values {
            waiter.timeout.cancel()
            waiter.continuation.resume()
        }
    }

    func waitForChange(
        _ id: String, after: UInt64, timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
        let token = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let registered = changes.withLock { state in
                    guard !Task.isCancelled, state.revisions[id, default: 0] <= after else { return false }
                    let task = Task { [weak self] in
                        do { try await sleep(timeout) } catch { return }
                        await self?.finishReadingWait(id, token: token, cancelled: false)
                    }
                    state.waiters[id, default: [:]][token] = ChangeWaiter(continuation: continuation, timeout: task)
                    return true
                }
                if !registered { continuation.resume() }
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.finishReadingWait(id, token: token, cancelled: true) }
        }
    }

    private func finishReadingWait(_ id: String, token: UUID, cancelled: Bool) {
        guard
            let waiter = changes.withLock({ state -> ChangeWaiter? in
                let waiter = state.waiters[id]?.removeValue(forKey: token)
                if state.waiters[id]?.isEmpty == true { state.waiters[id] = nil }
                return waiter
            })
        else { return }
        waiter.timeout.cancel()
        if cancelled { waiter.continuation.resume(throwing: CancellationError()) } else { waiter.continuation.resume() }
    }

    nonisolated func readingWaiterCount(_ id: String) -> Int { changes.withLock { $0.waiters[id]?.count ?? 0 } }

    /// Check this job and register the wait on the same isolation as worker
    /// replacement. The gap before a queued resume is not an idle state.
    func waitForImportFinish(_ id: String) async throws {
        while true {
            try Task.checkCancellation()
            let revision = readingChangeRevision(id)
            guard withSourceAdmission({ work.withLock { $0.jobs[id] != nil } }) else { return }
            try await waitForChange(id, after: revision, timeout: .seconds(1))
        }
    }

    func waitForImportsIdle() async throws {
        while let id = withSourceAdmission({ work.withLock { $0.jobs.keys.first } }) { try await waitForImportFinish(id) }
    }

    func pauseForScopeChange() {
        let (recovery, ids) = work.withLock { ($0.recoveryTask, Array($0.jobs.keys)) }
        recovery?.cancel()
        for id in ids { pauseImport(id) }
    }

    nonisolated func resetScope() {
        work.withLock {
            $0.recoveredImports = false
            $0.pendingPromotionIDs.removeAll()
            $0.promotedUserKeys.removeAll()
            $0.automaticallyPaused.removeAll()
            $0.requestedResumes.removeAll()
        }
    }

    func releaseReading(_ id: String) {
        withSourceAdmission {
            gate.releaseReader(id)
            reclaimReleasedImport(id)
        }
    }

    private func reclaimReleasedImport(_ id: String) {
        if gate.hasReader(id) {
            ReaderOpenDiagnostics.worker(id, "reclaim.skip.lease")
            return
        }
        let protection = work.withLock {
            (running: $0.jobs[id] != nil, pending: $0.pendingPromotionIDs.contains(id), promoted: $0.promotedUserKeys.contains(id))
        }
        if protection.running {
            ReaderOpenDiagnostics.worker(id, "reclaim.skip.importWork")
            return
        }
        if protection.pending {
            ReaderOpenDiagnostics.worker(id, "reclaim.skip.pendingPromotion")
            return
        }
        if !protection.promoted {
            ReaderOpenDiagnostics.worker(id, "reclaim.skip.notPromoted")
            return
        }
        guard let core = scope.index else {
            ReaderOpenDiagnostics.worker(id, "reclaim.skip.noCore")
            return
        }
        guard (try? core.reclaimCompletedImport(bookId: id, userPromotionCommitted: true)) == true else {
            ReaderOpenDiagnostics.worker(id, "reclaim.skip.coreRetainedOrError")
            return
        }
        ReaderOpenDiagnostics.worker(id, "reclaim.success")
        work.withLock { _ = $0.promotedUserKeys.remove(id) }
        changes.withLock { $0.revisions[id] = nil }
    }

    func reclaimImports(_ core: ReaderIndex) throws {
        try withSourceAdmission { try reclaimAdmittedImports(core) }
    }

    private func reclaimAdmittedImports(_ core: ReaderIndex) throws {
        ReaderOpenDiagnostics.background("reclaim.begin")
        defer { ReaderOpenDiagnostics.background("reclaim.return") }
        let reading = gate.readingIDs
        let (running, promoted) = work.withLock { (Set($0.jobs.keys), $0.promotedUserKeys) }
        let remaining = Set(
            try core.reclaimCompletedImports(
                retainedBookIds: Array(protectedBookIDs), promotedReadingBookIDs: promoted))
        work.withLock { $0.promotedUserKeys.formIntersection(remaining) }
        changes.withLock { state in
            let retained = remaining.union(reading).union(running).union(state.waiters.keys)
            state.revisions = state.revisions.filter { retained.contains($0.key) }
        }
    }

    private func startImport(
        title: String, descriptor: ImportSource, encoding: String?, currentCopyOnly: Bool = false
    ) throws -> String {
        let core = try indexStore()
        var source = descriptor
        source.encoding = encoding
        let control = try core.createImport(title: title, source: source)
        launchImport(core: core, control: control, descriptor: source, encoding: encoding, currentCopyOnly: currentCopyOnly)
        return control.bookId()
    }

    private func launchImport(
        core: ReaderIndex, control: ImportControl, descriptor: ImportSource, encoding: String?,
        currentCopyOnly: Bool = false
    ) {
        let job = SourceImportWork(
            core: core, control: control, source: descriptor, encoding: encoding, currentCopyOnly: currentCopyOnly,
            diagnosticGateDelay: environment.readerOpen.gateDelay)
        let id = control.bookId(), token = job.token
        work.withLock { $0.jobs[id] = job }
        job.start { [weak self] event in
            Task(priority: .userInitiated) {
                guard let self else { return }
                await self.receiveImportEvent(id, token: token, event: event)
            }
        }
        readingChanged(id)
    }

    private func receiveImportEvent(_ id: String, token: UUID, event: SourceImportEvent) async {
        guard work.withLock({ $0.jobs[id]?.token == token }) else { return }
        ReaderOpenDiagnostics.worker(id, "service_" + event.name)
        if case .finished(let changedShelf) = event {
            if let changedShelf { events.publish(shelfID: changedShelf) }
            await importFinished(id)
        } else {
            readingChanged(id)
        }
    }

    private func importFinished(_ id: String) async {
        defer {
            publishReadingDataChange()
            if let shelf = reads.facade.service?.shelf { Task { await shelf.importDidFinish() } }
        }
        let job = withSourceAdmission {
            let (job, shouldResume) = work.withLock { state in
                let job = state.jobs.removeValue(forKey: id)
                let requested = state.requestedResumes.remove(id) != nil
                let automatic = state.automaticallyPaused.remove(id) != nil
                if (requested || automatic) && !state.appActive { state.automaticallyPaused.insert(id) }
                return (job, (requested || automatic) && state.appActive)
            }
            // Waiters can run independently now. Publish the terminal change only
            // after removing the old worker and handling a queued resume.
            if shouldResume { try? resumeImportAdmitted(id) }
            return job
        }
        readingChanged(id)
        guard let job, let core = scope.index, core === job.core else { return }
        if (try? core.importStatus(bookId: id).phase) == .complete {
            let admission = DataScopeAuthority.Admission(index: core, configuration: scope.configuration)
            try? await promoteUserData(id, admission: admission)
            guard (try? scope.validate(admission)) != nil else { return }
            if !scope.changing, let key = try? core.resolveBookIdentity(bookId: id).key, case .formal = key {
                NotificationCenter.default.post(
                    name: .libraryIdentityChanged, object: nil,
                    userInfo: [
                        "keys": [key.storageKey, ReadingKey.pending(bookId: id).storageKey],
                        "fileIDs": job.source.fileID.map { [$0] } ?? [],
                    ])
            }
        }
        withSourceAdmission { reclaimReleasedImport(id) }
    }

    private func relocatedImportSource(_ source: ImportSource) throws -> ImportSource {
        guard let fileID = source.fileID else { return source }
        let entry = try indexStore().sourceFileLocation(fileId: fileID)
        let shelf = try indexStore().libraryShelf(entry.shelfId)
        return ImportSource(
            rootBookmark: Data(shelf.bookmark), relativePath: entry.relativePath,
            encoding: source.encoding, fileID: fileID, expectedRawSHA: source.expectedRawSHA)
    }

    private func resumeSystemInterruptedImport(_ id: String) throws {
        if try indexStore().importStatus(bookId: id).phase == .paused { try resumeImportAdmitted(id) }
    }

    private func pauseImport(_ id: String) {
        let job = work.withLock {
            $0.requestedResumes.remove(id)
            $0.automaticallyPaused.remove(id)
            return $0.jobs[id]
        }
        guard let job else { return }
        job.cancel()
        try? job.core.failImport(control: job.control, error: .Paused)
        readingChanged(id)
    }

    func pauseFileImports(_ fileIDs: Set<String>) {
        let ids = work.withLock { state in
            state.jobs.compactMap { id, job in job.source.fileID.map(fileIDs.contains) == true ? id : nil }
        }
        for id in ids { pauseImport(id) }
    }

    func pauseImports() {
        let ids = work.withLock {
            $0.appActive = false
            return Array($0.jobs.keys)
        }
        restorations.cancel()
        for id in ids {
            let wasActive =
                (try? indexStore().importStatus(bookId: id)).map { [.preparing, .importing, .finalizing].contains($0.phase) }
                ?? false
            pauseImport(id)
            if wasActive { work.withLock { _ = $0.automaticallyPaused.insert(id) } }
        }
    }

    func resumePausedImports() {
        work.withLock { $0.appActive = true }
        guard !scope.changing else { return }
        reads.facade.service?.restoration.requestSchedule()
        let ids = work.withLock { state in
            let ids = state.automaticallyPaused.filter { state.jobs[$0] == nil }
            state.automaticallyPaused.subtract(ids)
            return ids
        }
        for id in ids { try? withSourceAdmission { try resumeImportAdmitted(id) } }
    }

    func resumeImport(_ id: String, admission: DataScopeAuthority.Admission? = nil) async throws {
        let snapshot: DataScopeAuthority.Admission
        if let admission { snapshot = admission } else { snapshot = try await reads.admission(requiresUsers: false) }
        try withSourceAdmission {
            try scope.validate(snapshot)
            try resumeImportAdmitted(id)
        }
    }

    func reclaimAfterDeletion(_ admission: DataScopeAuthority.Admission) throws -> Bool {
        try withSourceAdmission {
            guard !gate.hasForeground, !scope.changing else { return false }
            try scope.validate(admission)
            try reclaimAdmittedImports(admission.index)
            return true
        }
    }

    private func resumeImportAdmitted(_ id: String) throws {
        guard !scope.changing else { throw CancellationError() }
        guard !work.withLock({ $0.jobs[id] != nil }) else {
            // Keep the request until the old file accessor releases its scope.
            if [.paused, .failed].contains(try indexStore().importStatus(bookId: id).phase) {
                work.withLock { _ = $0.requestedResumes.insert(id) }
            }
            return
        }
        let core = try indexStore()
        guard let source = try core.importSource(id) else { throw CocoaError(.fileReadNoPermission) }
        let descriptor = try relocatedImportSource(source)
        launchImport(
            core: core, control: try core.resumeImport(bookId: id), descriptor: descriptor, encoding: descriptor.encoding)
    }

    /// Encoding controls are optional when the lease can still read prepared text.
    func readingDecoding(_ id: String) -> String? {
        let logger = Logger(subsystem: "dev.moonread.Moonread", category: "ReaderSource")
        do {
            guard let origin = try indexStore().importSource(id) else {
                logger.notice("Encoding controls unavailable: source record missing")
                return nil
            }
            return try relocatedImportSource(origin).encoding ?? "auto"
        } catch {
            let failure = error as NSError
            logger.warning("Encoding controls unavailable: \(failure.domain, privacy: .public) / \(failure.code)")
            return nil
        }
    }

    func restartImport(_ id: String, encoding: String?) async throws -> ReadingLease {
        try Task.checkCancellation()
        let admission = try await reads.admission(requiresUsers: false)
        let core = admission.index
        guard let source = try core.importSource(id) else { throw CocoaError(.fileReadNoPermission) }
        var descriptor = try relocatedImportSource(source)
        let raw = try await SourceDecodingRead().read(bookmark: descriptor.rootBookmark, relativePath: descriptor.relativePath)
        try scope.validate(admission)
        let decoding = try await prepareSourceDecoding(raw: raw, selection: encoding ?? "auto")
        try Task.checkCancellation()
        return try withSourceAdmission {
            guard !scope.changing else { throw CancellationError() }
            try scope.validate(admission)
            let current = try relocatedImportSource(source)
            guard current.rootBookmark == descriptor.rootBookmark, current.relativePath == descriptor.relativePath else {
                throw ReaderError.SourceChanged
            }
            descriptor.expectedRawSHA = raw.sha
            pauseImport(id)
            let next = try startImport(
                title: core.importStatus(bookId: id).text.title, descriptor: descriptor, encoding: decoding == "auto" ? nil : decoding)
            return try retainReading(next, index: core, sourceFileID: descriptor.fileID)
        }
    }

    func prepareOriginalSourceFile(
        _ file: SourceFile, progress: @escaping @Sendable (Double?) -> Void
    ) async throws {
        try await simulateSourceDownload(progress, environment: environment)
        let admission = try await reads.admission(requiresUsers: false)
        let core = admission.index
        let entry = try core.sourceFileLocation(fileId: file.id)
        guard !entry.directory else { throw ReaderError.NotFound }
        let shelf = try core.libraryShelf(entry.shelfId)
        let access = SourceFileAccess(bookmark: Data(shelf.bookmark), path: entry.relativePath, progress: progress)
        let availability = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let availability = try await access.prepare()
            try Task.checkCancellation()
            return availability
        } onCancel: {
            access.cancel()
        }

        try withSourceAdmission {
            try confirmSourceLocation(entry, shelf: shelf, admission: admission)
            try updateSourceAvailability(availability, entry: entry, bookmark: Data(shelf.bookmark), core: core)
        }
    }

    // Provider I/O suspends this actor. Check the authority and location again
    // before publishing availability, starting an import or handing out a lease.
    private func confirmSourceLocation(
        _ entry: SourceFileLocation, shelf: LibraryShelf, admission: DataScopeAuthority.Admission
    ) throws {
        try Task.checkCancellation()
        let currentShelf = try indexStore().libraryShelf(entry.shelfId)
        try scope.validate(admission)
        guard currentShelf.bookmark == shelf.bookmark, currentShelf.location == shelf.location
        else { throw CancellationError() }
        let current = try admission.index.sourceFileLocation(fileId: entry.id)
        guard !current.directory, current.shelfId == entry.shelfId, current.relativePath == entry.relativePath else {
            throw ReaderError.SourceChanged
        }
    }

    private nonisolated func simulateSourceDownload(
        _ progress: @Sendable (Double?) -> Void, environment: LaunchEnvironment
    ) async throws {
        #if DEBUG
            if environment.has(.downloadProgress) {
                progress(0.25)
                try await Task.sleep(for: .seconds(4))
                progress(0.75)
                try await Task.sleep(for: .seconds(4))
            }
        #endif
    }

    func openSourceFile(
        _ file: SourceFile, diagnostic: ReaderOpenTrace?, progress: (@Sendable (Double?) -> Void)?
    ) async throws -> ReadingLease {
        diagnostic?.mark("lease.actor.begin")
        defer { diagnostic?.mark("lease.actor.return") }
        return try await reads.facade.requireService().withForegroundOpening {
            try await self.readSourceForOpening(file, trackReadingSource: true, progress: progress)
        }
    }

    func readSourceForOpening(
        _ file: SourceFile, trackReadingSource: Bool,
        progress: (@Sendable (Double?) -> Void)?,
        currentCopyOnly: Bool = false
    ) async throws -> ReadingLease {
        restorations.cancel(fileID: file.id)

        let admission = try await reads.admission(requiresUsers: false)
        let core = admission.index
        let entry = try core.sourceFileLocation(fileId: file.id)
        guard !entry.directory else { throw ReaderError.NotFound }
        let shelf = try core.libraryShelf(entry.shelfId)
        let root = Data(shelf.bookmark)
        let read = SourceDecodingRead()
        if let progress { try await simulateSourceDownload(progress, environment: environment) }
        let raw = try await read.read(
            bookmark: root, relativePath: entry.relativePath, progress: progress, currentCopyOnly: currentCopyOnly)
        try confirmSourceLocation(entry, shelf: shelf, admission: admission)
        let decoding = try await prepareSourceDecoding(raw: raw)
        return try withSourceAdmission {
            try confirmSourceLocation(entry, shelf: shelf, admission: admission)
            try updateSourceAvailability(raw.availability, entry: entry, bookmark: root, core: core)
            let encoding = decoding == "auto" ? nil : decoding
            if !currentCopyOnly, let previous = try core.fileImportDraft(file.id) {
                if let old = try core.importSource(previous),
                    try normalizeSourceDecoding(decoding: old.encoding ?? "auto") == decoding,
                    old.expectedRawSHA == nil || old.expectedRawSHA == raw.sha
                {
                    try resumeSystemInterruptedImport(previous)
                    return try retainReading(previous, index: core, sourceFileID: trackReadingSource ? file.id : nil)
                }
                pauseImport(previous)
            }
            let descriptor = ImportSource(
                rootBookmark: root, relativePath: entry.relativePath, encoding: encoding,
                fileID: file.id, expectedRawSHA: raw.sha)
            let id = try startImport(
                title: file.title, descriptor: descriptor, encoding: encoding, currentCopyOnly: currentCopyOnly)
            return try retainReading(id, index: core, sourceFileID: trackReadingSource ? file.id : nil)
        }
    }

    private func updateSourceAvailability(
        _ availability: SourceCopyAvailability, entry: SourceFileLocation,
        bookmark: Data, core: ReaderIndex
    ) throws {
        switch availability {
        case .current:
            if try core.setSourceFileAvailability(file: entry, needsDownload: false) {
                events.publish(shelfID: entry.shelfId)
            }
        case .stale:
            if let file = try core.sourceFileSnapshots(fileId: entry.id).first,
                try core.markSourceCopyStale(file: file, bookmark: bookmark)
            {
                events.publish(shelfID: entry.shelfId)
            }
        case .missing, .unknown: break
        }
    }

    func prepareSourceDecoding(
        raw: RawSourceIdentity, selection: String? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        let configuration = scope.configuration
        let admission = try await reads.admission()
        guard configuration == admission.configuration else { throw CancellationError() }
        let core = admission.index
        await userDataGate.acquire()
        defer { userDataGate.release() }
        try scope.validate(admission)
        try Task.checkCancellation()
        let pending = try core.sourceDecodingMigrations()
        for old in pending {
            guard old.rawSha256 == raw.sha else { continue }
            try core.mergeSourceDecodingEpoch(rawSHA: raw.sha, decoding: old.decoding)
            try scope.validate(admission)
            try core.finishSourceDecodingMigration(fileId: old.fileId)
        }
        if let selection {
            try core.saveSourceDecoding(rawSHA: raw.sha, selection: selection, device: scope.deviceAuthor, now: { currentUserValueClock() })
            publishReadingDataChange()
        }
        try scope.validate(admission)
        return try core.sourceDecodings().resolve(rawSHA: raw.sha)
    }

    nonisolated func startUserRecovery() {
        guard !reads.scope.changing else { return }
        work.withLock { state in
            guard !state.recoveredImports, state.recoveryTask == nil else { return }
            state.recoveryTask = Task { [weak self] in await self?.recoverUserImports() }
        }
    }

    func waitForUserRecovery() async {
        let task = work.withLock { $0.recoveryTask }
        await task?.value
    }

    private func recoverUserImports() async {
        ReaderOpenDiagnostics.background("recovery.begin")
        defer { ReaderOpenDiagnostics.background("recovery.return") }
        defer {
            work.withLock { $0.recoveryTask = nil }
            reads.facade.service?.restoration.requestSchedule()
        }
        do {
            let configuration = scope.configuration
            try await reads.facade.requireService().backup.cleanupOldBackupExports()
            guard scope.configuration == configuration else { return }
            let admission = try await reads.admission()
            guard admission.configuration == configuration else { return }
            await userDataGate.acquire()
            defer { userDataGate.release() }
            try scope.validate(admission)
            guard !scope.changing else { return }
            let index = admission.index
            try index.session.prepareReadingHistory(index.lease, owner: index.session.readingInstallationID())
            let pending = try index.pendingUserPromotionKeys().compactMap {
                if case let .pending(id) = try parseReadingKey(value: $0) { return id }
                return nil
            }
            withSourceAdmission {
                work.withLock { $0.pendingPromotionIDs.formUnion(pending) }
            }
            // A prior user commit can consume pending rows before the process exits.
            // The completed index job still needs verification before reclaiming it.
            for id in try index.completedReadingImportIDs() {
                try? promoteUserDataLocked(id, index: index)
            }
            try reclaimImports(index)
            work.withLock { $0.recoveredImports = true }
        } catch { /* No unverified completed reading alias is reclaimed. */  }
    }

    func promoteUserData(
        _ id: String, retry: Bool = false, admission offered: DataScopeAuthority.Admission? = nil
    ) async throws {
        let admission = try await reads.admission()
        if let offered, offered.configuration != admission.configuration || offered.index !== admission.index {
            throw CancellationError()
        }
        await userDataGate.acquire()
        defer { userDataGate.release() }
        try scope.validate(admission)
        guard !scope.changing else { throw CancellationError() }
        if retry { work.withLock { _ = $0.promotedUserKeys.remove(id) } }
        try promoteUserDataLocked(id, index: admission.index)
    }

    /// The caller holds the write gate and is on a BlockingWork lane.
    nonisolated func promoteUserDataLocked(_ id: String, index: ReaderIndex) throws {
        try withSourceAdmission { try promoteUserDataAdmitted(id, index: index) }
    }

    private nonisolated func promoteUserDataAdmitted(_ id: String, index: ReaderIndex) throws {
        guard !work.withLock({ $0.promotedUserKeys.contains(id) }), try !index.completedReadingImportIDs(bookId: id).isEmpty else { return }
        do {
            switch try index.promotePendingUserData(bookId: id) {
            case .notReady:
                work.withLock { _ = $0.pendingPromotionIDs.insert(id) }
            case .committed:
                work.withLock {
                    $0.pendingPromotionIDs.remove(id)
                    $0.promotedUserKeys.insert(id)
                }
            }
        } catch {
            work.withLock {
                $0.pendingPromotionIDs.insert(id)
                $0.promotedUserKeys.remove(id)
            }
            throw error
        }
    }
}
