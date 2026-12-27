import MoonreadDesign
import SwiftUI

public struct DataManagementPage<Information: View, Metadata: View, Backup: View, Issues: View, Records: View, Deletion: View>: View {
    @Environment(\.theme) private var theme
    let issueCount: Int?
    let message: String?
    let error: String?
    let information: () -> Information
    let metadata: () -> Metadata
    let backup: () -> Backup
    let issues: () -> Issues
    let records: () -> Records
    let deletion: () -> Deletion

    public init(
        issueCount: Int?, message: String?, error: String?,
        @ViewBuilder information: @escaping () -> Information,
        @ViewBuilder metadata: @escaping () -> Metadata, @ViewBuilder backup: @escaping () -> Backup,
        @ViewBuilder issues: @escaping () -> Issues, @ViewBuilder records: @escaping () -> Records,
        @ViewBuilder deletion: @escaping () -> Deletion
    ) {
        self.issueCount = issueCount
        self.message = message
        self.error = error
        self.information = information
        self.metadata = metadata
        self.backup = backup
        self.issues = issues
        self.records = records
        self.deletion = deletion
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("按书管理", tableName: "DataManagement").font(.headline)
                    VStack(spacing: 0) {
                        NavigationLink {
                            information()
                        } label: {
                            managementLabel("小说信息", "查看、编辑或清除作者、标签、封面等", symbol: "book")
                        }.accessibilityIdentifier("bookMetadataList")
                        ThemedDivider()
                        NavigationLink {
                            records()
                        } label: {
                            managementLabel("阅读数据", "查看阅读记录，或删除整本数据", symbol: "clock.arrow.circlepath")
                        }.accessibilityIdentifier("readingDataList")
                    }
                    .buttonStyle(.plain)
                    .background(Color(uiColor: theme.surface), in: .rect(cornerRadius: 12))
                    deletion()
                }
                metadata()
                VStack(alignment: .leading, spacing: 16) {
                    Label {
                        Text("阅读数据备份", tableName: "MetadataExchange")
                    } icon: {
                        Image(systemName: "externaldrive")
                    }.font(.headline)
                    VStack(alignment: .leading, spacing: 16) {
                        Text("备份进度、书签、标注与批注等阅读数据，与小说信息分开。", tableName: "MetadataExchange").font(.subheadline).foregroundStyle(
                            Color(uiColor: theme.secondary))
                        backup()
                        if let message { Text(verbatim: message).font(.footnote).accessibilityIdentifier("readingDataResult") }
                        if let error {
                            Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(
                                Color(uiColor: theme.destructive)
                            ).accessibilityIdentifier("readingDataError")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if issueCount != 0 {
                    NavigationLink {
                        issues()
                    } label: {
                        HStack {
                            Label {
                                if let issueCount {
                                    Text("\(issueCount) 项需要处理", tableName: "DataManagement")
                                } else {
                                    Text("需要处理", tableName: "DataManagement")
                                }
                            } icon: {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(uiColor: theme.warning))
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                                .foregroundStyle(Color(uiColor: theme.secondary)).accessibilityHidden(true)
                        }
                        .foregroundStyle(Color(uiColor: theme.ink))
                        .padding().background(Color(uiColor: theme.surface), in: .rect(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("readingDataIssues")
                }
            }.padding(20).frame(maxWidth: 690, alignment: .leading).frame(maxWidth: .infinity)
        }
        .themedPage().navigationTitle(Text("数据管理", tableName: "DataManagement"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func managementLabel(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey, symbol: String) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title, tableName: "DataManagement").font(.body.weight(.medium))
                    Text(subtitle, tableName: "DataManagement").font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                }
            } icon: {
                Image(systemName: symbol)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color(uiColor: theme.secondary)).accessibilityHidden(true)
        }
        .foregroundStyle(Color(uiColor: theme.ink))
        .padding().contentShape(Rectangle())
    }
}
