import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadReader
import OSLog
import Synchronization

actor ImportCoordinator {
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

    // Worker/lease/promotion changes use the facade's isolation for atomic
    // read-check-write with cache and shelf operations. Waiters run independently.
    private nonisolated let work = Mutex(WorkState())
    private nonisolated let sourceAdmission = Mutex(())

    /// Keep final source validation and job registration out of the synchronous
    /// cloud handoff commit. Neither side waits for I/O while holding this gate.
    nonisolated func withSourceAdmission<Value>(_ operation: () throws -> Value) rethrows -> Value {
        try sourceAdmission.withLock { _ in try operation() }
    }
    private nonisolated let changes = Mutex(Changes())
    private nonisolated let scope: DataScopeAuthority
    private nonisolated let gate: ReadingWorkGate

    init(scope: DataScopeAuthority, gate: ReadingWorkGate) {
        self.scope = scope
        self.gate = gate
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

    func readingChanged(_ id: String, on service: isolated AppDataService) {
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
    func waitForImportFinish(_ id: String, on service: isolated AppDataService) async throws {
        while true {
            try Task.checkCancellation()
            let revision = readingChangeRevision(id)
            guard work.withLock({ $0.jobs[id] != nil }) else { return }
            try await waitForChange(id, after: revision, timeout: .seconds(1), isolation: service)
        }
    }

    func waitForImportsIdle(on service: isolated AppDataService) async throws {
        while let id = work.withLock({ $0.jobs.keys.first }) { try await waitForImportFinish(id, on: service) }
    }

    func pauseForScopeChange(on service: isolated AppDataService) {
        let (recovery, ids) = work.withLock { ($0.recoveryTask, Array($0.jobs.keys)) }
        recovery?.cancel()
        for id in ids { pauseImport(id, on: service) }
    }

    func resetScope(on service: isolated AppDataService) {
        work.withLock {
            $0.recoveredImports = false
            $0.pendingPromotionIDs.removeAll()
            $0.promotedUserKeys.removeAll()
            $0.automaticallyPaused.removeAll()
            $0.requestedResumes.removeAll()
        }
    }

    func reclaimReleasedImport(_ id: String, on service: isolated AppDataService) {
        withSourceAdmission {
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
    }

    func reclaimImports(_ core: ReaderIndex, on service: isolated AppDataService) throws {
        try withSourceAdmission {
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
    }

    private func startImport(
        title: String, descriptor: ImportSource, encoding: String?, currentCopyOnly: Bool = false,
        on service: isolated AppDataService
    ) throws -> String {
        let core = try service.indexStore()
        var source = descriptor
        source.encoding = encoding
        let control = try core.createImport(title: title, source: source)
        launchImport(core: core, control: control, descriptor: source, encoding: encoding, currentCopyOnly: currentCopyOnly, on: service)
        return control.bookId()
    }

    private func launchImport(
        core: ReaderIndex, control: ImportControl, descriptor: ImportSource, encoding: String?,
        currentCopyOnly: Bool = false, on service: isolated AppDataService
    ) {
        let job = SourceImportWork(
            core: core, control: control, source: descriptor, encoding: encoding, currentCopyOnly: currentCopyOnly,
            diagnosticGateDelay: service.launchEnvironment.readerOpen.gateDelay)
        let id = control.bookId(), token = job.token
        work.withLock { $0.jobs[id] = job }
        job.start { [weak self, weak service] event in
            Task(priority: .userInitiated) {
                guard let self, let service else { return }
                await self.receiveImportEvent(id, token: token, event: event, on: service)
            }
        }
        readingChanged(id, on: service)
    }

    private func receiveImportEvent(_ id: String, token: UUID, event: SourceImportEvent, on service: isolated AppDataService) async {
        guard work.withLock({ $0.jobs[id]?.token == token }) else { return }
        ReaderOpenDiagnostics.worker(id, "service_" + event.name)
        if case .finished(let changedShelf) = event {
            if let changedShelf { service.publishLibraryIndexChange(shelfID: changedShelf) }
            await importFinished(id, on: service)
        } else {
            readingChanged(id, on: service)
        }
    }

    private func importFinished(_ id: String, on service: isolated AppDataService) async {
        defer {
            service.dataChanged()
            Task { await service.shelf.importDidFinish() }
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
            if shouldResume { try? resumeImportAdmitted(id, on: service) }
            return job
        }
        readingChanged(id, on: service)
        guard let job, let core = scope.index, core === job.core else { return }
        if (try? core.importStatus(bookId: id).phase) == .complete {
            let admission = DataScopeAuthority.Admission(index: core, configuration: scope.configuration)
            try? await promoteUserData(id, on: service)
            guard (try? scope.validate(admission)) != nil else { return }
            if let key = try? service.userKey(id), case .formal = key {
                NotificationCenter.default.post(
                    name: .libraryIdentityChanged, object: nil,
                    userInfo: [
                        "keys": [key.storageKey, ReadingKey.pending(bookId: id).storageKey],
                        "fileIDs": job.source.fileID.map { [$0] } ?? [],
                    ])
            }
        }
        reclaimReleasedImport(id, on: service)
    }

    private func relocatedImportSource(_ source: ImportSource, on service: isolated AppDataService) throws -> ImportSource {
        guard let fileID = source.fileID else { return source }
        let entry = try service.indexStore().sourceFileLocation(fileId: fileID)
        let shelf = try service.libraryShelf(entry.shelfId)
        return ImportSource(
            rootBookmark: Data(shelf.bookmark), relativePath: entry.relativePath,
            encoding: source.encoding, fileID: fileID, expectedRawSHA: source.expectedRawSHA)
    }

    private func resumeSystemInterruptedImport(_ id: String, on service: isolated AppDataService) throws {
        if try service.indexStore().importStatus(bookId: id).phase == .paused { try resumeImportAdmitted(id, on: service) }
    }

    private func pauseImport(_ id: String, on service: isolated AppDataService) {
        let job = work.withLock {
            $0.requestedResumes.remove(id)
            $0.automaticallyPaused.remove(id)
            return $0.jobs[id]
        }
        guard let job else { return }
        job.cancel()
        try? job.core.failImport(control: job.control, error: .Paused)
        readingChanged(id, on: service)
    }

    func pauseFileImports(_ fileIDs: Set<String>, on service: isolated AppDataService) {
        let ids = work.withLock { state in
            state.jobs.compactMap { id, job in job.source.fileID.map(fileIDs.contains) == true ? id : nil }
        }
        for id in ids { pauseImport(id, on: service) }
    }

    func pauseImports(on service: isolated AppDataService) {
        let ids = work.withLock {
            $0.appActive = false
            return Array($0.jobs.keys)
        }
        for id in ids {
            let wasActive =
                (try? service.indexStore().importStatus(bookId: id)).map { [.preparing, .importing, .finalizing].contains($0.phase) }
                ?? false
            pauseImport(id, on: service)
            if wasActive { work.withLock { _ = $0.automaticallyPaused.insert(id) } }
        }
    }

    func markAppActive(on service: isolated AppDataService) { work.withLock { $0.appActive = true } }

    func resumePausedImports(on service: isolated AppDataService) {
        let ids = work.withLock { state in
            let ids = state.automaticallyPaused.filter { state.jobs[$0] == nil }
            state.automaticallyPaused.subtract(ids)
            return ids
        }
        for id in ids { try? resumeImport(id, on: service) }
    }

    func resumeImport(_ id: String, on service: isolated AppDataService) throws {
        try withSourceAdmission { try resumeImportAdmitted(id, on: service) }
    }

    private func resumeImportAdmitted(_ id: String, on service: isolated AppDataService) throws {
        guard !scope.changing else { throw CancellationError() }
        guard !work.withLock({ $0.jobs[id] != nil }) else {
            // Keep the request until the old file accessor releases its scope.
            if [.paused, .failed].contains(try service.indexStore().importStatus(bookId: id).phase) {
                work.withLock { _ = $0.requestedResumes.insert(id) }
            }
            return
        }
        let core = try service.indexStore()
        guard let source = try core.importSource(id) else { throw CocoaError(.fileReadNoPermission) }
        let descriptor = try relocatedImportSource(source, on: service)
        launchImport(
            core: core, control: try core.resumeImport(bookId: id), descriptor: descriptor, encoding: descriptor.encoding, on: service)
    }

    /// Encoding controls are optional when the lease can still read prepared text.
    func readingDecoding(_ id: String, on service: isolated AppDataService) -> String? {
        let logger = Logger(subsystem: "dev.moonread.Moonread", category: "ReaderSource")
        do {
            guard let origin = try service.indexStore().importSource(id) else {
                logger.notice("Encoding controls unavailable: source record missing")
                return nil
            }
            return try relocatedImportSource(origin, on: service).encoding ?? "auto"
        } catch {
            let failure = error as NSError
            logger.warning("Encoding controls unavailable: \(failure.domain, privacy: .public) / \(failure.code)")
            return nil
        }
    }

    func restartImport(_ id: String, encoding: String?, on service: isolated AppDataService) async throws -> ReadingLease {
        try Task.checkCancellation()
        let core = try service.indexStore()
        guard let source = try core.importSource(id) else { throw CocoaError(.fileReadNoPermission) }
        var descriptor = try relocatedImportSource(source, on: service)
        let admission = DataScopeAuthority.Admission(index: core, configuration: scope.configuration)
        let raw = try await SourceDecodingRead().read(bookmark: descriptor.rootBookmark, relativePath: descriptor.relativePath)
        try scope.validate(admission)
        let decoding = try await prepareSourceDecoding(raw: raw, selection: encoding ?? "auto", on: service)
        try Task.checkCancellation()
        return try withSourceAdmission {
            try scope.validate(admission)
            let current = try relocatedImportSource(source, on: service)
            guard current.rootBookmark == descriptor.rootBookmark, current.relativePath == descriptor.relativePath else {
                throw ReaderError.SourceChanged
            }
            descriptor.expectedRawSHA = raw.sha
            pauseImport(id, on: service)
            let next = try startImport(
                title: core.importStatus(bookId: id).text.title, descriptor: descriptor, encoding: decoding == "auto" ? nil : decoding,
                on: service)
            return service.retainReading(next, index: core, sourceFileID: descriptor.fileID)
        }
    }

    func prepareOriginalSourceFile(
        _ file: SourceFile, progress: @escaping @Sendable (Double?) -> Void, on service: isolated AppDataService
    ) async throws {
        try await simulateSourceDownload(progress, environment: service.launchEnvironment)
        let core = try service.indexStore()
        let entry = try core.sourceFileLocation(fileId: file.id)
        guard !entry.directory else { throw ReaderError.NotFound }
        let shelf = try service.libraryShelf(entry.shelfId)
        let admission = DataScopeAuthority.Admission(index: core, configuration: scope.configuration)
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
            try confirmSourceLocation(entry, shelf: shelf, admission: admission, on: service)
            try updateSourceAvailability(availability, entry: entry, bookmark: Data(shelf.bookmark), core: core, on: service)
        }
    }

    // Provider I/O suspends this actor. Check the authority and location again
    // before publishing availability, starting an import or handing out a lease.
    private func confirmSourceLocation(
        _ entry: SourceFileLocation, shelf: LibraryShelf, admission: DataScopeAuthority.Admission, on service: isolated AppDataService
    ) throws {
        try Task.checkCancellation()
        let currentShelf = try service.libraryShelf(entry.shelfId)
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
        _ file: SourceFile, diagnostic: ReaderOpenTrace?, progress: (@Sendable (Double?) -> Void)?, on service: isolated AppDataService
    ) async throws -> ReadingLease {
        diagnostic?.mark("lease.actor.begin")
        defer { diagnostic?.mark("lease.actor.return") }
        return try await service.withForegroundOpening {
            try await self.readSourceForOpening(file, trackReadingSource: true, progress: progress, on: service)
        }
    }

    func readSourceForOpening(
        _ file: SourceFile, trackReadingSource: Bool,
        progress: (@Sendable (Double?) -> Void)?,
        currentCopyOnly: Bool = false, on service: isolated AppDataService
    ) async throws -> ReadingLease {
        if service.recentRestorationWork?.fileID == file.id { service.recentRestorationWork?.cancel() }

        let core = try service.indexStore()
        let entry = try core.sourceFileLocation(fileId: file.id)
        guard !entry.directory else { throw ReaderError.NotFound }
        let shelf = try service.libraryShelf(entry.shelfId)
        let root = Data(shelf.bookmark)
        let admission = DataScopeAuthority.Admission(index: core, configuration: scope.configuration)
        let read = SourceDecodingRead()
        if let progress { try await simulateSourceDownload(progress, environment: service.launchEnvironment) }
        let raw = try await read.read(
            bookmark: root, relativePath: entry.relativePath, progress: progress, currentCopyOnly: currentCopyOnly)
        try confirmSourceLocation(entry, shelf: shelf, admission: admission, on: service)
        let decoding = try await prepareSourceDecoding(raw: raw, on: service)
        return try withSourceAdmission {
            try confirmSourceLocation(entry, shelf: shelf, admission: admission, on: service)
            try updateSourceAvailability(raw.availability, entry: entry, bookmark: root, core: core, on: service)
            let encoding = decoding == "auto" ? nil : decoding
            if !currentCopyOnly, let previous = try core.fileImportDraft(file.id) {
                if let old = try core.importSource(previous),
                    try normalizeSourceDecoding(decoding: old.encoding ?? "auto") == decoding,
                    old.expectedRawSHA == nil || old.expectedRawSHA == raw.sha
                {
                    try resumeSystemInterruptedImport(previous, on: service)
                    return service.retainReading(previous, index: core, sourceFileID: trackReadingSource ? file.id : nil)
                }
                pauseImport(previous, on: service)
            }
            let descriptor = ImportSource(
                rootBookmark: root, relativePath: entry.relativePath, encoding: encoding,
                fileID: file.id, expectedRawSHA: raw.sha)
            let id = try startImport(
                title: file.title, descriptor: descriptor, encoding: encoding, currentCopyOnly: currentCopyOnly, on: service)
            return service.retainReading(id, index: core, sourceFileID: trackReadingSource ? file.id : nil)
        }
    }

    private func updateSourceAvailability(
        _ availability: SourceCopyAvailability, entry: SourceFileLocation,
        bookmark: Data, core: ReaderIndex, on service: isolated AppDataService
    ) throws {
        switch availability {
        case .current:
            if try core.setSourceFileAvailability(file: entry, needsDownload: false) {
                service.publishLibraryIndexChange(shelfID: entry.shelfId)
            }
        case .stale:
            if let file = try core.sourceFileSnapshots(fileId: entry.id).first,
                try core.markSourceCopyStale(file: file, bookmark: bookmark)
            {
                service.publishLibraryIndexChange(shelfID: entry.shelfId)
            }
        case .missing, .unknown: break
        }
    }

    func prepareSourceDecoding(
        raw: RawSourceIdentity, selection: String? = nil, on service: isolated AppDataService
    ) async throws -> String {
        try Task.checkCancellation()
        let configuration = scope.configuration
        let core = try service.relationalUserIndex()
        let admission = DataScopeAuthority.Admission(index: core, configuration: configuration)
        await service.acquireUserDataOperation()
        defer { service.releaseUserDataOperation() }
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
            try core.saveSourceDecoding(rawSHA: raw.sha, selection: selection, device: service.userDevice, now: { service.userValueClock })
            service.dataChanged()
        }
        try scope.validate(admission)
        return try service.currentSourceDecodings().resolve(rawSHA: raw.sha)
    }

    func startUserRecovery(on service: isolated AppDataService) {
        guard !scope.changing, work.withLock({ !$0.recoveredImports && $0.recoveryTask == nil }) else { return }
        let task = Task { [weak self, weak service] in
            guard let self, let service else { return }
            await self.recoverUserImports(on: service)
        }
        work.withLock { $0.recoveryTask = task }
    }

    func waitForUserRecovery(on service: isolated AppDataService) async {
        let task = work.withLock { $0.recoveryTask }
        await task?.value
    }

    private func recoverUserImports(on service: isolated AppDataService) async {
        ReaderOpenDiagnostics.background("recovery.begin")
        defer { ReaderOpenDiagnostics.background("recovery.return") }
        defer {
            work.withLock { $0.recoveryTask = nil }
            service.scheduleRecentRestoration()
        }
        do {
            let configuration = scope.configuration
            try await service.backup.cleanupOldBackupExports()
            guard scope.configuration == configuration else { return }
            let admission = try service.indexStore().lease
            await service.acquireUserDataOperation()
            defer { service.releaseUserDataOperation() }
            guard try admission == service.indexStore().lease else { return }
            let index = try service.relationalUserIndex()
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
                try? promoteUserDataLocked(id, index: index, on: service)
            }
            try reclaimImports(index, on: service)
            work.withLock { $0.recoveredImports = true }
        } catch { /* No unverified completed reading alias is reclaimed. */  }
    }

    func promoteUserData(_ id: String, retry: Bool = false, on service: isolated AppDataService) async throws {
        let admission = try service.indexStore().lease
        await service.acquireUserDataOperation()
        defer { service.releaseUserDataOperation() }
        guard try admission == service.indexStore().lease else { throw CancellationError() }
        if retry { work.withLock { _ = $0.promotedUserKeys.remove(id) } }
        try promoteUserDataLocked(id, on: service)
    }

    /// The caller holds the user-data write gate across promotion and any subsequent write.
    func promoteUserDataLocked(_ id: String, index prepared: ReaderIndex? = nil, on service: isolated AppDataService) throws {
        try withSourceAdmission { try promoteUserDataAdmitted(id, index: prepared, on: service) }
    }

    private func promoteUserDataAdmitted(_ id: String, index prepared: ReaderIndex?, on service: isolated AppDataService) throws {
        let index = try prepared ?? service.indexStore()
        guard !work.withLock({ $0.promotedUserKeys.contains(id) }), try !index.completedReadingImportIDs(bookId: id).isEmpty else { return }
        do {
            let writer = try prepared ?? service.relationalUserIndex()
            switch try writer.promotePendingUserData(bookId: id) {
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
