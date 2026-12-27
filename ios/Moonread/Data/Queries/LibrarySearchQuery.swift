import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadSearchText

extension ScopedReads {
    func aiFoundBookPage(query: String, scope: LibraryLocation?, configuration: BookSearchConfiguration, offset: Int, limit: Int)
        async throws
        -> (books: [FilteredBookHit], count: Int, unknownCount: Int)
    {
        let catalogue = catalogueScope(scope, recursive: true)
        return try await run {
            try $0.aiFilteredBookPage(configuration, query: query, catalogue: catalogue, offset: offset, limit: limit)
        }
    }

    func libraryCatalogueSearch(_ scope: CatalogueScope, spec: LibraryQueryRules.SearchSpec) async throws -> LibraryQueryRules.SearchOutcome
    {
        try await run { try $0.searchCatalogue(scope, spec: spec) }
    }

    func searchLibrary(query: String, configuration: BookSearchConfiguration, virtualShelf: Bool = false) async throws
        -> LibraryQueryRules.SearchOutcome
    {
        try await libraryCatalogueSearch(
            .all, spec: .init(profile: .library, query: query, configuration: configuration, virtualShelf: virtualShelf))
    }

    func untaggedBookCount(_ scope: CatalogueScope = .all) async throws -> Int {
        try await run { try $0.untaggedBookCount(scope) }
    }

    func searchCatalogue(_ location: LibraryLocation?, spec: LibraryQueryRules.SearchSpec) async throws -> [LibraryEntry] {
        try await libraryCatalogueSearch(catalogueScope(location, recursive: true), spec: spec).entries
    }

    func metadataOptionsUpdates(shelfID: String?, parentPath: String = "") async throws -> AsyncThrowingStream<
        LibraryMetadataOptions, Error
    > {
        try await run { try $0.metadataOptionsUpdates(shelfID: shelfID, parentPath: parentPath) }
    }

    func metadataOptions(shelfID: String?) async throws -> LibraryMetadataOptions {
        try await run { try $0.metadataOptions(shelfID: shelfID) }
    }

    func searchInvalidations(_ spec: LibraryQueryRules.SearchSpec) async throws -> AsyncThrowingStream<Void, Error> {
        try await run { try $0.searchInvalidations(spec) }
    }
}
