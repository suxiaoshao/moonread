import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import Synchronization

extension ScopedReads {
    /// Acquire an account-scoped snapshot on the existing pool, and finish
    /// CPU work on a utility task after the reader has returned the values.
    func fixedPublicationRead<Input: Sendable, Output: Sendable>(
        _ read: @escaping @Sendable (ReaderIndex) async throws -> Input,
        project: @escaping @Sendable (Input) throws -> Output
    ) async throws -> Output {
        let admission = try await admission()
        let value = try await checked(admission) {
            let input = try await read(admission.index)
            return try await BlockingWork.background.run(priority: .utility) { try project(input) }
        }
        guard !scope.changing else { throw CancellationError() }
        return value
    }

    func systemBookCatalogue() async throws -> SystemReadingRead.Catalogue {
        try await fixedPublicationRead({ try await $0.systemCatalogueInputs() }, project: SystemReadingRead.project)
    }
}
