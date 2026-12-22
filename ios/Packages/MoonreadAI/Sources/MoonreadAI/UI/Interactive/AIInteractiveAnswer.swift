import MoonreadDesign
import SwiftUI

struct AIInteractiveAnswer: View {
    let block: AIInteractiveBlock
    @Bindable var session: AIInteractiveSession
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: LayoutTokens.compact) {
            if !session.error.isEmpty {
                Text(session.error).foregroundStyle(Color(uiColor: theme.secondary))
            } else if let root = session.element {
                Label("本地交互 · 操作不会发送给模型", systemImage: "hand.tap")
                    .font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                AIWidgetTree(node: root, local: session, excerpts: block.excerpts)
                if !session.editError.isEmpty {
                    Text(session.editError).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                }
            } else if session.activated || block.live {
                ProgressView("正在准备交互回答")
            } else if !block.interrupted {
                Button("打开交互") { session.receive(block, open: true) }.buttonStyle(.bordered)
            }
        }
        .tint(Color(uiColor: theme.accent))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: block, initial: true) { _, next in session.receive(next) }
        .sheet(item: $session.excerpt) { item in
            AISourceExcerptSheet(id: item.id, title: String(localized: "原文片段")) { item.text }
                .themeScope(theme)
        }
    }
}

struct AIWidgetSource: View {
    let ref: String
    let excerpts: [String: AIInteractiveBlock.Excerpt]
    let session: AIInteractiveSession
    var body: some View {
        if let item = excerpts[ref] {
            Button("查看原文", systemImage: "text.book.closed") { session.excerpt = item }.buttonStyle(.bordered)
        } else {
            Text("本次回答中没有对应的原文片段。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
