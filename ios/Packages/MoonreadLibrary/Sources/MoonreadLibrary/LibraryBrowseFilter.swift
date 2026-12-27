import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

@MainActor @Observable public final class LibraryDirectoryOrders {
    private let defaults: UserDefaults
    private let key: String
    private var orders: [String: [BookSearchSort]]

    public init(defaults: UserDefaults, session: String?) {
        self.defaults = defaults
        key = "Moonread.directorySorts.\(session ?? "device")"
        orders =
            defaults.data(forKey: key).flatMap {
                try? JSONDecoder().decode([String: [BookSearchSort]].self, from: $0)
            } ?? [:]
    }

    public subscript(shelf: String) -> [BookSearchSort] {
        get { orders[shelf] ?? [] }
        set {
            guard newValue != self[shelf] else { return }
            orders[shelf] = newValue.isEmpty ? nil : newValue
            defaults.set(try? JSONEncoder().encode(orders), forKey: key)
        }
    }
}

/// Each page owns its condition tree. Only direct directory ordering is a device preference.
@MainActor @Observable public final class LibraryBrowseFilter {
    let location: LibraryLocation
    let source: BookSearchEditorSource
    let filters: SavedFilters
    let results: AppSearchResults
    let observe: (AppSearchResults, SearchKey) async -> Void
    let count: (BookSearchConfiguration) async throws -> Int
    let openSaved: (UUID) -> Void
    let showShelf: (BookSearchConfiguration) -> Void
    private let directoryOrder: LibraryDirectoryOrders?
    private var local: BookSearchConfiguration
    var draft: BookSearchDraft?
    var naming: SavedFilterNameRequest?
    var created: UUID?
    var retry = 0

    public init(
        location: LibraryLocation, configuration: BookSearchConfiguration = .init(),
        directoryOrder: LibraryDirectoryOrders? = nil, source: BookSearchEditorSource,
        filters: SavedFilters, results: AppSearchResults,
        observe: @escaping (AppSearchResults, SearchKey) async -> Void,
        count: @escaping (BookSearchConfiguration) async throws -> Int,
        openSaved: @escaping (UUID) -> Void, showShelf: @escaping (BookSearchConfiguration) -> Void
    ) {
        self.location = location
        self.local = configuration
        self.directoryOrder = directoryOrder
        self.source = source
        self.filters = filters
        self.results = results
        self.observe = observe
        self.count = count
        self.openSaved = openSaved
        self.showShelf = showShelf
    }

    var configuration: BookSearchConfiguration {
        get {
            var value = local
            if let directoryOrder { value.sorts = directoryOrder[location.shelfID] }
            return value
        }
        set {
            local = newValue
            directoryOrder?[location.shelfID] = newValue.sorts
        }
    }
    var recursive: Bool { directoryOrder == nil ? configuration.booksOnly : !local.root.children.isEmpty }
    var key: SearchKey {
        .init(
            term: "", configuration: configuration, virtualShelf: false, revision: results.authorityRevision,
            retry: retry, aiAvailable: false)
    }
    var current: Bool { results.completedKey == key }
    var entries: [LibraryEntry] { current ? results.entries : [] }
    var scope: String {
        let shelf = source.shelfTitle(location.shelfID)
        return location.path.isEmpty ? shelf : shelf + " · " + location.path
    }
}

struct LibraryFilterButton: View {
    let active: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        Button("筛选与排序", systemImage: "line.3.horizontal.decrease", action: action)
            .tint(Color(uiColor: active ? theme.accent : theme.ink))
            .accessibilityIdentifier("searchFilters")
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct LibraryBrowsePresentation: ViewModifier {
    @Bindable var filter: LibraryBrowseFilter
    let catalogue: Bool
    func body(content: Content) -> some View {
        let key = filter.key
        content
            .task(id: key) {
                if filter.recursive {
                    await filter.observe(filter.results, key)
                } else {
                    filter.results.reset()
                }
            }
            .sheet(item: $filter.draft) { draft in
                BookSearchEditor(
                    source: filter.source, draft: draft, savedConfiguration: nil,
                    fixedScope: filter.scope, catalogue: catalogue, termIsEmpty: { true },
                    apply: { filter.configuration = $0 })
            }
            .sheet(
                item: $filter.naming,
                onDismiss: {
                    if let id = filter.created {
                        filter.created = nil
                        filter.openSaved(id)
                    }
                }
            ) { request in
                SavedFilterNameSheet(
                    request: request, filters: filter.filters, shelfTitle: filter.source.shelfTitle,
                    count: filter.count, saved: { filter.created = $0 })
            }
            .onChange(of: filter.filters.revision) {
                filter.naming = nil
                filter.created = nil
            }
    }
}

struct LibraryBrowseSummary: View {
    let filter: LibraryBrowseFilter
    var continuous = false
    var shelfBookCount: Int = 0
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: LayoutTokens.compact) {
            if filter.recursive, let error = filter.results.error {
                Text(error)
                Button("重试") { filter.retry += 1 }
            } else if !filter.recursive || filter.current {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        scope.fixedSize()
                        Spacer()
                        action.fixedSize()
                    }
                    VStack(alignment: .leading) {
                        scope
                        action
                    }
                }
                if continuous { Text("已按排序连续显示，暂不按名称分组") }
                if filter.recursive && filter.results.unknownCount > 0 {
                    Text("有 \(filter.results.unknownCount) 本因身份或相关数据尚未确定，未参与当前条件的结果。")
                }
                if filter.recursive && filter.entries.isEmpty { Text("没有符合条件的小说") }
            } else {
                ProgressView()
            }
        }
        .font(.footnote)
        .foregroundStyle(Color(uiColor: theme.secondary))
        .buttonStyle(.borderless)
        .tint(Color(uiColor: theme.accent))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var scope: some View {
        if !filter.recursive {
            Text(filter.configuration.sortDescription(hasTerm: false))
        } else if filter.location.path.isEmpty {
            Text("\(filter.entries.count) 本小说")
        } else {
            Text("当前文件夹（含子目录）· \(filter.entries.count) 本")
        }
    }
    @ViewBuilder private var action: some View {
        if !filter.location.path.isEmpty {
            Button {
                filter.showShelf(filter.configuration)
            } label: {
                Label("在整架查看", systemImage: "chevron.right").frame(minHeight: LayoutTokens.hit)
            }.accessibilityIdentifier("viewWholeShelf")
        } else {
            Button {
                filter.naming = .save(
                    filter.configuration.limitedToShelf(filter.location.shelfID), term: "",
                    searchCount: filter.recursive ? filter.entries.count : shelfBookCount)
            } label: {
                Label("保存为虚拟书架", systemImage: "line.3.horizontal.decrease.circle").frame(minHeight: LayoutTokens.hit)
            }
            .disabled(filter.filters.snapshot == nil || filter.filters.saving || filter.results.refreshing)
            .accessibilityIdentifier("saveShelfFilter")
        }
    }
}
