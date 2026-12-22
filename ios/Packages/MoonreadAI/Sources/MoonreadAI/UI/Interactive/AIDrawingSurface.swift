import MoonreadDesign
import SwiftUI

struct AIDrawingSurface: View {
    let layout: AIDrawingLayout
    let data: AIDrawing
    let selected: String
    var magnification: CGFloat?
    let select: (String) -> Void
    @State private var choices: [String] = []
    @Environment(\.theme) private var theme
    private var accent: Color { Color(uiColor: theme.accent) }
    private var ink: Color { Color(uiColor: theme.ink) }
    private var muted: Color { Color(uiColor: theme.secondary) }

    var body: some View {
        let related = data.related(to: selected)
        let scale = magnification ?? 1
        let active = layout.capsule(for: selected)
        Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)
            // Cut every capsule out of the line layer, including unrelated crossings.
            // An opaque background on the words alone would leave the wires touching the outlines.
            var holes = Path()
            for frame in layout.dots.map(\.frame) + layout.captions.map(\.frame) {
                holes.addPath(Capsule().path(in: frame.insetBy(dx: -1.5, dy: -1.5)))
            }
            var wires = context
            wires.clip(to: holes, options: .inverse)
            for stroke in layout.strokes {
                let fill = stroke.mark.string("fill")
                if !fill.isEmpty { wires.fill(stroke.path, with: .color(color(fill))) }
            }
            for emphasized in [false, true] {
                for stroke in layout.strokes {
                    let main = !selected.isEmpty && stroke.key == selected
                    let direct = main || related.contains(stroke.key)
                    guard direct == emphasized else { continue }
                    let tone = direct ? accent : color(stroke.mark.string("tone"))
                    let style = StrokeStyle(
                        lineWidth: main ? 2.6 : direct ? 2.1 : layout.sparse ? 1.65 : 1.35, lineCap: .round, lineJoin: .round,
                        dash: stroke.mark.number("dash") == 1 ? [5, 5] : [])
                    wires.stroke(stroke.path, with: .color(tone), style: style)
                    if let arrow = stroke.arrow { wires.stroke(arrow, with: .color(tone), lineWidth: 2) }
                }
            }
            for word in layout.captions {
                draw(
                    word.text, key: word.key, active: active == word.frame, in: word.frame, font: layout.captionFont, tone: word.tone,
                    context: &context)
            }
            for dot in layout.dots {
                draw(
                    dot.text, key: dot.key, active: active == dot.frame, in: dot.frame, font: layout.pointFont, tone: "", context: &context)
            }
        }
        .frame(width: magnification.map { layout.size.width * $0 }, height: layout.size.height * scale)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore).accessibilityLabel(Text(data.items.first { $0.id == selected }?.title ?? ""))
        .accessibilityIdentifier("aiDrawingSurface")
        .onTapGesture { point in
            let keys = layout.targets(at: CGPoint(x: point.x / scale, y: point.y / scale))
            if keys.count > 1 { choices = keys } else if let key = keys.first { select(key) }
        }
        .confirmationDialog(
            "选择要查看的项目", isPresented: Binding(get: { !choices.isEmpty }, set: { if !$0 { choices = [] } }),
            titleVisibility: .visible
        ) {
            ForEach(data.items.filter { choices.contains($0.id) }) { item in
                Button(item.title) { select(item.id) }
            }
        }
    }

    private func draw(
        _ title: String, key: String, active: Bool, in rect: CGRect, font: CGFloat, tone: String, context: inout GraphicsContext
    ) {
        let shape = Capsule().path(in: rect)
        if !key.isEmpty {
            context.fill(shape, with: .color(active ? accent : ink.opacity(0.035)))
            context.stroke(shape, with: .color(active ? accent : ink.opacity(0.22)), lineWidth: 1)
        }
        let text = Text(verbatim: title).font(.system(size: font, weight: active ? .semibold : .regular))
            .foregroundStyle(active ? Color(uiColor: theme.onAccent) : !key.isEmpty || tone.isEmpty ? ink : color(tone))
        context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
    }

    private func color(_ name: String) -> Color {
        switch name {
        case "accent": accent
        case "soft": accent.opacity(0.15)
        case "muted": muted
        case "paper": Color(uiColor: theme.surface)
        case "ink": ink
        case "none": .clear
        default: ink.opacity(0.58)
        }
    }
}

struct AIDrawingZoom: View {
    let layout: AIDrawingLayout
    let data: AIDrawing
    let selected: String
    let select: (String) -> Void
    @State private var scale: CGFloat = 1
    @State private var position = ScrollPosition(edge: .top)
    @State private var viewport = CGRect.zero

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    AIDrawingSurface(layout: layout, data: data, selected: selected, magnification: scale, select: select)
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGRect.self) {
                    $0.visibleRect
                } action: { _, rect in
                    viewport = rect
                }
                .simultaneousGesture(MagnifyGesture().onEnded { value in zoom(to: scale * value.magnification) })
            }
            HStack(spacing: 16) {
                Button("缩小", systemImage: "minus.magnifyingglass") { zoom(to: scale - 0.5) }
                    .disabled(scale <= 1)
                Button {
                    zoom(to: 1)
                } label: {
                    Text(scale, format: .percent.precision(.fractionLength(0))).monospacedDigit().fixedSize().frame(minWidth: 68)
                }.accessibilityLabel("复位").accessibilityValue(Text(scale, format: .percent.precision(.fractionLength(0))))
                    .accessibilityIdentifier("aiDrawingReset")
                Button("放大", systemImage: "plus.magnifyingglass") { zoom(to: scale + 0.5) }
                    .disabled(scale >= 4).accessibilityIdentifier("aiDrawingZoomIn")
            }.labelStyle(.iconOnly).buttonStyle(DrawingToolStyle())
        }
    }

    private func zoom(to requested: CGFloat) {
        let next = min(4, max(1, requested))
        guard next != scale else { return }
        let center = layout.center(of: selected)
        func offset(_ length: CGFloat, _ visible: CGFloat, _ current: CGFloat, _ target: CGFloat) -> CGFloat {
            let focus = scale == 1 ? target : (current - max(0, visible - length * scale) / 2) / scale
            return min(max(0, length * next - visible), max(0, focus * next - visible / 2))
        }
        let x = offset(layout.size.width, viewport.width, viewport.midX, center.x)
        let y = offset(layout.size.height, viewport.height, viewport.midY, center.y)
        scale = next
        position.scrollTo(x: x, y: y)
    }
}
