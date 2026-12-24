import Combine
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

public struct ManagedMetadataPage<Cover: View, Editor: View>: View {
    private let load: () async throws -> [ManagedBookMetadata]
    private let clear: ([ManagedBookMetadata]) async throws -> Void
    private let cover: (ManagedBookMetadata) -> Cover
    private let editor: (ManagedBookMetadata) -> Editor
    private let syncRequested: Bool

    public init(
        syncRequested: Bool, load: @escaping () async throws -> [ManagedBookMetadata],
        clear: @escaping ([ManagedBookMetadata]) async throws -> Void,
        @ViewBuilder cover: @escaping (ManagedBookMetadata) -> Cover,
        @ViewBuilder editor: @escaping (ManagedBookMetadata) -> Editor
    ) {
        self.syncRequested = syncRequested
        self.load = load
        self.clear = clear
        self.cover = cover
        self.editor = editor
    }

    @Environment(\.theme) private var theme
    @FocusState private var searchFocused: Bool
    @State private var books: [ManagedBookMetadata]?
    @State private var identifiers = [String: String]()
    @State private var query = ""
    @State private var searching = false
    @State private var unlinked = false
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var confirmation: [ManagedBookMetadata]?
    @State private var clearing = false
    @State private var cleared: Int?
    @State private var error: String?
    @State private var revision = UUID()
    @State private var detail: String?
    @State private var editing: ManagedBookMetadata?

    private var visible: [ManagedBookMetadata] {
        (books ?? []).filter { (!unlinked || $0.names.isEmpty) && $0.matches(query) }
    }

    public var body: some View {
        let results = visible
        List(selection: selecting ? $selected : nil) {
            Section {
                if results.isEmpty {
                    if books == nil && error == nil {
                        ProgressView()
                    } else {
                        ContentUnavailableView {
                            Label {
                                Text(books?.isEmpty == true ? "暂无小说信息" : "没有匹配的小说信息", tableName: "DataManagement")
                            } icon: {
                                Image(systemName: "book")
                            }
                        }.accessibilityIdentifier("emptyMetadataList")
                    }
                }
                ForEach(results) { item in
                    Group {
                        if selecting {
                            summary(item)
                        } else {
                            Button {
                                detail = item.id
                            } label: {
                                summary(item).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    .tag(item.id)
                    .accessibilityIdentifier("metadataBook-" + item.id)
                    .listRowBackground(Color(uiColor: theme.surface))
                }
            } header: {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(selection: $unlinked) {
                        Text("全部 \(books?.count ?? 0)", tableName: "DataManagement").tag(false)
                        Text("不在书架上 \(books?.count(where: { $0.names.isEmpty }) ?? 0)", tableName: "DataManagement").tag(true)
                    } label: {
                        Text("小说信息", tableName: "DataManagement")
                    }.pickerStyle(.segmented).accessibilityIdentifier("metadataScope")
                    if let cleared {
                        Label {
                            Text("已清除 \(cleared) 本的小说信息。", tableName: "DataManagement")
                        } icon: {
                            Image(systemName: "checkmark.circle")
                        }
                        .font(.subheadline).accessibilityIdentifier("metadataCleared")
                    }
                }
                .textCase(nil).environment(\.editMode, .constant(.inactive))
            }
        }
        .themedPage()
        .navigationTitle(
            selecting ? Text("已选 \(selected.count) 本", tableName: "DataManagement") : Text("小说信息", tableName: "DataManagement")
        )
        .toolbarTitleDisplayMode(selecting || searching ? .inline : .large)
        .searchable(
            text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("搜索书名、作者或标签", tableName: "DataManagement")
        )
        .searchFocused($searchFocused)
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
        .navigationBarBackButtonHidden(selecting)
        .toolbar { selectionTools(results) }
        .toolbarVisibility(selecting ? .hidden : .automatic, for: .tabBar)
        .onChange(of: selected) { _, values in
            if !values.isEmpty { searchFocused = false }
        }
        .onChange(of: unlinked) {
            searchFocused = false
            selected.removeAll()
            cleared = nil
        }
        .onChange(of: query) {
            selected.removeAll()
            cleared = nil
        }
        .refreshable { await refresh() }
        .task(id: revision) { await refresh() }
        .onReceive(
            NotificationCenter.default.publisher(for: .bookMetadataChanged)
                .merge(
                    with: NotificationCenter.default.publisher(for: .cloudDataReceived),
                    NotificationCenter.default.publisher(for: .libraryIndexScanCommitted),
                    NotificationCenter.default.publisher(for: .readingDataChanged)
                )
                .receive(on: DispatchQueue.main)
        ) { _ in if !clearing { revision = UUID() } }
        .onReceive(NotificationCenter.default.publisher(for: .readingContinuationInvalidated).receive(on: DispatchQueue.main)) { _ in
            selected.removeAll()
            confirmation = nil
            editing = nil
            books = nil
            revision = UUID()
        }
        .navigationDestination(item: $detail) { id in
            if let item = books?.first(where: { $0.id == id }) {
                detailView(item).modifier(alerts(active: true))
            }
        }
        .modifier(alerts(active: detail == nil))
    }

    @ToolbarContentBuilder private func selectionTools(_ results: [ManagedBookMetadata]) -> some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                let all = !results.isEmpty && selected.count == results.count
                Button {
                    selected = all ? [] : Set(results.map(\.id))
                } label: {
                    Text(all ? "取消全选" : "全选", tableName: "DataManagement")
                }.disabled(results.isEmpty).accessibilityIdentifier("selectAllMetadata")
            }
            ToolbarItem(placement: .bottomBar) {
                Button(role: .destructive) {
                    confirmation = results.filter { selected.contains($0.id) }
                } label: {
                    Label {
                        Text("清除 \(selected.count) 本", tableName: "DataManagement")
                    } icon: {
                        Image(systemName: "eraser")
                    }
                }
                .labelStyle(.iconOnly).disabled(selected.isEmpty).accessibilityIdentifier("clearSelectedMetadata")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                SystemToolbarButton("完成", role: .confirm, action: toggleSelection)
                    .accessibilityIdentifier("finishMetadataSelection")
            } else {
                Button(action: toggleSelection) {
                    Label {
                        Text("选择", tableName: "DataManagement")
                    } icon: {
                        Image(systemName: "checkmark.circle")
                    }
                }
                .labelStyle(.iconOnly).disabled(results.isEmpty).accessibilityIdentifier("selectMetadata")
            }
        }
    }

    private func toggleSelection() {
        searchFocused = false
        selected.removeAll()
        selecting.toggle()
        cleared = nil
    }

    private func summary(_ item: ManagedBookMetadata) -> some View {
        HStack(spacing: 12) {
            cover(item).frame(width: 48, height: 68).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if item.title.isEmpty {
                    Text("书名未知", tableName: "DataManagement").font(.headline)
                } else {
                    Text(verbatim: item.title).font(.headline).lineLimit(2)
                }
                let fields = ([item.value.author] + item.value.tags).filter { !$0.isEmpty }
                Group {
                    if !fields.isEmpty {
                        Text(verbatim: fields.joined(separator: " · "))
                    } else if !item.value.synopsis.isEmpty {
                        Text(verbatim: item.value.synopsis)
                    } else if item.value.status != .unread {
                        Text(item.value.status.label)
                    } else {
                        Text("自定义封面", tableName: "DataManagement")
                    }
                }.font(.subheadline).lineLimit(1)
                ViewThatFits(in: .horizontal) {
                    HStack { identity(item) }
                    VStack(alignment: .leading) { identity(item) }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private func identity(_ item: ManagedBookMetadata) -> some View {
        if item.names.isEmpty {
            Text("不在书架上", tableName: "DataManagement")
        } else {
            Text("书架上 · \(item.names.count) 份文件", tableName: "DataManagement")
        }
        if let identifier = identifiers[item.id] {
            Text("记录编号 \(identifier)", tableName: "DataManagement")
        }
    }

    private var syncNotice: String {
        syncRequested
            ? String(localized: "修改将同步到同一账户的其他设备。", table: "DataManagement")
            : String(localized: "当前只在本机修改。", table: "DataManagement")
    }

    private func detailView(_ item: ManagedBookMetadata) -> some View {
        Form {
            Section {
                summary(item)
                if let previous = item.previousName {
                    LabeledContent {
                        Text(verbatim: previous)
                    } label: {
                        Text("上次文件", tableName: "DataManagement")
                    }
                }
            }.listRowBackground(Color(uiColor: theme.surface))
            Section {
                LabeledContent("作者") { field(item.value.author) }.accessibilityIdentifier("managedAuthor")
                LabeledContent("标签") { field(item.value.tags.joined(separator: "、")) }
                LabeledContent {
                    if item.value.status == .unread { Text("未指定", tableName: "DataManagement") } else { Text(item.value.status.label) }
                } label: {
                    Text("手动阅读状态", tableName: "DataManagement")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("简介")
                    field(item.value.synopsis).foregroundStyle(.secondary)
                }
            } footer: {
                Text("相同正文的多份文件共用一份小说信息。\(syncNotice)", tableName: "DataManagement")
            }.listRowBackground(Color(uiColor: theme.surface))
            Section {
                Button(role: .destructive) {
                    confirmation = [item]
                } label: {
                    Text("清除小说信息", tableName: "DataManagement").foregroundStyle(Color(uiColor: theme.destructive))
                }
                .accessibilityIdentifier("clearBookMetadata")
            } footer: {
                Text("保留阅读记录，不删除小说文件。", tableName: "DataManagement")
            }.listRowBackground(Color(uiColor: theme.surface))
        }
        .themedPage().navigationTitle(Text("小说信息", tableName: "DataManagement")).toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("编辑", systemImage: "pencil") { editing = item }.labelStyle(.iconOnly).accessibilityIdentifier("editManagedMetadata")
            }
        }
        .sheet(item: $editing, onDismiss: { Task { await refresh() } }) { snapshot in editor(snapshot) }
    }

    @ViewBuilder private func field(_ value: String) -> some View {
        if value.isEmpty { Text("未填写", tableName: "DataManagement") } else { Text(verbatim: value) }
    }

    private func refresh() async {
        do {
            let items = try await load()
            try Task.checkCancellation()
            identifiers = ManagedBookMetadata.identifiers(for: items)
            books = items
            selected.formIntersection(visible.map(\.id))
            if let detail, !items.contains(where: { $0.id == detail }) { self.detail = nil }
        } catch is CancellationError {} catch { self.error = ReaderMessages.error(error) }
    }

    private func alerts(active: Bool) -> some ViewModifier {
        MetadataAlerts(active: active, confirmation: $confirmation, error: $error, clearing: clearing, syncNotice: syncNotice) { items in
            clearing = true
            Task {
                defer { clearing = false }
                do {
                    try await clear(items)
                    detail = nil
                    selecting = false
                    selected.removeAll()
                    cleared = items.count
                    await refresh()
                } catch {
                    self.error = ReaderMessages.error(error)
                    await refresh()
                }
            }
        }
    }
}

private struct MetadataAlerts: ViewModifier {
    let active: Bool
    @Binding var confirmation: [ManagedBookMetadata]?
    @Binding var error: String?
    let clearing: Bool
    let syncNotice: String
    let clear: ([ManagedBookMetadata]) -> Void

    func body(content: Content) -> some View {
        let count = confirmation?.count ?? 0
        content
            .disabled(clearing)
            .overlay { if clearing { ProgressView() } }
            .alert(
                Text("清除 \(count) 本的小说信息？", tableName: "DataManagement"),
                isPresented: Binding(get: { active && confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                presenting: confirmation
            ) { items in
                Button(role: .destructive) {
                    clear(items)
                } label: {
                    Text("清除 \(items.count) 本", tableName: "DataManagement")
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text(
                    "将清除作者、简介、标签、手动阅读状态和自定义封面。同一正文的多份文件共用这份信息。\n\n保留小说文件、阅读进度、书签、标注、批注、人工目录和统计。\n\n\(syncNotice)",
                    tableName: "DataManagement")
            }
            .alert(
                Text("暂时无法完成", tableName: "DataManagement"),
                isPresented: Binding(get: { active && error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(verbatim: error ?? "")
            }
    }
}
