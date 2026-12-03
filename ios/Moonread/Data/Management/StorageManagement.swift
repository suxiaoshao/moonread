import Foundation
import MoonreadData

extension BackupCoordinator {
    func storageOverview() async throws -> StorageOverview {
        let admission = try await reads.admission(requiresUsers: false)
        let fixtureShelf = storageFixtureShelf
        // Settings and its storage page share this scan. Navigation cancels the
        // settings row task, but the destination still needs its result.
        let overview = try await BlockingWork.background.perform {
            let index = admission.index
            return try Self.scanStorage(
                support: index.session.layout.applicationSupport, databaseFiles: index.storageDatabaseFiles(),
                thumbnails: self.thumbnailCacheDirectory(),
                fixtureShelf: fixtureShelf)
        }
        try scope.validate(admission)
        return overview
    }

    private nonisolated static func scanStorage(
        support: URL, databaseFiles: StorageDatabaseFiles, thumbnails: URL,
        fixtureShelf: URL?
    ) throws -> StorageOverview {
        let manager = FileManager.default
        let bundle = Bundle.main.bundleURL
        let appGroup = manager.containerURL(forSecurityApplicationGroupIdentifier: SystemReadingSnapshotFile.groupIdentifier)
        let library = try manager.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let caches = try manager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let temp = manager.temporaryDirectory
        let covers = support.appending(path: "Assets/Covers", directoryHint: .isDirectory)
        let documents = try fixtureShelf ?? manager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let share = appGroup?.appending(path: "ShareInbox", directoryHint: .isDirectory)
        let work = ["MetadataImport", "ReadingBackups"].map { support.appending(path: $0, directoryHint: .isDirectory) }
        let tempWork =
            [
                MetadataTemporaryFiles.importRoot,
                MetadataTemporaryFiles.coverDraftRoot(dataDirectoryName: support.lastPathComponent),
            ]
            + ["Moonread-Exports", "Moonread-Drops", "Moonread-Cloud-Handoff"]
            .map { temp.appending(path: $0, directoryHint: .isDirectory) }
        var result = StorageOverview(), seen: [UInt64: Set<UInt64>] = [:]

        func isInside(_ file: URL, _ directory: URL) -> Bool {
            file.pathComponents.starts(with: directory.standardizedFileURL.pathComponents)
        }
        func allocation(_ url: URL) -> (StorageCategory, StorageOther?) {
            if isInside(url, bundle) { return (.app, nil) }
            if isInside(url, covers) || isInside(url, thumbnails) { return (.books, nil) }
            if let category = databaseFiles.category(of: url) { return (category, category == .other ? .preferences : nil) }
            if (work + tempWork).contains(where: { isInside(url, $0) })
                || url.pathComponents.dropLast().contains(where: { $0.hasPrefix("MetadataExport-") })
                || share.map({ isInside(url, $0) }) == true
            {
                return (.work, nil)
            }
            if isInside(url, documents) { return (.other, .shelf) }
            if StorageDatabaseFiles.matches(url.lastPathComponent, base: "ai-conversations.sqlite")
                || StorageDatabaseFiles.matches(url.lastPathComponent, base: "ai-conversations.store")
                || url.pathComponents.contains(where: {
                    [".ai-conversations.store_SUPPORT", ".ai-conversations_SUPPORT", "AIImages"].contains($0)
                })
            {
                return (.other, .conversations)
            }
            if url.pathComponents.contains("ReaderFonts") { return (.other, .fonts) }
            if url.pathComponents.contains("SplashBoard") { return (.other, .snapshots) }
            if isInside(url, caches) { return (.other, .caches) }
            return (.other, .preferences)
        }

        // The container root also contains iOS-private directories, such as
        // SystemData. Measure the app's public container directories directly.
        // Screenshot storage measures this session and the installed app. Other
        // simulator sessions may leave unrelated files in the shared container.
        let roots = fixtureShelf == nil ? [bundle, library, documents, temp, appGroup] : [bundle, support, documents]
        for root in roots.compactMap({ $0 }) {
            let files = try StorageFile.files(in: root)
            for file in files where seen[file.device, default: []].insert(file.inode).inserted {
                let (category, detail) = allocation(file.url)
                result.sizes[category, default: 0] += file.bytes
                if let detail { result.other[detail, default: 0] += file.bytes }
                if category == .database, databaseFiles.isActiveUserDatabase(file.url) {
                    result.activeDatabase += file.bytes
                }
            }
        }
        return result
    }

    func storageWorkInventory() async throws -> StorageWorkInventory {
        try await reads.run(requiresUsers: false, lane: BlockingWork.background) { index in
            let packages = try index.session.obsoleteMetadataPackages(
                index.lease,
                directory: index.session.layout.applicationSupport.appending(path: "MetadataImport", directoryHint: .isDirectory))
            let temporary =
                try MetadataTemporaryFiles.stale(MetadataTemporaryFiles.importRoot)
                + MetadataTemporaryFiles.stale(MetadataTemporaryFiles.coverDraftRoot(dataDirectoryName: self.userDirectoryName))
            return .init(temporary: temporary, packages: packages)
        }
    }

    func clearStorageWork(_ inventory: StorageWorkInventory) async throws -> UInt64 {
        let admission = try await reads.admission(requiresUsers: false)
        return try await BlockingWork.background.perform { [scope, userDirectoryName] in
            let result = try scope.withCurrentIndex(admission) { index in
                try index.session.obsoleteMetadataPackages(
                    index.lease,
                    directory: index.session.layout.applicationSupport.appending(path: "MetadataImport", directoryHint: .isDirectory),
                    remove: inventory.packages.obsolete)
            }
            let roots = [MetadataTemporaryFiles.importRoot, MetadataTemporaryFiles.coverDraftRoot(dataDirectoryName: userDirectoryName)]
            let stale = Set(try roots.flatMap { try MetadataTemporaryFiles.stale($0).map(\.url) })
            return inventory.temporary.filter { stale.contains($0.url) }
                .reduce(result.removed) { $0 + ((try? $1.removeIfUnchanged()) ?? 0) }
        }
    }

    func storageOldIndex() async throws -> [StorageFile] {
        try await reads.run(requiresUsers: false, lane: BlockingWork.background) {
            try $0.session.importedLegacyIndexFiles($0.lease)
        }
    }

    func clearStorageOldIndex(_ confirmed: [StorageFile]) async throws -> UInt64 {
        let admission = try await reads.admission(requiresUsers: false)
        return try await BlockingWork.background.perform { [scope] in
            try scope.withCurrentIndex(admission) { index in
                let available = Set(try index.session.importedLegacyIndexFiles(index.lease))
                return StorageFile.remove(confirmed.filter(available.contains))
            }
        }
    }

    func storageDatabaseInventory() async throws -> StorageDatabaseInventory {
        try await reads.run(lane: BlockingWork.background) { try $0.databaseInventory() }
    }

    func organizeStorageDatabase(_ value: StorageDatabaseInventory, coordinator: CloudSyncCoordinator = .shared) async throws
        -> StorageDatabaseResult
    {
        let admission = try await reads.admission()
        let index = admission.index
        guard index.lease == value.lease, userDataGate.tryAcquire() else { throw StorageMaintenanceError.busy }
        defer { userDataGate.release() }
        try Task.checkCancellation()
        try scope.validate(admission)
        let result = try await coordinator.organizeReadingDatabase(session: index.session, lease: index.lease)
        await removeReclaimedCoverCopies(result.reclaimedCopies, index: index)
        return result
    }
}
