import Combine
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary
import MoonreadSearchText
import SwiftUI

extension BookSearchEditor {
    init(search: AppSearch, model: LibraryModel, draft: BookSearchDraft, savedConfiguration: BookSearchConfiguration?) {
        self.init(
            source: model.searchEditorSource(), draft: draft, savedConfiguration: savedConfiguration,
            termIsEmpty: { search.term.isEmpty }, apply: { search.configuration = $0 })
    }
}

extension LibraryModel {
    func searchEditorSource(location: LibraryLocation? = nil) -> BookSearchEditorSource {
        let service = service
        return .init(
            shelfTitle: shelfTitle, shelves: { self.shelves },
            metadataOptions: {
                try await service.scopedReads.metadataOptionsUpdates(shelfID: location?.shelfID, parentPath: location?.path ?? "")
            },
            accountChanges: NotificationCenter.default.publisher(for: .readingContinuationInvalidated, object: service)
                .receive(on: DispatchQueue.main).eraseToAnyPublisher(),
            untaggedCount: { try await service.scopedReads.untaggedBookCount(catalogueScope(location, recursive: true)) },
            describeError: { ReaderMessages.error($0) })
    }

    func browseFilter(
        at location: LibraryLocation, host: LibraryBrowsingHost,
        catalogue: BookSearchConfiguration? = nil
    ) -> LibraryBrowseFilter {
        let service = service
        let scope = catalogueScope(location, recursive: true)
        return LibraryBrowseFilter(
            location: location, configuration: catalogue ?? .init(),
            directoryOrder: catalogue == nil ? directoryOrders : nil,
            source: searchEditorSource(location: location), filters: savedFilters, results: AppSearchResults(service: service),
            observe: { results, key in
                let spec = LibraryQueryRules.SearchSpec(profile: .library, configuration: key.configuration)
                await results.observe(key, hasCriteria: true) {
                    try await service.scopedReads.searchInvalidations(spec)
                } search: {
                    try await service.scopedReads.libraryCatalogueSearch(scope, spec: spec)
                } conversations: {
                    []
                }
            }, count: savedFilterCount,
            openSaved: { host.navigate(.savedFilter($0), in: self) },
            showShelf: { host.navigate(.allBooks(location.shelfID, $0), in: self) })
    }
}
