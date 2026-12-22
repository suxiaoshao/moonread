import MoonreadDesign
import SwiftUI

/// All presentations use the same original ordinal when sending selection events.
/// Row identity and display order are independent of that ordinal.
struct AIWidgetData {
    struct Column: Identifiable {
        let id: String
        let slot: Int
    }
    struct Row: Identifiable {
        let index: Int
        let cells: [Any]
        var id: String { (cells[0] as? NSNumber)?.stringValue ?? string(0) }
        func number(_ slot: Int) -> Double? { (cells[slot] as? NSNumber)?.doubleValue }
        func string(_ slot: Int) -> String {
            if let text = cells[slot] as? String { return text }
            return number(slot)?.formatted(.number.precision(.fractionLength(0...8))) ?? "—"
        }
    }
    let columns: [Column]
    let rows: [Row]
    let label: String
    let kind: String
    let unit: String
    let total: Double?
    let selected: Int
    init(_ node: AIWidgetNode) {
        label = node.label
        kind = node.string("kind")
        unit = node.unit
        total = (node.attributes["total"] as? NSNumber)?.doubleValue
        selected = Int(node.initial)
        let headers = node.attributes["columns"] as? [String] ?? ["事件", "详情"]
        columns = headers.enumerated().map { Column(id: $0.element, slot: $0.offset) }
        let data = node.attributes["rows"] as? [[Any]] ?? []
        rows = data.enumerated().compactMap { i, row in row.count == headers.count ? Row(index: i, cells: row) : nil }
    }
    var measures: [Column] { Array(columns.dropFirst()) }
    var current: Row? { rows.first { $0.index == selected } }
    var numericColumns: [Column] {
        columns.filter { col in
            rows.contains { $0.number(col.slot) != nil } && rows.allSatisfy { $0.cells[col.slot] is NSNull || $0.number(col.slot) != nil }
        }
    }
    func ordered(slot: Int?, descending: Bool) -> [Row] {
        guard let slot, numericColumns.contains(where: { $0.slot == slot }) else { return rows }
        return rows.sorted { a, b in
            let l = a.number(slot), r = b.number(slot)
            if l == r { return a.index < b.index }
            guard let l else { return false }
            guard let r else { return true }
            return descending ? l > r : l < r
        }
    }
    var validWhole: Bool {
        guard let total, total > 0, measures.count == 1, !rows.isEmpty else { return false }
        var sum = 0.0
        for r in rows {
            guard let x = r.number(1), x >= 0 else { return false }
            sum += x
        }
        return sum > 0 && abs(sum - total) <= total * 1e-8
    }
    var missing: Bool { rows.contains { row in measures.contains { row.cells[$0.slot] is NSNull } } }
}

struct AIWidgetTable: View {
    @Environment(\.theme) private var theme
    let data: AIWidgetData
    let select: (Int) -> Void
    @State private var sort: Int?
    @State private var descending = false
    private var ordered: [AIWidgetData.Row] { data.ordered(slot: sort, descending: descending) }
    private var orderMenu: some View {
        Menu {
            Button("原始顺序") { sort = nil }
            ForEach(data.numericColumns) { col in
                Button(col.id + " · " + String(localized: "从小到大")) {
                    sort = col.slot
                    descending = false
                }
                Button(col.id + " · " + String(localized: "从大到小")) {
                    sort = col.slot
                    descending = true
                }
            }
        } label: {
            if let col = data.numericColumns.first(where: { $0.slot == sort }) {
                Label(col.id + (descending ? " ↓" : " ↑"), systemImage: "arrow.up.arrow.down")
            } else {
                Label("排序", systemImage: "arrow.up.arrow.down")
            }
        }.fixedSize()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(data.label).font(.headline)
                Spacer()
                if !data.numericColumns.isEmpty { orderMenu }
            }
            if data.rows.isEmpty {
                Text("暂无数据").foregroundStyle(Color(uiColor: theme.secondary))
            } else {
                ViewThatFits(in: .horizontal) {
                    grid.fixedSize(horizontal: true, vertical: false)
                    compact
                }
                if data.missing { Text("— 表示未提供").font(.caption).foregroundStyle(Color(uiColor: theme.secondary)) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 2) {
            GridRow {
                ForEach(data.columns) { col in
                    if data.numericColumns.contains(where: { $0.id == col.id }) {
                        Button {
                            if sort == col.slot {
                                descending.toggle()
                            } else {
                                sort = col.slot
                                descending = false
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(col.id)
                                Image(systemName: sort == col.slot ? (descending ? "arrow.down" : "arrow.up") : "arrow.up.arrow.down").font(
                                    .caption2)
                            }
                        }.buttonStyle(.borderless).accessibilityLabel("按\(col.id)排序")
                    } else {
                        Text(col.id)
                    }
                }
            }.font(.callout.weight(.medium)).foregroundStyle(Color(uiColor: theme.secondary))
            ForEach(ordered) { row in
                GridRow {
                    ForEach(data.columns) { col in
                        Button {
                            select(row.index)
                        } label: {
                            HStack(spacing: 5) {
                                if col.slot == 0 {
                                    Image(systemName: row.index == data.selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(Color(uiColor: theme.accent)).accessibilityHidden(true)
                                }
                                Text(row.string(col.slot)).monospacedDigit()
                            }.frame(minHeight: 40).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(col.id + " " + row.string(col.slot))
                    }
                }.foregroundStyle(row.index == data.selected ? Color(uiColor: theme.accent) : Color(uiColor: theme.ink))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(row.index == data.selected ? .isSelected : [])
                    .accessibilityAction { select(row.index) }
            }
        }
    }
    private var compact: some View {
        VStack(spacing: 8) {
            ForEach(ordered) { row in
                Button {
                    select(row.index)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(data.columns) { col in
                            HStack(alignment: .firstTextBaseline) {
                                Text(col.id).foregroundStyle(Color(uiColor: theme.secondary))
                                Spacer(minLength: 10)
                                Text(row.string(col.slot)).monospacedDigit().multilineTextAlignment(.trailing)
                            }
                        }
                    }.padding(12).background(
                        row.index == data.selected ? Color(uiColor: theme.accent).opacity(0.14) : Color(uiColor: theme.surface),
                        in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityAddTraits(row.index == data.selected ? .isSelected : [])
            }
        }
    }
}

struct AIWidgetTimeline: View {
    @Environment(\.theme) private var theme
    let data: AIWidgetData
    let select: (Int) -> Void
    let node: AIWidgetNode
    let session: AIInteractiveSession
    let excerpts: [String: AIInteractiveBlock.Excerpt]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(data.label).font(.headline)
            if data.rows.isEmpty { Text("暂无事件").foregroundStyle(Color(uiColor: theme.secondary)) }
            ForEach(data.rows) { row in
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 5) {
                        Image(systemName: row.index == data.selected ? "circle.inset.filled" : "circle")
                            .font(.callout).foregroundStyle(Color(uiColor: theme.accent)).padding(.top, 5)
                        if row.index + 1 < data.rows.count {
                            Rectangle().fill(Color(uiColor: theme.accent).opacity(0.24)).frame(width: 1).frame(minHeight: 16)
                        }
                    }.accessibilityHidden(true)
                    DisclosureGroup(
                        isExpanded: Binding(
                            get: { session.expanded[node.key] == row.id },
                            set: { expanded in
                                session.expanded[node.key] = expanded ? row.id : nil
                                if expanded { select(row.index) }
                            })
                    ) {
                        Text(row.string(1)).foregroundStyle(Color(uiColor: theme.secondary)).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                        if let refs = node.attributes["refs"] as? [Any], refs.indices.contains(row.index),
                            let ref = refs[row.index] as? String
                        {
                            AIWidgetSource(ref: ref, excerpts: excerpts, session: session)
                        }
                    } label: {
                        Text(row.id).font(.body.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
