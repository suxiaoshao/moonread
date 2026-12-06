import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadLibrary

extension MetadataExchangeModel {
    static let shared = MetadataExchangeModel(
        service: .shared,
        directory: URL.applicationSupportDirectory
            .appending(path: "Moonread", directoryHint: .isDirectory).appending(path: "MetadataImport", directoryHint: .isDirectory))

    convenience init(service: AppDataService, directory: URL? = nil) {
        self.init(
            source: .init(
                metadataImportScope: { await service.metadata.metadataImportScope() },
                previewMetadata: { try await service.metadata.previewMetadata($0, expectedScope: $1, progress: $2) },
                confirmMetadata: { try await service.metadata.confirmMetadata($0) },
                applyMetadata: { await service.metadata.applyMetadata($0, progress: $1) },
                exportMetadata: { try await service.metadata.exportMetadata(shelfID: $0, format: $1, progress: $2) },
                describeError: { ReaderMessages.error($0) }
            ), directory: directory)
    }

    #if MOONREAD_INTERNAL_TOOLS
        func cleanMetadata(_ confirmation: MetadataCleanupConfirmation, service: AppDataService) async throws -> Int {
            try await withMetadataCleanup(unavailable: MetadataCleanupError.busy) {
                try await service.metadata.cleanMetadata(confirmation)
            }
        }
    #endif
}
