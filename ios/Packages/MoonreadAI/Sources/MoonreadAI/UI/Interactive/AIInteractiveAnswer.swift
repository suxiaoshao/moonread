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
            }
            if let root = session.element {
                Label("本地交互 · 操作不会发送给模型", systemImage: "hand.tap")
                    .font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                AIWidgetTree(node: root, local: session, excerpts: block.excerpts.merging(block.destinations) { first, _ in first })
                    .disabled(!session.error.isEmpty)
                if !session.editError.isEmpty {
                    Text(session.editError).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                }
            } else if session.error.isEmpty && (session.activated || block.live) {
                ProgressView("正在准备交互回答")
            } else if !block.interrupted && session.error.isEmpty {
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
    var kind = "Source"
    var body: some View {
        AIWidgetDestination(ref: ref, item: excerpts[ref], session: session, kind: kind).id(ref)
    }
}
private struct AIWidgetDestination: View {
    let ref: String
    let item: AIInteractiveBlock.Excerpt?
    let session: AIInteractiveSession
    let kind: String
    @Environment(\.interactiveLinks) private var links
    @State private var failed = false
    @State private var title: String?
    @State private var action: Action?
    private enum Action: Hashable { case book, locate }

    var body: some View {
        let revision = links?.host.readingInputRevision() ?? 0
        let target = item?.target
        let match = matches(target)
        VStack(alignment: .leading, spacing: 6) {
            if let item, match {
                if case .passage = target {
                    Text(item.text).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                }
                FlowLayout {
                    if case .passage = target {
                        Button("查看原文", systemImage: "text.book.closed") { session.excerpt = item }
                    }
                    if let title, links != nil {
                        Button {
                            action = .book
                        } label: {
                            Label(title, systemImage: "book")
                        }
                        .disabled(action != nil)
                        .accessibilityIdentifier("aiVerifiedBook")
                        if case .chapter(_, _, let chapter) = target {
                            Button {
                                action = .locate
                            } label: {
                                Label(chapter, systemImage: "list.bullet")
                            }
                            .disabled(action != nil || failed)
                            .accessibilityIdentifier("aiVerifiedChapter")
                        } else if case .passage = target {
                            Button("定位到原文", systemImage: "scope") { action = .locate }
                                .disabled(action != nil || failed)
                        }
                    }
                }.buttonStyle(.bordered)
                if failed { Text("来源已失效").font(.footnote).foregroundStyle(.secondary) }
            } else {
                Text("本次回答中没有对应的原文片段。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: revision) {
            guard let links, match, let target else { return }
            failed = false
            do {
                let entry = try await target.entry(links.host.readingAccess)
                try Task.checkCancellation()
                title = entry.title
            } catch is CancellationError {} catch {
                if !Task.isCancelled {
                    failed = true
                    title = nil
                }
            }
        }
        .onDisappear { action = nil }
        .task(id: action) { [action] in
            guard let action, let links, match, let target, let item else { return }
            defer { if !Task.isCancelled { self.action = nil } }
            do {
                let host = links.host
                switch action {
                case .locate:
                    let location = try await target.resolve(host.readingAccess, excerpt: item.text)
                    try Task.checkCancellation()
                    guard revision == host.readingInputRevision(),
                        host.onAction(.locate(location, remember: links.returnToRow))
                    else { throw AIToolError("stale_reference") }
                case .book:
                    let entry = try await target.entry(host.readingAccess)
                    try Task.checkCancellation()
                    guard revision == host.readingInputRevision(),
                        host.onAction(.openBook(reference: target.bookRef, title: entry.title, entry: entry))
                    else { throw AIToolError("stale_reference") }
                }
            } catch is CancellationError {} catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func matches(_ target: AIInteractiveReference?) -> Bool {
        switch (kind, target) {
        case ("Source", .passage), ("Chapter", .chapter), ("Book", .book): true
        default: false
        }
    }
}
