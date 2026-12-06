import Foundation
import MoonreadData
import MoonreadReader

/// Owns backup directory lifetimes and the backup, storage and cache workflows.
actor BackupCoordinator {
    nonisolated let userDirectoryName: String
    let reads: ScopedReads
    let userDataGate: UserDataWriteGate
    let readerGate: ReadingWorkGate
    let imports: ImportCoordinator
    let deletionTokens: ReadingDeletionTokens
    let restorations: RestorationHandle
    let coverResources: CoverResourceLoader
    let cloudSyncIntent: CloudSyncIntent
    let dataManagementWriter: StatisticsWriter?
    let storageFixtureShelf: URL?

    var activeBackupExport: URL?
    weak var activeBackupImport: BackupStaging?
    var inFlightBackupDirectories = Set<URL>()
    var cleaningBackupDirectories = Set<URL>()
    var backupDirectoryUses: [URL: Int] = [:]

    init(
        userDirectoryName: String, reads: ScopedReads, userDataGate: UserDataWriteGate,
        readerGate: ReadingWorkGate, imports: ImportCoordinator, coverResources: CoverResourceLoader,
        cloudSyncIntent: CloudSyncIntent, deletionTokens: ReadingDeletionTokens, restorations: RestorationHandle,
        dataManagementWriter: StatisticsWriter?, storageFixtureShelf: URL?
    ) {
        self.userDirectoryName = userDirectoryName
        self.reads = reads
        self.userDataGate = userDataGate
        self.readerGate = readerGate
        self.imports = imports
        self.coverResources = coverResources
        self.cloudSyncIntent = cloudSyncIntent
        self.deletionTokens = deletionTokens
        self.restorations = restorations
        self.dataManagementWriter = dataManagementWriter
        self.storageFixtureShelf = storageFixtureShelf
    }

    nonisolated var scope: DataScopeAuthority { reads.scope }

    func removeReclaimedCoverCopies(_ copies: [UserValueRows.CoverCopy], index: ReaderIndex) async {
        await coverResources.removeReclaimedCopies(copies, index: index, scope: scope, dataDirectoryName: userDirectoryName)
    }
}
