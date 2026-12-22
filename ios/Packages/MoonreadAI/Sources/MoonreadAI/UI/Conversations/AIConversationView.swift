import AISDKProvider
import AISDKProviderUtils
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

public struct AIConversationView: View {
    private struct Opening: Equatable {
        let conversationID: String
        let anchor: AIConversationAnchor?
    }

    public init(
        conversationID: String, placement: AIChatPlacement = .page, taskObject: AITaskObject? = nil,
        anchor: AIConversationAnchor? = nil, host: AIConversationHost
    ) {
        self.conversationID = conversationID
        self.placement = placement
        self.taskObject = taskObject
        self.anchor = anchor
        self.host = host
    }

    @Environment(AIService.self) private var ai
    @Environment(\.theme) private var theme
    @Environment(\.metadataCoverRenderer) private var renderCover
    public let conversationID: String
    public var placement: AIChatPlacement = .page
    public var taskObject: AITaskObject?
    public var anchor: AIConversationAnchor? = nil
    private let host: AIConversationHost
    @State private var positionedFor: Opening?
    @State private var highlightedTurn: String?
    @State private var attachmentPreview: AIReadingAttachment?
    @State private var pickingKind: AIReadingAttachment.Kind?
    @State private var listRequest = AIMessageListRequest()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var atBottom = true
    @State private var visible = false
    @FocusState private var inputFocused: Bool
    @State private var notice: AIActionNotice?
    @Environment(\.launchEnvironment) private var launchEnvironment
    @State private var feedbackPresenter = AIReplyFeedbackPresenter()
    private var background: UIColor { placement == .page ? theme.canvas : theme.surface }

    public var body: some View {
        let conversation = ai.conversation(conversationID)
        AIChatSurface(placement: placement, available: conversation != nil) {
            if let conversation { content(conversation) }
        }
        .toolbar(.hidden, for: .tabBar)
        .modifier(AIDataSharingPresentation(owner: conversationID))
        .sheet(item: $attachmentPreview) { AIReadingAttachmentPreview(attachment: $0, owner: conversationID) }
        .sheet(item: $pickingKind) {
            AIReadingObjectPicker(kind: $0, conversationID: conversationID)
        }
        .onAppear {
            visible = true
            ai.selectedID = conversationID
            ai.conversation(conversationID)?.beginMessagePresentation()
        }
        .onDisappear {
            visible = false
            ai.cancelHistoryRequest(conversationID)
            notice = nil
            ai.proposals.closeSession(conversationID)
        }
    }

    @ViewBuilder private func content(_ conversation: AIConversation) -> some View {
        let opening = Opening(conversationID: conversation.id, anchor: anchor)
        let rows = (taskObject == nil ? [] : [AIMessageRow(id: "task/header", turnID: nil, content: .header)]) + conversation.messageRows
        let indexed = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let canPage = visible && positionedFor == opening && conversation.loadingHistoryEdge == nil && notice == nil
        AIChatLayout(
            isEmpty: rows.isEmpty, queue: conversation.head.queue,
            cancelQueued: { ai.cancelQueued(conversation.id, inputID: $0) }
        ) { bottomInset in
            var list = AIMessageList(
                rows: rows.map(\.viewportRow), presentation: conversation.messagePresentation, background: background,
                bottomInset: bottomInset, request: listRequest, highlightedTurn: highlightedTurn,
                atBottom: $atBottom, dismissKeyboard: { inputFocused = false },
                toggleProcess: { [weak conversation] in conversation?.toggleProcessItem($0) },
                replyFeedback: { id in
                    guard let row = indexed[id],
                        let feedback = AIReplyFeedback(
                            row: row, conversation: conversation,
                            connections: ai.providers.connections,
                            recipient: host.replyFeedbackRecipient)
                    else { return nil }
                    return (
                        feedback.text, { feedbackPresenter.present(feedback, from: $0, theme: $1, launchEnvironment: launchEnvironment) }
                    )
                }
            ) { id, toggle in
                AnyView(
                    Group {
                        if let row = indexed[id] {
                            AIMessageRowView(
                                row: row, presentation: conversation.messagePresentation, conversationID: conversationID,
                                taskObject: taskObject,
                                preview: { attachmentPreview = $0 },
                                host: host, onHostAction: performHostAction, toggleProcessItem: toggle
                            )
                            .background(row.turnID == highlightedTurn && highlightedTurn != nil ? Color(uiColor: theme.search) : .clear)
                            .environment(ai).environment(\.theme, theme).environment(\.dynamicTypeSize, typeSize)
                            .environment(\.colorScheme, theme.scheme)
                            .environment(\.metadataCoverRenderer, renderCover)
                        }
                    })
            }
            list.history = AIMessageListHistory(
                earlierRow: canPage && conversation.hasEarlier ? rows.first(where: \.isHistoryMessage)?.id : nil,
                laterRow: canPage && conversation.hasLater ? rows.last(where: \.isHistoryMessage)?.id : nil,
                hasLater: conversation.hasLater,
                load: { edge in
                    Task {
                        guard visible, positionedFor == opening, notice == nil else { return }
                        await ai.loadHistory(conversation.id, toward: edge)
                    }
                })
            return list.id(conversationID)
                .underNavigationBar()
                .overlay(alignment: conversation.loadingHistoryEdge == .earlier ? .top : .bottom) {
                    if let edge = conversation.loadingHistoryEdge {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("正在读取对话")
                            .padding(.top, LayoutTokens.compact)
                            .padding(.bottom, edge == .later ? bottomInset + LayoutTokens.content : 0)
                            .allowsHitTesting(false)
                    }
                }
        } composer: {
            AIComposer(
                conversation: conversation, placement: placement, modelTarget: .conversation(conversation.id),
                pickingKind: $pickingKind, attachmentPreview: $attachmentPreview, inputFocused: $inputFocused,
                showLatest: atBottom ? nil : { await returnToLatest(conversation.id) },
                onSend: {
                    inputFocused = false
                    Task { await returnToLatest(conversation.id) }
                })
        }
        .task(id: opening) {
            guard positionedFor != opening else { return }
            highlightedTurn = nil
            if let saved = conversation.messagePresentation.returnAnchor {
                conversation.messagePresentation.returnAnchor = nil
                if indexed[saved.id] != nil {
                    positionedFor = opening
                    listRequest = .init(target: saved.offset.map { .returning(saved.id, $0) } ?? .bottom)
                    return
                }
            }
            guard let anchor else {
                await returnToLatest(conversationID)
                if !Task.isCancelled { positionedFor = opening }
                return
            }
            listRequest = .init(target: .preserve)
            let opened = await ai.showMessage(conversationID, around: anchor)
            guard !Task.isCancelled else { return }
            positionedFor = opening
            guard opened else { return }
            conversation.processExpansion[anchor.turn] = true
            if let row = conversation.messageRowID(for: anchor) { listRequest = .init(target: .row(row)) }
            highlightedTurn = anchor.turn
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { highlightedTurn = nil }
        }
        .navigationTitle(conversation.title).navigationBarTitleDisplayMode(.inline)
        .onReceive(MainActorNotifications.publisher(for: .aiActionFailed)) { notification in
            guard visible, let event = notification.object as? AIActionNotice, event.sessionID == conversationID else { return }
            notice = event
        }
        .alert("暂时无法完成", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("知道了", role: .cancel) { notice = nil }
        } message: {
            Text(notice?.message ?? "")
        }
        .task { await ai.providers.refreshCatalogsIfNeeded() }
    }

    private func returnToLatest(_ id: String) async {
        if await ai.showLatest(id), visible, !Task.isCancelled { listRequest = .init(target: .bottom) }
    }

    private func performHostAction(_ action: AIConversationHostAction) {
        if host.onAction(action) { inputFocused = false }
    }
}
