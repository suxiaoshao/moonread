import MoonreadDesign
import SwiftUI

struct AIWidgetTree: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.interactiveLinks) private var links
    let node: AIWidgetNode
    let local: AIInteractiveSession
    let excerpts: [String: AIInteractiveBlock.Excerpt]
    var value: Double { node.initial }
    var selected: Binding<Bool> { Binding(get: { value > 0 }, set: { local.move(node.key, $0 ? 1 : 0) }) }
    var amount: Binding<Double> { Binding(get: { value }, set: { local.move(node.key, $0) }) }
    var children: some View {
        ForEach(node.children) { child in
            AIWidgetTree(node: child, local: local, excerpts: excerpts)
        }
    }
    #if DEBUG
        @Environment(\.isEnabled) private var enabled
        @Environment(\.aiMessageColumn) private var column

        // A measured root may contain only prose. Wait for a real, enabled control with a target.
        private var actionable: Bool {
            guard enabled, column?.measuring != true, !node.key.isEmpty else { return false }
            switch node.tag {
            case "Drawing": return !AIDrawing(node).items.isEmpty
            case "Table", "Chart", "Timeline": return !AIWidgetData(node).rows.isEmpty
            case "Action", "Entry", "Graph", "Flashcard", "Card", "Choice", "Slider", "Toggle", "Reveal": return true
            default: return false
            }
        }
    #endif

    @ViewBuilder var body: some View {
        #if DEBUG
            content.onChange(of: actionable, initial: true) { _, ready in
                if ready { local.controlAppeared() }
            }
        #else
            content
        #endif
    }

    @ViewBuilder private var content: some View {
        switch node.tag {
        case "Action":
            Button(node.label) { local.press(node.key, "") }.controlSize(.large).buttonStyle(.bordered).tint(Color(uiColor: theme.accent))
        case "Book":
            let ref = node.string("ref")
            if let links, case .book(let verified) = excerpts[ref]?.target, verified == ref {
                AIBookListCard(refs: [ref], host: links.host, perform: { _ = links.host.onAction($0) }).id(ref)
            } else {
                Text("来源已失效").font(.footnote).foregroundStyle(.secondary)
            }
        case "Source", "Chapter":
            AIWidgetSource(ref: node.string("ref"), excerpts: excerpts, session: local, kind: node.tag)
        case "Entry":
            let binding = Binding(
                get: { local.drafts[node.key] ?? "" },
                set: { value in
                    local.drafts[node.key] = String(decoding: value.utf8.prefix(320), as: UTF8.self)
                })
            HStack(spacing: 10) {
                TextField(node.string("text"), text: binding).textFieldStyle(.roundedBorder).controlSize(.large)
                    .onSubmit { if !binding.wrappedValue.isEmpty { local.press(node.key, binding.wrappedValue) } }
                Button(node.label) { local.press(node.key, binding.wrappedValue) }.controlSize(.large).buttonStyle(.borderedProminent)
                    .disabled(binding.wrappedValue.isEmpty)
            }
        case "VStack":
            VStack(alignment: .leading, spacing: 13) { children }.frame(maxWidth: .infinity, alignment: .leading)
        case "Row":
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { children }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) { children }
            }
        case "Section":
            VStack(alignment: .leading, spacing: 12) {
                Text(node.string("title")).font(.headline)
                children
            }.padding(.top, 5)
        case "Grid":
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { children }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 136), spacing: 10, alignment: .topLeading)], alignment: .leading, spacing: 10
                ) {
                    children
                }
            }
        case "Flow":
            FlowLayout { children }
        case "Stack":
            ZStack(alignment: stackAlignment) {
                ForEach(node.children) { child in
                    AIWidgetTree(node: child, local: local, excerpts: excerpts)
                        .allowsHitTesting(child.id == node.children.first?.id)
                }
            }
        case "Badge":
            Text(node.string("text")).font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9).padding(.vertical, 5).foregroundStyle(Color(uiColor: theme.accent))
                .background(Color(uiColor: theme.accentSurface), in: Capsule())
        case "Icon":
            Image(systemName: symbol).foregroundStyle(Color(uiColor: theme.accent))
                .accessibilityLabel(node.label).accessibilityHidden(node.label.isEmpty)
        case "Divider":
            ThemedDivider()
        case "Drawing": AIWidgetDrawing(node: node, session: local, excerpts: excerpts)
        case "Graph":
            if let graph = AIWidgetGraph.Network(node) {
                AIWidgetGraph(node: node, graph: graph, session: local, excerpts: excerpts)
            }
        case "Flashcard":
            AIWidgetFlashcard(node: node, session: local)
        case "Card":
            if node.key.isEmpty {
                card
            } else {
                Button {
                    local.press(node.key, "")
                } label: {
                    card
                }
                .buttonStyle(.plain).accessibilityAddTraits(node.number("selected") == 1 ? .isSelected : [])
            }
        case "Headline":
            Text(node.string("text")).font(.system(size: 21, weight: .semibold, design: .serif)).foregroundStyle(
                Color(uiColor: theme.accent)
            ).fixedSize(
                horizontal: false, vertical: true)
        case "Text": Text(node.string("text")).fixedSize(horizontal: false, vertical: true)
        case "Caption":
            Text(node.string("text")).font(.callout).foregroundStyle(Color(uiColor: theme.secondary)).fixedSize(
                horizontal: false, vertical: true)
        case "Metric":
            VStack(alignment: .leading, spacing: 6) {
                Text(node.label).font(.callout).foregroundStyle(Color(uiColor: theme.secondary))
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(node.display("value")).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                    if node.hasNumber("value") { Text(node.unit).font(.body) }
                }.foregroundStyle(Color(uiColor: theme.accent))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(
                Color(uiColor: theme.surface).opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
        case "Bar":
            AIWidgetGoal(node: node)
        case "Chart":
            AIWidgetChart(data: AIWidgetData(node)) { local.move(node.key, Double($0)) }
        case "Table":
            AIWidgetTable(data: AIWidgetData(node)) { local.move(node.key, Double($0)) }
        case "Timeline":
            AIWidgetTimeline(
                data: AIWidgetData(node), select: { local.move(node.key, Double($0)) }, node: node, session: local, excerpts: excerpts)
        case "Slider":
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(node.label)
                    Spacer()
                    Text("\(Int(value)) \(node.unit)").monospacedDigit().foregroundStyle(Color(uiColor: theme.accent)).bold()
                }
                Slider(value: amount, in: node.number("min")...node.number("max"), step: 1).accessibilityLabel(node.label)
            }
        case "Choice":
            VStack(alignment: .leading, spacing: 8) {
                Text(node.label).foregroundStyle(Color(uiColor: theme.secondary)).font(.callout)
                Picker(node.label, selection: amount) { ForEach(node.choices, id: \.self) { v in Text("\(Int(v))").tag(v) } }.labelsHidden()
                    .pickerStyle(.segmented)
            }
        case "Toggle":
            Toggle(isOn: selected) { Text(node.label).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).tint(
                Color(uiColor: theme.accent))
        case "Reveal":
            DisclosureGroup(isExpanded: selected) {
                Text(node.string("text")).font(.title3).foregroundStyle(Color(uiColor: theme.accent)).frame(
                    maxWidth: .infinity, alignment: .leading
                ).padding(
                    .top, 10)
            } label: {
                Text(node.label).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(15).background(Color(uiColor: theme.surface), in: RoundedRectangle(cornerRadius: 14))
        default: EmptyView()
        }
    }

    private var stackAlignment: Alignment {
        switch node.string("align") {
        case "center": .center
        case "bottomLeading": .bottomLeading
        case "topLeading": .topLeading
        case "bottomTrailing": .bottomTrailing
        default: .topTrailing
        }
    }

    private var symbol: String {
        switch node.string("name") {
        case "person": "person.fill"
        case "people": "person.2.fill"
        case "book": "book.fill"
        case "clock": "clock"
        case "star": "star.fill"
        case "check": "checkmark.circle.fill"
        case "link": "link"
        case "flag": "flag.fill"
        case "pin": "mappin"
        case "quote": "quote.opening"
        default: "questionmark.circle"
        }
    }

    private var card: some View {
        let chosen = node.number("selected") == 1
        return VStack(alignment: .leading, spacing: 10) {
            if !node.string("title").isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(node.string("title")).font(.callout.weight(.semibold)).multilineTextAlignment(.leading)
                    if chosen {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(uiColor: theme.accent)).accessibilityHidden(true)
                    }
                }
            }
            children
        }.frame(maxWidth: .infinity, minHeight: LayoutTokens.hit, alignment: .leading).padding(12)
            .background(Color(uiColor: theme.accent).opacity(chosen ? 0.15 : 0.07), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(chosen ? Color(uiColor: theme.accent) : Color.clear))
            .contentShape(Rectangle())
    }
}
