import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes

extension BackupCoordinator {
    func bodyCacheInventory() async throws -> BodyCacheInventory {
        try Task.checkCancellation()
        let admission = try await reads.admission()
        let index = admission.index, protected = Array(imports.protectedImportIDs)
        let dataDirectory = userDirectoryName
        let work = Task.detached(executorPreference: BlockingWork.background, priority: .utility) {
            let directory = try BookMetadataCoordinator.coverDirectory(dataDirectoryName: dataDirectory)
            let (bodies, files) = try await index.bodyCacheSnapshot(
                protectedBookIDs: protected, directory: directory,
                thumbnails: self.thumbnailCacheDirectory())
            return BodyCacheInventory(
                lease: index.lease, clearable: bodies.filter { !$0.protected },
                held: bodies.filter(\.protected), coverFiles: files)
        }
        let inventory = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        let idle = await coverResources.idleCacheFiles(inventory.coverFiles)
        try Task.checkCancellation()
        try scope.validate(admission)
        guard try scope.readAdmission(requiresUsers: false)?.index.lease == inventory.lease else { throw CancellationError() }
        return .init(lease: inventory.lease, clearable: inventory.clearable, held: inventory.held, coverFiles: idle)
    }

    func storageBodyCanClose(_ body: CachedBody, lease: DataSessionLease) async throws -> Bool {
        let admission = try await reads.admission(requiresUsers: false)
        guard lease == admission.index.lease, !imports.protectedImportIDs.contains(body.bookId) else { return false }
        return try await reads.run(on: admission, lane: BlockingWork.background) { try $0.canEvictCachedBody(body) }
    }

    func evictStorageBody(_ body: CachedBody, lease: DataSessionLease) async throws -> Bool {
        try Task.checkCancellation()
        let admission = try await reads.admission(requiresUsers: false)
        guard lease == admission.index.lease else { return false }
        return try await evictCachedBody(body, admission: admission)
    }

    nonisolated func thumbnailCacheDirectory() throws -> URL {
        try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appending(path: userDirectoryName + "/Covers", directoryHint: .isDirectory)
    }

    func clearStorageCoverCaches(_ confirmed: [StorageFile], lease: DataSessionLease) async throws -> UInt64 {
        try await userDataGate.acquireCancellable()
        defer { userDataGate.release() }
        let admission = try await reads.admission()
        let index = admission.index
        guard index.lease == lease else { throw ReadingDataError.changed }
        let dataDirectory = userDirectoryName
        let work = Task.detached(executorPreference: BlockingWork.background, priority: .utility) {
            try await index.clearableCoverCacheFiles(
                directory: BookMetadataCoordinator.coverDirectory(dataDirectoryName: dataDirectory),
                thumbnails: self.thumbnailCacheDirectory())
        }
        let current = Set(
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            })
        try Task.checkCancellation()
        guard admission.configuration == scope.configuration, try scope.readAdmission(requiresUsers: false)?.index.lease == lease else {
            throw ReadingDataError.changed
        }
        return await coverResources.removeCacheFiles(confirmed.filter(current.contains))
    }

    private func evictCachedBody(_ body: CachedBody, admission: DataScopeAuthority.Admission) async throws -> Bool {
        try await BlockingWork.background.perform { [imports, readerGate, scope] in
            // Keep registration and the on-disk check in the same admitted interval.
            try imports.withSourceAdmission {
                let importing = imports.protectedImportIDs
                return try readerGate.withReadersFrozen { readers, _ in
                    try scope.withCurrentIndex(admission) {
                        try $0.evictCachedBody(body, protectedBookIds: Array(readers.union(importing)))
                    }
                }
            }
        }
    }

    func clearDeletedReadingBodyCaches(_ selectedSHAs: Set<String>, admission: DataScopeAuthority.Admission) async throws -> Bool {
        guard !selectedSHAs.isEmpty else { return true }
        defer {
            NotificationCenter.default.post(name: .libraryIdentityChanged, object: nil)
        }
        let protected = Array(imports.protectedBookIDs)
        let bodies = try await BlockingWork.background.perform {
            try admission.index.cachedBodies(protectedBookIDs: protected)
        }
        var allRemoved = true
        for body in bodies where selectedSHAs.contains(body.contentSha256) {
            let removed = try await evictCachedBody(body, admission: admission)
            if !removed { allRemoved = false }
        }
        return allRemoved
    }
}
