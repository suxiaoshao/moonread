import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI

public enum SettingsTask: Hashable {
    case reading, statistics, system, library, data, storage, cloud, ai, appearance, guide, about, support
    case metadataCleanup
}

/// Settings owns the menu and its layout. The host supplies summaries and destinations.
public struct SettingsHome<Detail: View, DebugOrigin: View, AdditionalSections: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.theme) private var theme
    @Binding private var selectedTask: SettingsTask?
    private let values: SettingsMenuValues
    @Binding private var aiEnabled: Bool
    private let loadStorage: () async -> Void
    private let detail: () -> Detail
    private let debugOrigin: () -> DebugOrigin
    private let additionalSections: () -> AdditionalSections

    public init(
        selectedTask: Binding<SettingsTask?>, values: SettingsMenuValues, aiEnabled: Binding<Bool>,
        loadStorage: @escaping () async -> Void, @ViewBuilder detail: @escaping () -> Detail,
        @ViewBuilder debugOrigin: @escaping () -> DebugOrigin,
        @ViewBuilder additionalSections: @escaping () -> AdditionalSections
    ) {
        _selectedTask = selectedTask
        self.values = values
        _aiEnabled = aiEnabled
        self.loadStorage = loadStorage
        self.detail = detail
        self.debugOrigin = debugOrigin
        self.additionalSections = additionalSections
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationTitle("设置")
                .navigationSplitViewColumnWidth(min: 300, ideal: 360)
                .task { await loadStorage() }
        } detail: {
            detail()
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: sizeClass, initial: true) { _, value in
            if value == .regular, selectedTask == nil { selectedTask = .reading }
        }
        .background(Color(uiColor: theme.canvas).ignoresSafeArea())
    }

    @ViewBuilder private var sidebar: some View {
        if sizeClass == .regular { settingsList.listStyle(.sidebar) } else { settingsList.listStyle(.insetGrouped).themedPage() }
    }
    private func settingsLink(_ task: SettingsTask, title: LocalizedStringResource, symbol: String, summary: String) -> some View {
        NavigationLink(value: task) {
            SettingsEntry(title: title, symbol: symbol, summary: summary, selected: sizeClass == .regular && selectedTask == task)
        }.tag(task)
    }
    private var settingsList: some View {
        List(selection: $selectedTask) {
            debugOrigin()
            Group {
                Section("阅读") {
                    settingsLink(
                        .reading,
                        title: "阅读设置", symbol: "book", summary: values.readerMode ?? String(localized: "正在加载")
                    ).disabled(values.readerMode == nil).accessibilityIdentifier("readerThemeSettings")
                    settingsLink(
                        .statistics,
                        title: "阅读统计设置", symbol: "chart.bar.xaxis",
                        summary: values.recording.map { String(localized: $0 ? "记录中" : "已暂停") } ?? String(localized: "正在加载")
                    ).accessibilityIdentifier("statisticsSettings")
                    settingsLink(
                        .system,
                        title: "系统集成", symbol: "rectangle.3.group", summary: String(localized: "系统搜索、快捷指令、小组件")
                    ).accessibilityIdentifier("systemIntegrationSettings")
                }.listRowBackground(sizeClass == .regular ? nil : Color(uiColor: theme.surface)).listRowSeparatorTint(
                    Color(uiColor: theme.separator))
            }
            Group {
                Section("书架与数据") {
                    settingsLink(
                        .library,
                        title: "书架管理", symbol: "books.vertical", summary: String(localized: "\(values.shelfCount) 个书架")
                    ).accessibilityIdentifier("libraryManagementSettings")
                    settingsLink(
                        .data,
                        title: LocalizedStringResource("数据管理", table: "DataManagement"), symbol: "externaldrive",
                        summary: String(localized: "小说信息、阅读数据与备份", table: "DataManagement")
                    ).accessibilityIdentifier("dataManagementSettings")
                    settingsLink(
                        .storage,
                        title: LocalizedStringResource("存储空间", table: "Storage"), symbol: "internaldrive",
                        summary: values.storage
                    ).accessibilityIdentifier("storageSettings")
                    if values.cloud != nil {
                        settingsLink(
                            .cloud,
                            title: "iCloud", symbol: "icloud", summary: values.cloud ?? ""
                        ).accessibilityIdentifier("cloudSettings")
                    }
                }.listRowBackground(sizeClass == .regular ? nil : Color(uiColor: theme.surface)).listRowSeparatorTint(
                    Color(uiColor: theme.separator))
            }
            Group {
                Section {
                    if values.aiRegionMessage == nil {
                        Toggle("AI 功能", isOn: $aiEnabled)
                            .tint(Color(uiColor: theme.accent)).accessibilityIdentifier("aiMasterSwitch")
                        if values.aiAvailable {
                            settingsLink(
                                .ai,
                                title: "AI 助手", symbol: "bubble.left.and.bubble.right", summary: aiSummary
                            ).accessibilityIdentifier("aiSettings")
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: values.aiRegionMessage ?? "")
                            Text("已有 AI 数据保留在本机，不会发送。")
                        }.font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                            .accessibilityIdentifier("aiRegionUnavailable")
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    }
                } header: {
                    Text("AI 助手")
                } footer: {
                    if values.aiRegionMessage == nil {
                        Text("关闭后隐藏所有 AI 功能，已有连接、对话和数据共享许可保留。")
                            .padding(.bottom, 16)
                    }
                }.listRowBackground(sizeClass == .regular ? nil : Color(uiColor: theme.surface)).listRowSeparatorTint(
                    Color(uiColor: theme.separator))
            }
            Group {
                Section("外观与语言") {
                    settingsLink(
                        .appearance,
                        title: "应用外观", symbol: "paintpalette", summary: appearanceSummary
                    ).accessibilityIdentifier("appThemeSettings")
                    Button {
                        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                    } label: {
                        SettingsEntry(title: "语言", symbol: "globe", summary: languageSummary)
                    }.accessibilityIdentifier("languageSettings")
                        .accessibilityHint("打开系统设置")
                }.listRowBackground(sizeClass == .regular ? nil : Color(uiColor: theme.surface)).listRowSeparatorTint(
                    Color(uiColor: theme.separator))
            }
            Group {
                Section("帮助与关于") {
                    settingsLink(
                        .guide,
                        title: "使用指南", symbol: "questionmark.circle", summary: String(localized: "导入、阅读与同步")
                    ).accessibilityIdentifier("usageGuideSettings")
                    Link(destination: values.writeReview) {
                        SettingsEntry(title: "给月读评分", symbol: "star", summary: "")
                    }.accessibilityIdentifier("rateMoonread")
                    settingsLink(
                        .about,
                        title: "关于月读", symbol: "info.circle",
                        summary: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
                    ).accessibilityIdentifier("aboutSettings")
                    settingsLink(
                        .support,
                        title: "支持月读", symbol: "heart", summary: ""
                    ).accessibilityIdentifier("tipJarSettings")
                }.listRowBackground(sizeClass == .regular ? nil : Color(uiColor: theme.surface)).listRowSeparatorTint(
                    Color(uiColor: theme.separator))
            }
            additionalSections()
        }
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: theme.canvas))
        .tint(Color(uiColor: theme.accent))
    }
    private var appearanceSummary: String {
        switch values.appMode {
        case .system: String(localized: "跟随系统")
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        }
    }
    private var aiSummary: String {
        let count = values.aiConnectionCount
        return count == 0 ? String(localized: "未添加") : String(localized: "\(count) 个连接")
    }
    private var languageSummary: String {
        let language =
            Locale.current.localizedString(forLanguageCode: Bundle.main.preferredLocalizations.first ?? "zh-Hans")
            ?? String(localized: "系统设置")
        return String(localized: "\(language) · 系统设置")
    }

}

/// Label shared by the compact settings list and the wide sidebar.
public struct SettingsEntry: View {
    private let title: LocalizedStringResource
    private let symbol: String
    private let summary: String
    private let selected: Bool
    @Environment(\.theme) private var theme
    @Environment(\.backgroundProminence) private var backgroundProminence
    @ScaledMetric(relativeTo: .body) private var iconSize = 20.0

    public init(title: LocalizedStringResource, symbol: String, summary: String, selected: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.selected = selected
    }

    public var body: some View {
        let prominentSelection = selected && backgroundProminence == .increased
        let titleColor = Color(uiColor: prominentSelection ? theme.onAccent : theme.ink)
        let summaryColor = Color(uiColor: prominentSelection ? theme.onAccent : theme.secondary)
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: iconSize))
                .frame(width: iconSize + 6)
                .foregroundStyle(selected ? titleColor : summaryColor)
                .accessibilityHidden(true)
            LabeledContent {
                Text(verbatim: summary).foregroundStyle(summaryColor)
            } label: {
                Text(title).foregroundStyle(titleColor)
            }
        }
    }
}

public struct SettingsMenuValues {
    let readerMode: String?
    let recording: Bool?
    let shelfCount: Int
    let storage: String
    let cloud: String?
    let aiRegionMessage: String?
    let aiAvailable: Bool
    let aiConnectionCount: Int
    let appMode: AppAppearanceMode
    let writeReview: URL

    public init(
        readerMode: String?, recording: Bool?, shelfCount: Int, storage: String, cloud: String?,
        aiRegionMessage: String?, aiAvailable: Bool, aiConnectionCount: Int, appMode: AppAppearanceMode,
        writeReview: URL
    ) {
        self.readerMode = readerMode
        self.recording = recording
        self.shelfCount = shelfCount
        self.storage = storage
        self.cloud = cloud
        self.aiRegionMessage = aiRegionMessage
        self.aiAvailable = aiAvailable
        self.aiConnectionCount = aiConnectionCount
        self.appMode = appMode
        self.writeReview = writeReview
    }
}
