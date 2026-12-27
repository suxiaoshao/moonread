import MoonreadDesign
import SwiftUI

struct AIInteractiveAnswer: View {
    let block: AIInteractiveBlock
    @Bindable var session: AIInteractiveSession
    @Environment(\.theme) private var theme

    private func displayed(_ root: AIWidgetNode) -> AIWidgetNode {
        guard var books = block.books, !books.identities.isEmpty else { return root }
        return root.uniqueBooks(&books)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LayoutTokens.compact) {
            if !session.error.isEmpty {
                Text(session.error).foregroundStyle(Color(uiColor: theme.secondary))
            }
            if let root = session.element {
                Label("本地交互 · 操作不会发送给模型", systemImage: "hand.tap")
                    .font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                AIWidgetTree(
                    node: displayed(root), local: session, excerpts: block.excerpts.merging(block.destinations) { first, _ in first }
                )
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
    var compact = false
    var forward: (@MainActor (AIConversationHostAction) -> Bool)?
    var body: some View {
        AIWidgetDestination(ref: ref, item: excerpts[ref], session: session, kind: kind, compact: compact, forward: forward).id(ref)
    }
}
private struct AIWidgetDestination: View {
    let ref: String
    let item: AIInteractiveBlock.Excerpt?
    let session: AIInteractiveSession
    let kind: String
    let compact: Bool
    let forward: (@MainActor (AIConversationHostAction) -> Bool)?
    @Environment(\.theme) private var theme
    @State private var checking = false
    @State private var deferred: Action?
    @Environment(\.interactiveLinks) private var links
    @State private var failed = false
    @State private var action: Action?
    enum Action: Hashable { case book, locate }

    var body: some View {
        let revision = links?.host.readingInputRevision() ?? 0
        let target = item?.target
        let match = matches(target)
        VStack(alignment: .leading, spacing: 6) {
            if let item, match {
                if compact, case .passage = target {
                    Button("查证", systemImage: "book") { checking = true }
                        .font(.subheadline.weight(.medium)).fixedSize()
                        .frame(minHeight: LayoutTokens.hit)
                        .accessibilityIdentifier("aiDrawingSource")
                        .sheet(
                            isPresented: $checking,
                            onDismiss: {
                                action = deferred
                                deferred = nil
                            }
                        ) {
                            AISourceExcerptSheet(id: item.id, title: String(localized: "原文片段")) { item.text }
                                .safeAreaInset(edge: .bottom) { destinations(item).padding(.horizontal) }
                                .themeScope(theme)
                        }
                } else {
                    if case .passage = target {
                        Text(item.text).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    }
                    destinations(item)
                }
                if failed { Text("来源已失效").font(.footnote).foregroundStyle(.secondary) }
            } else {
                Text("本次回答中没有对应的原文片段。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onDisappear { action = nil }
        .task(id: action) { [action] in
            guard let action, let links, match, let target, let item else { return }
            defer { if !Task.isCancelled { self.action = nil } }
            do {
                let host = links.host
                let perform = forward ?? host.onAction
                switch action {
                case .locate:
                    let location = try await target.resolve(host.readingAccess, excerpt: item.text)
                    try Task.checkCancellation()
                    guard revision == host.readingInputRevision(),
                        perform(.locate(location, remember: links.returnToRow))
                    else { throw AIToolError("stale_reference") }
                case .book:
                    let entry = try await target.entry(host.readingAccess)
                    try Task.checkCancellation()
                    guard revision == host.readingInputRevision(),
                        perform(.openBook(reference: target.bookRef, title: entry.title, entry: entry))
                    else { throw AIToolError("stale_reference") }
                }
            } catch is CancellationError {} catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func request(_ next: Action) {
        if checking {
            deferred = next
            checking = false
        } else {
            action = next
        }
    }

    private func destinations(_ item: AIInteractiveBlock.Excerpt) -> some View {
        AIReferenceActions(
            item: item, links: links, showExcerpt: !compact, busy: action != nil, failed: $failed,
            preview: { session.excerpt = item }, request: request)
    }

    private func matches(_ target: AIInteractiveReference?) -> Bool {
        switch (kind, target) {
        case ("Source", .passage), ("Chapter", .chapter): true
        default: false
        }
    }
}

// Resolve the source in the layer that shows the actions. A full-screen viewer
// can suspend the presenting row before its asynchronous lookup finishes.
private struct AIReferenceActions: View {
    let item: AIInteractiveBlock.Excerpt
    let links: AIInteractiveLinks?
    let showExcerpt: Bool
    let busy: Bool
    @Binding var failed: Bool
    let preview: () -> Void
    let request: (AIWidgetDestination.Action) -> Void
    @State private var title: String?

    var body: some View {
        let target = item.target
        return FlowLayout {
            if showExcerpt, case .passage = target {
                Button("查看原文", systemImage: "text.book.closed") { preview() }
            }
            if let title, links != nil {
                Button {
                    request(.book)
                } label: {
                    Label(title, systemImage: "book")
                }
                .disabled(busy)
                .accessibilityIdentifier("aiVerifiedBook")
                if case .chapter(_, _, let chapter) = target {
                    Button {
                        request(.locate)
                    } label: {
                        Label(chapter, systemImage: "list.bullet")
                    }
                    .disabled(busy || failed)
                    .accessibilityIdentifier("aiVerifiedChapter")
                } else if case .passage = target {
                    Button("定位到原文", systemImage: "scope") { request(.locate) }
                        .disabled(busy || failed)
                }
            }
            if links != nil && title == nil {
                if failed && !showExcerpt { Text("来源已失效").font(.footnote).foregroundStyle(.secondary) } else if !failed { ProgressView() }
            }
        }
        .buttonStyle(.bordered)
        .task(id: links?.host.readingInputRevision()) {
            guard let links, let target else { return }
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
    }
}
