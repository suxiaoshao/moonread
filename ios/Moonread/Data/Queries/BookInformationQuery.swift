import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes

extension ScopedReads {
    func bookInformation(_ target: BookTarget, fileID: String?, includeRecordSource: Bool) async throws
        -> (LibraryEntry?, BookDetailsResult)
    {
        try await run {
            try $0.bookInformation(target, fileID: fileID, includeRecordSource: includeRecordSource).resolved()
        }
    }

    func bookInformationUpdates(_ target: BookTarget, fileID: String?, includeRecordSource: Bool) async throws
        -> AsyncThrowingStream<BookInformationRead.Update, Error>
    {
        try await run { try $0.bookInformationUpdates(target, fileID: fileID, includeRecordSource: includeRecordSource) }
    }
}

extension BookMetadataCoordinator {
    func metadataExchangeInputs(_ request: MetadataExchangeRequest, configuration: UUID) async throws -> MetadataExchangeRows.Result {
        guard configuration == userCloudConfigurationRevision else { throw ReadingDataError.changed }
        try Task.checkCancellation()
        let result = try await reads.run { try $0.metadataExchangeInputs(request) }
        guard configuration == userCloudConfigurationRevision else { throw ReadingDataError.changed }
        return result
    }

}
