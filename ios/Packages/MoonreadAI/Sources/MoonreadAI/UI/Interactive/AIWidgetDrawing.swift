import MoonreadDesign
import SwiftUI

struct AIWidgetDrawing: View {
    let node: AIWidgetNode
    let session: AIInteractiveSession
    let excerpts: [String: AIInteractiveBlock.Excerpt]
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ScaledMetric(relativeTo: .footnote) private var labelSize: CGFloat = 13
    @Environment(\.aiMessageColumn) private var column
    @State private var nestedWidth: CGFloat?
    @State private var choices: [String] = []

    private var accent: Color { Color(uiColor: theme.accent) }
    private var ink: Color { Color(uiColor: theme.ink) }
    private var muted: Color { Color(uiColor: theme.secondary) }
    private var showLabels: Bool { session.expanded["labels:" + node.key] == nil }
    private var list: Binding<Bool> {
        .init(get: { session.expanded["list:" + node.key] != nil }, set: { session.expanded["list:" + node.key] = $0 ? "open" : nil })
    }

    var body: some View {
        let data = AIDrawing(node)
        let chosen = session.expanded["pick:" + node.key] ?? node.string("initial")
        let active = data.items.first { $0.id == chosen } ?? data.items.first
        let selected = active?.id ?? ""
        let width = nestedWidth ?? column?.width ?? 0
        let layout = AIDrawingLayout(data, width: max(width, 1), font: labelSize, labels: showLabels, selected: selected)
        let useList = voiceOver || typeSize > .xLarge || !layout.fits || width < 220
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(node.label).font(.headline)
                Spacer(minLength: 4)
                if !useList && data.marks.contains(where: { ($0.tag == "Link" || $0.tag == "Label") && !$0.pick.isEmpty }) {
                    Button(showLabels ? "隐藏标注" : "显示标注") {
                        session.expanded["labels:" + node.key] = showLabels ? "hidden" : nil
                    }.font(.footnote).frame(minHeight: LayoutTokens.hit)
                }
            }
            if !useList {
                surface(layout, selected: selected, related: data.related(to: selected))
                    .confirmationDialog(
                        "选择要查看的项目", isPresented: Binding(get: { !choices.isEmpty }, set: { if !$0 { choices = [] } }),
                        titleVisibility: .visible
                    ) {
                        ForEach(data.items.filter { choices.contains($0.id) }) { item in
                            Button(item.title) { select(item.id) }
                        }
                    }
            }
            if let active {
                VStack(alignment: .leading, spacing: 8) {
                    Text(active.title).font(.headline).foregroundStyle(accent)
                    let detail = active.mark.string("detail")
                    if !detail.isEmpty { Text(detail).fixedSize(horizontal: false, vertical: true) }
                    let key = active.mark.string("ref")
                    if !key.isEmpty { AIWidgetSource(ref: key, excerpts: excerpts, session: session) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if useList {
                rows(data, selected: selected)
            } else {
                DisclosureGroup(isExpanded: list) {
                    rows(data, selected: selected)
                } label: {
                    Text("全部项目（\(data.items.count)）").font(.callout)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { actual in
            // A nested card or grid can be narrower than its message. Only a live
            // view knows this width; never feed the detached sizer's bounds back.
            guard column?.measuring != true, actual > 0 else { return }
            let local = actual == column?.width ? nil : actual
            if nestedWidth != local { nestedWidth = local }
        }
    }
    private func rows(_ drawing: AIDrawing, selected: String) -> some View {
        ForEach(drawing.items) { item in
            Button {
                select(item.id)
            } label: {
                HStack {
                    Image(systemName: item.id == selected ? "checkmark.circle.fill" : "circle").foregroundStyle(accent)
                    Text(item.title).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }.frame(minHeight: LayoutTokens.hit).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(item.id == selected ? .isSelected : [])
        }
    }
    private func select(_ key: String) {
        if node.attributes["initial"] == nil { session.expanded["pick:" + node.key] = key }
        session.press(node.key, key)
    }

    private func color(_ name: String) -> Color {
        switch name {
        case "accent": accent
        case "soft": accent.opacity(0.15)
        case "muted": muted
        case "paper": Color(uiColor: theme.surface)
        case "ink": ink
        case "none": .clear
        default: muted.opacity(0.55)
        }
    }
    private func surface(_ layout: AIDrawingLayout, selected: String, related: Set<String>) -> some View {
        Canvas { context, _ in
            for stroke in layout.strokes {
                let main = stroke.key == selected && !selected.isEmpty
                let active = related.contains(stroke.key)
                let tone = main ? accent : active ? ink : color(stroke.mark.string("tone"))
                let fill = stroke.mark.string("fill")
                if !fill.isEmpty { context.fill(stroke.path, with: .color(color(fill))) }
                let style = StrokeStyle(
                    lineWidth: main ? 3.5 : active ? 2.25 : 1.5, lineCap: .round, lineJoin: .round,
                    dash: stroke.mark.number("dash") == 1 ? [5, 5] : [])
                context.stroke(stroke.path, with: .color(tone), style: style)
                if let arrow = stroke.arrow { context.stroke(arrow, with: .color(tone), lineWidth: 2) }
            }
            for word in layout.captions {
                let main = word.key == selected && !selected.isEmpty
                let active = related.contains(word.key)
                let color = main ? accent : active ? ink : word.tone.isEmpty ? muted : color(word.tone)
                let frame = word.frame
                let path = Path(roundedRect: frame, cornerRadius: 8)
                context.fill(path, with: .color(Color(uiColor: theme.surface)))
                if main {
                    context.fill(path, with: .color(accent.opacity(0.14)))
                    context.stroke(path, with: .color(accent), lineWidth: 1)
                }
                let text = Text(verbatim: word.text).font(.system(size: layout.font, weight: main || active ? .semibold : .medium))
                    .foregroundStyle(color)
                context.draw(text, at: CGPoint(x: frame.midX, y: frame.midY))
            }
            for dot in layout.dots {
                let main = dot.key == selected
                let active = related.contains(dot.key)
                let rect = dot.frame
                let shape = Path(roundedRect: rect, cornerRadius: rect.height / 2)
                if active || main {
                    context.fill(
                        Path(roundedRect: rect.insetBy(dx: -4, dy: -4), cornerRadius: rect.height / 2 + 4),
                        with: .color(accent.opacity(0.2)))
                }
                context.fill(shape, with: .color(main ? accent : Color(uiColor: theme.surface)))
                context.stroke(shape, with: .color(main || active ? accent : muted), lineWidth: active ? 2 : 1.25)
                let text = Text(verbatim: dot.text).font(.system(size: layout.font + 3, weight: .semibold))
                    .foregroundStyle(main ? Color(uiColor: theme.onAccent) : active ? accent : ink)
                context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
            }
        }.frame(height: layout.size.height)
            .background(Color(uiColor: theme.surface), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore).accessibilityLabel(node.label)
            .accessibilityIdentifier("aiDrawingSurface")
            .onAppear { session.graphAppeared() }
            .onTapGesture { point in
                let keys = layout.targets(at: point)
                if keys.count > 1 { choices = keys } else if let key = keys.first { select(key) }
            }
    }
}
