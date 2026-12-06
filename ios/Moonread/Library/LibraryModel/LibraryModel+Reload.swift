import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadReader
import SwiftUI
import UniformTypeIdentifiers

extension LibraryModel {
    @discardableResult
    func load() async -> Bool {
        if initialized { return true }
        if let initialization { return await initialization.value }
        // The model owns initialization; cancellation of one view/caller must
        // not cancel preparation needed by another caller (including Open URL).
        let task = Task<Bool, Never> { [self] in
            let request = loading.begin()
            defer {
                loading.finish(request)
                initialization = nil
            }
            do {
                try await prepareLibrary()
                try await reload()
                initialized = true
                self.error = nil
                Task {
                    service.importer.startUserRecovery()
                    await refresh()
                }
                return true
            } catch is CancellationError { return false } catch {
                self.error = ReaderMessages.error(error)
                return false
            }
        }
        initialization = task
        return await task.value
    }
    func reload() async throws {
        let request = summaries.begin()
        defer { summaries.finish(request) }
        let token = UUID()
        homeRequest = token
        let structure = try await service.shelf.libraryStructure()
        let hasUserBooks = try await service.shelf.hasUserImportedBooks()
        let localShelves = try await service.scopedReads.shelves()
        if let discoveryRoot, discoveryRoot != (await service.shelf.cloudDiscoveryRoot()) {
            startCloudDiscovery(reset: true)
        }
        let next = HomeSnapshot(shelves: localShelves)
        try Task.checkCancellation()
        guard homeRequest == token else { return }
        let structuralChange = libraryStructure != nil && libraryStructure != structure
        libraryStructure = structure
        hasUserImportedBooks = hasUserBooks
        if hasUserBooks { Onboarding.shared.didImport() }
        if structuralChange { revision += 1 }
        readingInputRevision &+= 1
        publishHome(next)
        homeReady = true
        let ids = Set(localShelves.map(\.id))
        shelfIndexes = shelfIndexes.filter { ids.contains($0.key) }
        Task {
            await refreshShelfRecovery()
            for shelf in localShelves where shelfIndexes[shelf.id] == nil { await refreshIndexSummary(shelf.id) }
        }
    }
    private func publishHome(_ next: HomeSnapshot) {
        guard next != home else { return }
        let shelfChanged = next.shelves != home.shelves
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            home = next
            if shelfChanged { revision += 1 }
        }
    }
    /// Readers still update legacy consumers that have not moved to
    /// observation. Recents follows the committed database on its own.
    func reloadBook(_ route: ReaderRoute) async {
        readingInputRevision &+= 1
    }
    func returnedToLibrary() {
        if automaticRefreshDeferred, !shell.path.contains(where: \.isReader) {
            automaticRefreshDeferred = false
            scheduleRefresh()
        }
    }
    func pullToRefresh(retryRecent: Bool = true) async {
        await refresh(userInitiated: retryRecent, restartRunning: true)
    }

    func refresh(showIndicator: Bool = false, userInitiated: Bool = false, restartRunning: Bool = false) async {
        if userInitiated {
            recentReading.retryIfFailed()
            await service.restoration.schedule(retry: true)
        }
        guard !busy else { return }
        if !userInitiated, !restartRunning, shell.path.contains(where: \.isReader) {
            automaticRefreshDeferred = true
            return
        }
        guard initialized else {
            _ = await load()
            return
        }
        if !showIndicator || !userInitiated { nativeRefreshing = true }
        if userInitiated { explicitRefresh = true }
        if refreshWork != nil, !restartRunning {
            if userInitiated { refreshAgain = true }
        } else {
            startRefresh(showIndicator: showIndicator && userInitiated)
        }

        while let current = refreshWork {
            await current.task.value
            // A superseded caller keeps waiting so its indicator stays on.
            if !current.task.isCancelled { return }
        }
    }

    private func startRefresh(showIndicator: Bool) {
        let previous = refreshWork?.task
        previous?.cancel()
        let id = UUID()
        let request = refreshing.request ?? (showIndicator ? refreshing.begin() : nil)
        let work = Task { [self] in
            defer {
                if refreshWork?.id == id {
                    refreshWork = nil
                    nativeRefreshing = false
                    explicitRefresh = false
                    if let request { refreshing.finish(request) }
                }
            }
            // The old scan can still be unwinding after cancellation.
            await previous?.value
            do {
                try Task.checkCancellation()
                repeat {
                    refreshAgain = false
                    try await refreshLibrary()
                    try Task.checkCancellation()
                    try await reload()
                    try Task.checkCancellation()
                    retryPendingCloudDiscovery()
                } while refreshAgain && !Task.isCancelled
            } catch is CancellationError {} catch {
                if !Task.isCancelled { self.error = ReaderMessages.error(error) }
            }
        }
        refreshWork = (id, work)
    }
    func scheduleRefresh() {
        refreshAgain = true
        refreshTask?.cancel()
        refreshTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
                refreshTask = nil
                await refresh()
            } catch {}
        }
    }
    func reloadBooks() async {
        do {
            revision += 1
            try await reload()
        } catch is CancellationError {} catch { self.error = ReaderMessages.error(error) }
    }
}
