import AISDKProvider
import ImageIO
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

/// The person's own words: trailing and content-hugging on the accent tint.
/// The leading reserve shrinks at accessibility sizes so long text stays comfortable.
struct AIUserMessage: View {
    let id: String
    let text: String
    let attachments: [AIReadingAttachment]
    let preview: (AIReadingAttachment) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    init(entry: AIAgentEntry, preview: @escaping (AIReadingAttachment) -> Void) {
        id = entry.id
        text = entry.userText ?? AIConversationTurn.text(entry.message.object["content"])
        attachments = entry.readingAttachments
        self.preview = preview
    }
    init(input: AIAgentInput, preview: @escaping (AIReadingAttachment) -> Void) {
        id = input.id
        text = input.text
        attachments = input.readingAttachments
        self.preview = preview
    }
    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: typeSize.isAccessibilitySize ? LayoutTokens.content : 48)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .textSelection(.enabled).foregroundStyle(Color(uiColor: theme.ink))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("aiUserMessage-\(id)")
                ForEach(attachments) { attachment in
                    Button {
                        preview(attachment)
                    } label: {
                        Label(attachment.summary, systemImage: attachment.symbol).labelStyle(AICompactLabelStyle())
                            .font(.footnote).lineLimit(2).multilineTextAlignment(.leading)
                            .foregroundStyle(Color(uiColor: theme.secondary))
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, LayoutTokens.control).padding(.vertical, 10)
            .background(Color(uiColor: theme.accentSurface), in: .rect(cornerRadius: LayoutTokens.inputRadius))
        }
    }
}

private struct AIProcessLoading: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if reduceMotion { Image(systemName: "hourglass").font(.caption) } else { ProgressView().controlSize(.mini) }
        }.frame(width: 16, height: 16).accessibilityLabel("进行中")
    }
}

private struct AIProcessBlockView: View {
    let block: AIProcessBlock
    let outcome: AIAgentStatus
    let conversationID: String
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    @Environment(\.aiRetainsCollapsingToolGroup) private var retainsCollapsingToolGroup
    @ScaledMetric(relativeTo: .subheadline) private var groupIconWidth: CGFloat = 16
    let expansion: AIProcessExpansionState
    let toggle: AIProcessExpansionHandler
    let searchSummary: (AIConversationSearchSummary) -> AnyView
    private var runningItem: AIProcessItem? { block.items.last(where: \.isRunning) }
    var body: some View {
        if block.isMessage {
            VStack(alignment: .leading, spacing: 4) {
                if block.items[0].kind == .input {
                    Label("补充消息", systemImage: "bubble.left").font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                }
                Text(block.items[0].text).textSelection(.enabled)
            }
        } else if block.items.count == 1 {
            processRow(block.items[0])
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    toggle(.group(block.id))
                } label: {
                    HStack(spacing: 8) {
                        Image(
                            systemName: runningItem.map { AIToolPresentation.symbol($0.name, input: $0.input, output: $0.output) }
                                ?? "list.bullet"
                        )
                        .frame(width: groupIconWidth)
                        Text(AIToolPresentation.groupTitle(block.items.map(\.name))).lineLimit(1).truncationMode(.tail)
                            .foregroundStyle(Color(uiColor: runningItem == nil ? theme.secondary : theme.ink))
                            .fontWeight(runningItem == nil ? nil : .medium)
                        Spacer(minLength: 0)
                        if runningItem != nil {
                            AIProcessLoading()
                        } else if block.items.contains(where: { $0.output?.object["status"]?.string == "error" }) {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(Color(uiColor: theme.destructive))
                        }
                        Text("\(block.items.count) 次调用").font(.footnote).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption2)
                            .rotationEffect(.degrees(expansion.group ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: expansion.group)
                    }.font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary)).frame(minHeight: 32)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(expansion.group ? String(localized: "已展开") : String(localized: "已收起"))
                    .accessibilityIdentifier("aiProcessGroup-\(block.id)")
                    .aiProcessHeaderGeometry("group-" + block.id)
                if expansion.group || retainsCollapsingToolGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(block.items) { processRow($0) }
                    }
                    .padding(.leading, LayoutTokens.content)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color(uiColor: theme.separator)).frame(width: 2)
                            .accessibilityHidden(true)
                    }
                    .padding(.leading, (groupIconWidth - 2) / 2)
                    .allowsHitTesting(expansion.group)
                    .accessibilityHidden(!expansion.group)
                }
            }.accessibilityElement(children: .contain)
        }
    }

    private func processRow(_ item: AIProcessItem) -> AIProcessRow {
        AIProcessRow(
            item: item, outcome: outcome, conversationID: conversationID,
            hasReplyResult: expansion.replyResultCalls.contains(item.id), requestNames: expansion.requestNames[item.id] ?? .init(),
            expanded: expansion.reasoning.contains(item.id), toggle: toggle, searchSummary: searchSummary)
    }
}

struct AIProcessRow: View {
    let item: AIProcessItem
    let outcome: AIAgentStatus
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    var conversationID: String? = nil
    var hasReplyResult = false
    var requestNames = AIToolRequestNames()
    var expanded = false
    let toggle: AIProcessExpansionHandler
    let searchSummary: (AIConversationSearchSummary) -> AnyView
    @State private var showingDetail = false
    var body: some View {
        Group {
            if item.kind == .reasoning && !item.text.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        toggle(.reasoning(item.id))
                    } label: {
                        HStack(spacing: 8) {
                            rowLabel
                            Image(systemName: "chevron.right").font(.caption2)
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: expanded)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).fixedSize(horizontal: false, vertical: true).foregroundStyle(Color(uiColor: theme.secondary))
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(expanded ? String(localized: "已展开") : String(localized: "已收起"))
                        .accessibilityIdentifier("aiReasoning-\(item.id)")
                        .aiProcessHeaderGeometry("reasoning-" + item.id)
                    if expanded {
                        Text(item.text).textSelection(.enabled).font(.subheadline)
                            .foregroundStyle(Color(uiColor: theme.ink))
                    }
                }.accessibilityElement(children: .contain)
            } else if item.kind == .tool {
                let result = AIToolResultDetails(item: item, outcome: outcome, hasReplyResult: hasReplyResult, names: requestNames)
                if result.opensDetail {
                    Button {
                        showingDetail = true
                    } label: {
                        toolLabel(result)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("aiTool-\(item.name)")
                    .sheet(isPresented: $showingDetail) {
                        AIToolDetailView(item: item, result: result, conversationID: conversationID, searchSummary: searchSummary)
                    }
                } else {
                    toolLabel(result).accessibilityIdentifier("aiTool-\(item.name)")
                }
            } else {
                rowLabel
            }
        }
    }

    private func toolLabel(_ result: AIToolResultDetails) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: AIToolPresentation.symbol(item.name, input: item.input, output: item.output))
                .foregroundStyle(Color(uiColor: result.state == .failed ? theme.destructive : theme.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(AIToolPresentation.title(item.name, output: item.output))
                    .foregroundStyle(Color(uiColor: theme.ink))
                if !result.summary.isEmpty {
                    Text(result.summary)
                        .lineLimit(2).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if item.isRunning { AIProcessLoading() }
            if result.opensDetail {
                Image(systemName: "chevron.right").font(.caption2)
                    .foregroundStyle(Color(uiColor: theme.secondary)).accessibilityHidden(true)
            }
        }
        .font(.subheadline).padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: LayoutTokens.hit, alignment: .leading)
        .contentShape(.rect).accessibilityElement(children: .combine)
    }

    private var rowLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
            Text(item.text.isEmpty ? (item.isRunning ? String(localized: "思考中") : String(localized: "已思考")) : item.text)
                .lineLimit(1).truncationMode(.tail)
                .foregroundStyle(Color(uiColor: item.isRunning ? theme.ink : theme.secondary))
            Spacer(minLength: 0)
            if item.isRunning { AIProcessLoading() }
        }.font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary)).frame(minHeight: 32)
    }
}

struct AIToolDetailView: View {
    @Environment(AIService.self) private var ai
    let item: AIProcessItem
    let result: AIToolResultDetails
    let conversationID: String?
    let searchSummary: (AIConversationSearchSummary) -> AnyView
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LayoutTokens.section) {
                    if item.name == "web_search", let output = item.output, item.resultID != nil,
                        output.object["status"]?.string == "ok", let data = output.object["data"]?.object,
                        let model = data["modelID"]?.string
                    {
                        let connection = ai.providers.connections.first { $0.id == data["connectionID"]?.string }
                        Label([connection?.name, model].compactMap { $0 }.joined(separator: " · "), systemImage: "globe").font(.subheadline)
                    }
                    if let filter = result.requestedFilter {
                        filterCards(filter, title: "筛选条件")
                    }
                    if let request = result.requestSection {
                        detailSection(request, showTitle: result.requestedFilter == nil, secondaryTitle: true)
                    }
                    if result.state != .available {
                        if result.sections.isEmpty || result.state == .empty {
                            ContentUnavailableView {
                                Label(result.statusTitle, systemImage: result.state.symbol)
                            } description: {
                                if let explanation = result.explanation { Text(explanation) }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: LayoutTokens.compact) {
                                Label(result.statusTitle, systemImage: result.state.symbol).font(.headline)
                                if let explanation = result.explanation { Text(explanation).font(.subheadline) }
                            }.foregroundStyle(Color(uiColor: theme.secondary))
                        }
                    }
                    if let suggestion = result.suggestedFilter {
                        filterCards(suggestion, title: "筛选建议")
                    }
                    if let books = result.bookResult {
                        let content = AnyView(
                            VStack(alignment: .leading, spacing: LayoutTokens.control) {
                                Text(verbatim: books.title).font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary))
                                ForEach(books.rows) { row in
                                    if row.id != books.rows.first?.id { Divider() }
                                    rowText(row).textSelection(.enabled)
                                }
                            })
                        searchSummary(.books(content: content))
                    }
                    if result.state != .empty {
                        ForEach(result.sections) { section in
                            detailSection(section, showTitle: result.sections.count > 1 || section.isEntity)
                        }
                    }
                    if let notice = result.notice {
                        Text(notice).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding()
                .foregroundStyle(Color(uiColor: theme.ink))
            }.themedPage().navigationTitle(AIToolPresentation.title(item.name, output: item.output))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        SystemToolbarButton("关闭", role: .close) { dismiss() }.labelStyle(.iconOnly)
                    }
                }
        }.tint(Color(uiColor: theme.accent)).preferredColorScheme(theme.scheme)
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    @ViewBuilder private func filterCards(_ filter: AIToolResultDetails.FilterSummary, title: LocalizedStringKey) -> some View {
        searchSummary(.filter(root: filter.root, title: title, sorts: filter.sorts))
    }

    private func detailSection(_ section: AIToolResultDetails.Section, showTitle: Bool, secondaryTitle: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: LayoutTokens.control) {
            if showTitle {
                Text(section.title).font(secondaryTitle ? .footnote : .headline)
                    .foregroundStyle(Color(uiColor: secondaryTitle ? theme.secondary : theme.ink))
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(section.rows) { row in
                detailRow(row).padding(.leading, CGFloat(row.indent) * LayoutTokens.content)
            }
        }
    }

    @ViewBuilder private func detailRow(_ row: AIToolResultDetails.Row) -> some View {
        if let image = row.image, let conversationID {
            VStack(alignment: .leading, spacing: LayoutTokens.compact) {
                AIGeneratedImageView(owner: conversationID, attachment: image)
                rowText(row).textSelection(.enabled)
                if let web = row.web, let url = URL(string: web.url) {
                    Link(destination: url) { Label(web.title, systemImage: "globe") }
                }
            }
        } else if let web = row.web, let url = URL(string: web.url) {
            Link(destination: url) { rowText(row, accessory: "arrow.up.right") }
        } else {
            rowText(row).textSelection(.enabled)
        }
    }

    private func rowText(_ row: AIToolResultDetails.Row, accessory: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let label = row.label {
                LabeledContent {
                    Text(verbatim: row.text).foregroundStyle(Color(uiColor: theme.ink))
                } label: {
                    Text(verbatim: label).foregroundStyle(Color(uiColor: theme.secondary))
                }
            } else if let accessory {
                Label {
                    Text(verbatim: row.text)
                } icon: {
                    Image(systemName: accessory)
                }
            } else {
                Text(verbatim: row.text)
            }
            if let subtitle = row.subtitle {
                Text(verbatim: subtitle).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
            }
        }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    }
}
extension AIConversation {
    var activityTitle: String {
        switch activity.status {
        case .waitingDataSharing: return String(localized: "等待数据共享确认")
        case .waitingConfirmation: return String(localized: "等待确认")
        case .compacting: return String(localized: "整理上下文")
        default:
            let pending = head.pendingCalls.filter { $0.output == nil }
            if pending.count > 1 { return String(localized: "正在执行 \(pending.count) 项操作") }
            return pending.first.map { AIToolPresentation.title($0.name) }
                ?? (activity.reasoningActive ? String(localized: "正在思考") : String(localized: "正在回复"))
        }
    }
    /// All tools and reasoning share one working state; activityTitle retains
    /// the precise operation for VoiceOver.
    public var moonSnapshot: AIMoonSnapshot {
        AIMoonSnapshot(
            conversationID: id, running: running, status: .init(activity.status),
            pose: .live(
                running: running, status: activity.status,
                hasTools: head.pendingCalls.contains { $0.output == nil }, reasoning: activity.reasoningActive),
            label: running ? activityTitle : "")
    }
    /// Whether the latest turn left a proposal for the person to review.
    public var latestTurnProposes: Bool {
        turns.last?.process.contains { item in
            guard item.kind == .tool, item.name.hasPrefix("propose_"), let output = item.output else { return false }
            return !["denied", "error"].contains(output.object["status"]?.string ?? "")
        } ?? false
    }
}

private struct AIGeneratedImageView: View {
    let owner: String
    let attachment: AIImageAttachment
    @State private var image: UIImage?
    @State private var failed = false
    @State private var preview = false
    var body: some View {
        Group {
            if let image {
                Button {
                    preview = true
                } label: {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 320)
                        .clipShape(.rect(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityLabel("查看生成图片")
            } else if failed {
                Label("图片无法读取", systemImage: "photo")
            } else {
                ProgressView()
            }
        }.task(id: attachment.id) {
            do {
                let data = try await AIImageStore.shared.read(owner: owner, ref: attachment.id)
                let thumbnail = await Task.detached {
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return Optional<CGImage>.none }
                    return CGImageSourceCreateThumbnailAtIndex(
                        source, 0,
                        [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 1600,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                        ] as CFDictionary)
                }.value
                if let thumbnail { image = UIImage(cgImage: thumbnail) } else { failed = true }
            } catch { failed = true }
        }.sheet(isPresented: $preview) {
            NavigationStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().padding().themedPage()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                SystemToolbarButton("关闭", role: .close) { preview = false }.labelStyle(.iconOnly)
                            }
                        }
                }
            }
        }
    }
}

struct AIProcessToggleHitShape: Shape {
    static let rowSpace = "aiProcessToggleRow"

    static func target(for label: CGRect) -> CGRect {
        let extra = max(0, LayoutTokens.hit - label.height)
        // Keep the touch extension biased away from the reply.
        let below = min(6, extra / 2)
        return CGRect(
            x: label.minX, y: label.minY - (extra - below),
            width: label.width, height: label.height + extra)
    }

    func path(in rect: CGRect) -> Path { Path(Self.target(for: rect)) }
}

extension EnvironmentValues {
    @Entry var aiProcessToggleLabelFrame: (CGRect) -> Void = { _ in }
    @Entry var aiRetainsCollapsingToolGroup = false
}

private struct AIProcessToggle: View {
    let expanded: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    @Environment(\.aiProcessToggleLabelFrame) private var reportFrame

    var body: some View {
        Button(action: action) {
            Label {
                Text("查看过程")
            } icon: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .default, value: expanded)
            }
            .font(.subheadline)
            .foregroundStyle(Color(uiColor: theme.secondary))
            .contentShape(.interaction, AIProcessToggleHitShape())
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(AIProcessToggleHitShape.rowSpace)) }, action: reportFrame)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("aiTurnProcess")
    }
}

/// One hosting cell is one presentation block. Navigation and previews remain SwiftUI.
struct AIMessageRowView: View {
    let row: AIMessageRow
    let presentation: AIMessagePresentation
    let conversationID: String
    let taskObject: AITaskObject?
    let preview: (AIReadingAttachment) -> Void
    let host: AIConversationHost
    let onHostAction: (AIConversationHostAction) -> Void
    let toggleProcessItem: AIProcessExpansionHandler
    @Environment(AIService.self) private var ai
    @Environment(\.theme) private var theme
    var body: some View {
        Group {
            switch row.content {
            case .header:
                if let taskObject { AITaskObjectHeader(object: taskObject) }
            case .user(let entry): AIUserMessage(entry: entry, preview: preview)
            case .queued(let input):
                AIUserMessage(input: input, preview: preview).opacity(0.6)
                    .accessibilityValue(input.mode == .steering ? "排队中，调整当前任务" : "排队中，完成后发送")
                    .accessibilityAction(named: "取消发送") { ai.cancelQueued(conversationID, inputID: input.id) }
                    .contextMenu { Button("取消发送", systemImage: "xmark") { ai.cancelQueued(conversationID, inputID: input.id) } }
            case .block(let block, let outcome, let expansion):
                AIProcessBlockView(
                    block: block, outcome: outcome, conversationID: conversationID,
                    expansion: expansion, toggle: toggleProcessItem, searchSummary: host.searchSummary)
            case .processToggle(let expanded, _):
                if let turn = row.turnID {
                    AIProcessToggle(expanded: expanded) { toggleProcessItem(.turn(turn)) }
                }
            case .waiting(let status):
                HStack(spacing: LayoutTokens.compact) {
                    if status == .compacting {
                        Image(systemName: "archivebox")
                        Text("整理上下文")
                        AIProcessLoading()
                    } else {
                        AIProcessLoading().accessibilityLabel("等待回复")
                    }
                }.font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary)).frame(minHeight: 32)
            case .generating: AIProcessLoading()
            case .confirmation(let confirmation):
                VStack(alignment: .leading, spacing: LayoutTokens.compact) {
                    Text("准备正文？").font(.headline)
                    Text(confirmation.reason).font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary))
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: LayoutTokens.compact) {
                            Spacer(minLength: 0)
                            confirmationActions(confirmation)
                        }
                        VStack(alignment: .trailing, spacing: LayoutTokens.compact) { confirmationActions(confirmation) }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }.padding(LayoutTokens.content)
                    .background(Color(uiColor: theme.surface), in: .rect(cornerRadius: LayoutTokens.inputRadius))
            case .image(let image): AIGeneratedImageView(owner: conversationID, attachment: image)
            case .webSources(let cited, let matches):
                Menu {
                    if !cited.isEmpty { Section("搜索回答引用") { webLinks(cited) } }
                    if !matches.isEmpty { Section("检索结果") { webLinks(matches) } }
                } label: {
                    Label("\(cited.count + matches.count) 个网页来源", systemImage: "globe").font(.subheadline).frame(
                        minHeight: LayoutTokens.hit)
                }.accessibilityIdentifier("aiWebSources")
            case .books(let refs):
                AIBookListCard(refs: refs, host: host, perform: onHostAction).id(refs)
            case .interactive(let block):
                AIInteractiveAnswer(block: block, session: presentation.session(for: row.id))
                    .environment(\.interactiveLinks, AIInteractiveLinks(host: host, returnToRow: { presentation.remember(row.id) }))
            case .result(let result, _):
                switch result.body {
                case .bookFilter(let suggestion, let summary):
                    AIBookFilterCard(suggestion: suggestion, configuration: summary, shelves: host.shelves) {
                        onHostAction(.openFilter(suggestion))
                    }
                    .accessibilityIdentifier("aiResult-\(result.id)")
                case .bookList(let books):
                    AIBookListCard(
                        owner: result.sessionID, books: books, readingAccess: host.readingAccess,
                        readingInputRevision: host.readingInputRevision,
                        openBook: { reference, title, entry in onHostAction(.openBook(reference: reference, title: title, entry: entry)) }
                    )
                    .accessibilityIdentifier("aiResult-\(result.id)")
                default:
                    AIResultCard(result: result)
                }
            case .noteSuggestions(let notes): AINoteSuggestionsCard(notes: notes, noteEditor: host.noteEditor)
            case .error(let text):
                Label(text, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(Color(uiColor: theme.destructive))
            case .actions(let answer, let outcome):
                HStack(spacing: LayoutTokens.compact) {
                    if !answer.isEmpty {
                        Button("复制回复", systemImage: "doc.on.doc") { UIPasteboard.general.string = answer }
                            .labelStyle(.iconOnly).frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit, alignment: .leading)
                            .accessibilityIdentifier("aiCopyReply")
                    }
                    if [.stopped, .interrupted].contains(outcome) {
                        Text(outcome == .stopped ? "已停止" : "回复已中断").font(.footnote)
                    }
                }.foregroundStyle(Color(uiColor: theme.secondary))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color(uiColor: theme.ink)).tint(Color(uiColor: theme.accent))
    }
    private func webLinks(_ sources: [AIWebSource]) -> some View {
        ForEach(sources) { source in
            if let url = URL(string: source.url), let host = url.host {
                Link(destination: url) {
                    Text(verbatim: source.title)
                    if host != source.title { Text(verbatim: host) }
                }
            }
        }
    }
    @ViewBuilder private func confirmationActions(_ confirmation: AIAgentConfirmation) -> some View {
        Button("暂不准备") { ai.answer(conversationID, confirmationID: confirmation.id, approved: false) }.buttonStyle(.bordered)
        Button("准备正文") { ai.answer(conversationID, confirmationID: confirmation.id, approved: true) }.buttonStyle(
            ThemedProminentButtonStyle())
    }
}

private extension View {
    @ViewBuilder func aiProcessHeaderGeometry(_ id: String) -> some View {
        #if DEBUG
            background(AIProcessHeaderGeometry(id: id))
        #else
            self
        #endif
    }
}

#if DEBUG
    // The transparent marker exposes the actual header bounds to local frame diagnostics.
    private struct AIProcessHeaderGeometry: UIViewRepresentable {
        let id: String
        func makeUIView(context: UIViewRepresentableContext<Self>) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityIdentifier = "aiHeaderGeometry-" + id
            return view
        }
        func updateUIView(_ view: UIView, context: UIViewRepresentableContext<Self>) {}
    }

#endif

extension AIMoonSnapshot.Status {
    init(_ activity: AIAgentStatus) {
        switch activity {
        case .waitingConfirmation: self = .waitingConfirmation
        case .waitingDataSharing: self = .waitingDataSharing
        case .completed: self = .completed
        case .failed, .limitReached, .interrupted: self = .failed
        case .idle, .running, .compacting, .stopped: self = .idle
        }
    }
}
