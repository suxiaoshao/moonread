import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary
import Observation

extension ScopedReads {
    func savedFilters() async throws -> SavedFilterSnapshot { try await run { try $0.savedFilters() } }
}

extension ScopedWrites {
    func changeSavedFilters(_ change: SavedFilterChange, scope: DataScope) async throws -> SavedFilterSnapshot {
        let admission = try await reads.admission()
        return try await commit(admission) { try $0.changeSavedFilters(change, scope: scope) }
    }
}

extension SavedFilters {
    convenience init(service: AppDataService) {
        self.init(
            read: { try await service.scopedReads.savedFilters() },
            write: { try await service.writes.changeSavedFilters($0, scope: $1) },
            describeError: { ReaderMessages.error($0) })
    }
}
