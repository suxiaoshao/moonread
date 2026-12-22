import MoonreadDesign
import SwiftUI

extension AIInteractiveSession {
    func drawingSelection(for node: AIWidgetNode) -> String {
        node.attributes["initial"] as? String ?? expanded["pick:" + node.key] ?? ""
    }

    func selectDrawing(_ node: AIWidgetNode, key: String) {
        // Bound drawings follow the accepted reducer state, including resets from other controls.
        if node.attributes["initial"] == nil { expanded["pick:" + node.key] = key }
        press(node.key, key)
    }
}

struct AIWidgetDrawing: View {
    let node: AIWidgetNode
    let session: AIInteractiveSession
    let excerpts: [String: AIInteractiveBlock.Excerpt]
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.interactiveLinks) private var links
    @ScaledMetric(relativeTo: .footnote) private var labelSize: CGFloat = 13
    @Environment(\.aiMessageColumn) private var column
    @State private var nestedWidth: CGFloat?
    @State private var enlarged = false
    @State private var pending: (action: AIConversationHostAction, revision: UInt64)?
    @State private var failed = false

    private var accent: Color { Color(uiColor: theme.accent) }
    private var showLabels: Bool { session.expanded["labels:" + node.key] == nil }

    var body: some View {
        let data = AIDrawing(node)
        let selection = session.drawingSelection(for: node)
        let active = data.items.first { $0.id == selection } ?? data.items.first
        let selected = active?.id ?? ""
        let width = nestedWidth ?? column?.width ?? 0
        let layout = AIDrawingLayout(data, width: max(width, 1), font: labelSize, labels: showLabels, selected: selected)
        let useList = voiceOver || typeSize > .xLarge || !layout.fits || width < 220
        VStack(alignment: .leading, spacing: 8) {
            if useList {
                Text(node.label).font(.headline)
            } else {
                AIDrawingHeader(title: node.label, tools: tools(data, selected: selected)) { enlarged = true }
                AIDrawingSurface(layout: layout, data: data, selected: selected, select: select)
                    .onAppear { session.graphAppeared() }
            }
            if let active { details(active) }
            if useList { AIDrawingRows(items: data.items, selected: selected, select: select) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { actual in
            // Only a live view knows the width of a nested card or grid.
            guard column?.measuring != true, actual > 0 else { return }
            let local = actual == column?.width ? nil : actual
            if nestedWidth != local { nestedWidth = local }
        }
        .fullScreenCover(
            isPresented: $enlarged,
            onDismiss: {
                if let pending {
                    self.pending = nil
                    failed = links?.host.readingInputRevision() != pending.revision || links?.host.onAction(pending.action) != true
                }
            }
        ) {
            NavigationStack {
                GeometryReader { proxy in
                    let available = max(1, proxy.size.width - 2 * LayoutTokens.content)
                    let large = AIDrawingLayout(data, width: available, font: labelSize, labels: showLabels, selected: selected)
                    VStack(spacing: 0) {
                        if large.fits && !voiceOver && typeSize <= .xLarge && available >= 220 {
                            AIDrawingZoom(layout: large, data: data, selected: selected, select: select)
                        } else {
                            ScrollView { AIDrawingRows(items: data.items, selected: selected, select: select).padding() }
                        }
                        if let active {
                            Divider()
                            ScrollView { details(active, inViewer: true).padding() }
                                .scrollBounceBehavior(.basedOnSize)
                                .frame(maxHeight: min(180, proxy.size.height / 3))
                        }
                    }
                }
                .themedPage()
                .navigationTitle(node.label).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SystemToolbarButton("关闭", role: .close) { enlarged = false }
                            .accessibilityIdentifier("aiDrawingClose")
                    }
                    ToolbarItem(placement: .primaryAction) { tools(data, selected: selected) }
                }
            }
            .environment(\.interactiveLinks, links)
            .themeScope(theme)
        }
    }

    private func tools(_ data: AIDrawing, selected: String) -> AIDrawingTools {
        AIDrawingTools(
            data: data, selected: selected, showsLabels: showLabels,
            toggle: { session.expanded["labels:" + node.key] = showLabels ? "hidden" : nil }, select: select)
    }

    private func details(_ active: AIDrawing.Item, inViewer: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(active.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                let ref = active.mark.string("ref")
                if !ref.isEmpty {
                    AIWidgetSource(ref: ref, excerpts: excerpts, session: session, compact: true, forward: inViewer ? leaveViewer : nil)
                }
            }.frame(minHeight: LayoutTokens.hit)
            let detail = active.mark.string("detail")
            if !detail.isEmpty { Text(detail).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
            if failed { Text("来源已失效").font(.footnote).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Capsule().fill(accent).frame(width: 3).padding(.vertical, 4) }
    }

    private func leaveViewer(_ action: AIConversationHostAction) -> Bool {
        // The host must be visible again before it can open a reading destination.
        guard let links else { return false }
        pending = (action, links.host.readingInputRevision())
        enlarged = false
        return true
    }

    private func select(_ key: String) {
        failed = false
        session.selectDrawing(node, key: key)
    }
}

private struct AIDrawingHeader: View {
    let title: String
    let tools: AIDrawingTools
    let enlarge: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            tools
            Button("放大查看", systemImage: "arrow.up.right.and.arrow.down.left", action: enlarge)
                .accessibilityIdentifier("aiDrawingEnlarge")
        }
        .labelStyle(.iconOnly).buttonStyle(DrawingToolStyle()).tint(Color(uiColor: theme.secondary))
    }
}

struct DrawingToolStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit)
            .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.5 : 1)
    }
}

private struct AIDrawingTools: View {
    let data: AIDrawing
    let selected: String
    let showsLabels: Bool
    let toggle: () -> Void
    let select: (String) -> Void
    @State private var showingList = false
    @Environment(\.theme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { actions }.fixedSize()
            Menu("更多", systemImage: "ellipsis") { actions }
        }
        .sheet(isPresented: $showingList) {
            NavigationStack {
                List {
                    AIDrawingRows(items: data.items, selected: selected) { key in
                        showingList = false
                        select(key)
                    }
                }
                .themedPage()
                .navigationTitle("全部项目（\(data.items.count)）").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        SystemToolbarButton("关闭", role: .close) { showingList = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .themeScope(theme)
        }
    }

    private var actions: some View {
        Group {
            if data.marks.contains(where: { ($0.tag == "Link" || $0.tag == "Label") && !$0.pick.isEmpty && !$0.string("text").isEmpty }) {
                Button(showsLabels ? "隐藏标注" : "显示标注", systemImage: showsLabels ? "tag" : "tag.slash", action: toggle)
                    .accessibilityIdentifier("aiDrawingLabels")
            }
            Button("全部项目（\(data.items.count)）", systemImage: "list.bullet") { showingList = true }
                .accessibilityIdentifier("aiDrawingList")
        }
    }
}

private struct AIDrawingRows: View {
    let items: [AIDrawing.Item]
    let selected: String
    let select: (String) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        ForEach(items) { item in
            Button {
                select(item.id)
            } label: {
                HStack {
                    Image(systemName: item.id == selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(Color(uiColor: theme.accent)).accessibilityHidden(true)
                    Text(item.title).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }.frame(minHeight: LayoutTokens.hit).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(item.id == selected ? .isSelected : [])
        }
    }
}
