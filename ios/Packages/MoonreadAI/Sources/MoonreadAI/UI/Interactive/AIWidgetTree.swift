import MoonreadDesign
import SwiftUI

struct AIWidgetTree: View {
    @Environment(\.theme) private var theme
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
    var body: some View {
        switch node.tag {
        case "Action":
            Button(node.label) { local.press(node.key, "") }.controlSize(.large).buttonStyle(.bordered).tint(Color(uiColor: theme.accent))
        case "Source":
            AIWidgetSource(ref: node.string("ref"), excerpts: excerpts, session: local)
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
        case "Card":
            VStack(alignment: .leading, spacing: 12) {
                if !node.string("title").isEmpty {
                    Text(node.string("title")).font(.callout).foregroundStyle(Color(uiColor: theme.secondary))
                }
                children
            }.frame(maxWidth: .infinity, alignment: .leading).padding(17)
                .background(Color(uiColor: theme.accent).opacity(0.09), in: RoundedRectangle(cornerRadius: 17))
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
}
