import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

struct ReaderAnnotationDetails: View {
    let ids: [String]
    let session: ReaderSession
    let tools: ReaderToolsModel
    let close: () -> Void
    let onMeasure: (ReaderAnnotationPanelSize) -> Void

    @Environment(\.theme) private var theme
    @State private var deleting = false

    // Leave room for the floating sheet's scale without shrinking the hit target.
    private let actionHeight: CGFloat = 48

    var body: some View {
        let window = session.annotationWindow
        let marks = ids.compactMap { id in window?.marks.first { $0.id == id } }
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { viewport in
                    let viewportHeight = viewport.size.height
                    ScrollView {
                        Group {
                            if let window, !marks.isEmpty {
                                VStack(alignment: .leading, spacing: LayoutTokens.content) {
                                    ForEach(marks, id: \.id) { mark in
                                        if mark.id != marks.first?.id { Divider() }
                                        entry(mark, candidates: window.candidates, isLast: marks.count == 1)
                                    }
                                }
                            } else {
                                ContentUnavailableView("暂无标注与批注", systemImage: "note.text")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .top], LayoutTokens.page)
                        .padding(.bottom, 4)
                        .onGeometryChange(for: ReaderAnnotationPanelSize.self) { content in
                            .init(content: content.size.height, viewport: viewportHeight)
                        } action: {
                            onMeasure($0)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                if tools.deletedIDs != nil {
                    ReaderUndoAction(session: session, tools: tools)
                        .background(Color(uiColor: theme.surface))
                }
            }
            .navigationTitle(title(for: marks))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    SystemToolbarButton("关闭", role: .close, action: close)
                }
            }
            .alert("阅读遇到问题", isPresented: Binding(get: { tools.error != nil }, set: { if !$0 { tools.error = nil } })) {
                Button("知道了", role: .cancel) { tools.error = nil }
            } message: {
                Text(tools.error ?? "")
            }
        }
    }

    private func title(for marks: [ReaderMark]) -> Text {
        if marks.count > 1 { return Text("此处的标注与批注（\(marks.count)）") }
        if marks.first?.note.isEmpty == true { return Text("标注") }
        return Text("批注")
    }

    private func entry(_ mark: ReaderMark, candidates: NoteCandidates, isLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: mark.excerpt)
                .font(.subheadline)
                .foregroundStyle(Color(uiColor: theme.secondary))
                .padding(.leading, LayoutTokens.control)
                .background(alignment: .leading) {
                    Rectangle().fill(Color(uiColor: theme.annotation)).frame(width: 3)
                }
            if !mark.note.isEmpty {
                Text(verbatim: mark.note).font(.body).padding(.top, LayoutTokens.control)
            }
            HStack {
                Button {
                    do { try session.openAnnotation(mark, shown: candidates) } catch { tools.error = ReaderMessages.error(error) }
                } label: {
                    Text(mark.note.isEmpty ? "写批注" : "编辑批注")
                        .frame(minWidth: actionHeight, minHeight: actionHeight).contentShape(.rect)
                }
                .foregroundStyle(Color(uiColor: theme.accent))
                Spacer(minLength: LayoutTokens.control)
                Button(role: .destructive) {
                    deleting = true
                    Task {
                        if await tools.delete([mark.id], expected: candidates) {
                            if isLast { close() }
                            session.notesChanged()
                        }
                        deleting = false
                    }
                } label: {
                    Label(mark.note.isEmpty ? "删除标注" : "删除批注", systemImage: "trash")
                        .frame(minWidth: actionHeight, minHeight: actionHeight).contentShape(.rect)
                }
                .foregroundStyle(Color(uiColor: theme.destructive))
            }
            .disabled(deleting)
        }
        .accessibilityElement(children: .contain)
    }
}

struct ReaderAnnotationPanelSize: Equatable, Sendable {
    let content: CGFloat
    let viewport: CGFloat

    func fittingHeight(in panel: CGFloat, bottomInset: CGFloat) -> CGFloat {
        ceil(content + max(0, panel - viewport - bottomInset))
    }
}
