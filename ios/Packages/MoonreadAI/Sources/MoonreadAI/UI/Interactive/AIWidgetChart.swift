import Charts
import MoonreadDesign
import SwiftUI

extension AIWidgetNode {
    func hasNumber(_ prop: String) -> Bool {
        guard let value = attributes[prop] as? NSNumber else { return false }
        return value.doubleValue.isFinite
    }
    func display(_ prop: String) -> String {
        guard hasNumber(prop) else { return String(localized: "暂无数据") }
        return number(prop).formatted(.number.precision(.fractionLength(0...2)))
    }
}

struct AIWidgetGoal: View {
    @Environment(\.theme) private var theme
    let node: AIWidgetNode
    var body: some View {
        let value = node.number("value")
        let target = node.number("max")
        let valid = node.hasNumber("value") && target > 0 && value >= 0
        let label = node.label
        let valueText = node.hasNumber("value") ? node.display("value") + " " + node.unit : String(localized: "暂无数据")
        let extra =
            value > target && valid
            ? " · " + String(localized: "超出") + " " + (value - target).formatted(.number.precision(.fractionLength(0...2))) + node.unit : ""
        let detail =
            valid
            ? node.display("value") + " / " + node.display("max") + " " + node.unit + extra
            : valueText + (node.hasNumber("value") && target <= 0 ? " · " + String(localized: "目标未设定") : "")
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(label)
                    Spacer()
                    Text(detail).monospacedDigit().foregroundStyle(Color(uiColor: theme.accent))
                }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) {
                    Text(label)
                    Text(detail).monospacedDigit().foregroundStyle(Color(uiColor: theme.accent))
                }
            }
            if valid { ProgressView(value: min(1, value / target)).tint(Color(uiColor: theme.accent)).accessibilityHidden(true) }
        }.accessibilityElement(children: .combine)
    }
}

struct AIWidgetChart: View {
    @Environment(\.theme) private var theme
    let data: AIWidgetData
    let select: (Int) -> Void
    struct Sample: Identifiable {
        struct Key: Hashable {
            let row: String
            let column: String
        }
        let row: AIWidgetData.Row
        let column: AIWidgetData.Column
        let segment: Int
        let y: Double
        var id: Key { Key(row: row.id, column: column.id) }
        var series: String { "\(column.slot):\(segment)" }
    }
    var samples: [Sample] {
        var points = [Sample]()
        for col in data.measures {
            var segment = 0
            for row in data.rows {
                if let value = row.number(col.slot) {
                    points.append(.init(row: row, column: col, segment: segment, y: value))
                } else {
                    segment += 1
                }
            }
        }
        return points
    }
    var share: Bool { data.kind == "pie" || data.kind == "donut" }
    var horizontal: Bool { data.kind == "horizontal" }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if data.rows.isEmpty {
                Text(data.label).font(.headline)
                Text("暂无数据").foregroundStyle(Color(uiColor: theme.secondary))
            } else if share && !data.validWhole {
                Text("总量缺失、无效或与明细不符，仅列出该图的明细。").font(.callout).foregroundStyle(Color(uiColor: theme.secondary))
                AIWidgetTable(data: data, select: select)
            } else if share && data.rows.count > 10 {
                Text("分类较多，按行查看更清楚。").font(.callout).foregroundStyle(Color(uiColor: theme.secondary))
                AIWidgetTable(data: data, select: select)
            } else {
                Text(data.label).font(.headline)
                if samples.isEmpty {
                    Text("没有可绘制的数值").foregroundStyle(Color(uiColor: theme.secondary))
                } else if share {
                    sectors
                } else {
                    plot
                }
                if data.missing { Text("— 表示未提供，未计作零。").font(.caption).foregroundStyle(Color(uiColor: theme.secondary)) }
                if let row = data.current {
                    VStack(alignment: .leading, spacing: 7) {
                        Menu {
                            ForEach(data.rows) { r in Button(r.id) { select(r.index) } }
                        } label: {
                            Text((data.kind == "scatter" ? data.columns[0].id + " " : "") + row.id)
                        }.fixedSize().accessibilityLabel("选择\(data.columns[0].id)")
                        ForEach(data.measures) { c in
                            HStack(alignment: .firstTextBaseline) {
                                Text(c.id).foregroundStyle(Color(uiColor: theme.secondary))
                                Spacer(minLength: 10)
                                Text(row.string(c.slot) + (row.number(c.slot) == nil ? "" : " " + data.unit)).monospacedDigit()
                            }
                        }
                        if share, data.validWhole, let total = data.total, let value = row.number(1) {
                            HStack {
                                Text("占比").foregroundStyle(Color(uiColor: theme.secondary))
                                Spacer(minLength: 10)
                                Text((value / total).formatted(.percent.precision(.fractionLength(0...1)))).monospacedDigit()
                            }
                        }
                    }.font(.callout)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var sectors: some View {
        Chart(samples) { p in
            SectorMark(angle: .value(data.unit, p.y), innerRadius: .ratio(data.kind == "donut" ? 0.58 : 0), angularInset: 1)
                .foregroundStyle(by: .value(data.columns[0].id, p.row.id))
                .opacity(p.row.index == data.selected ? 1 : 0.68)
                .accessibilityLabel(p.row.id).accessibilityValue(p.y.formatted() + data.unit)
        }
        .chartAngleSelection(
            value: Binding<Double?>(
                get: { nil },
                set: { value in
                    guard let value else { return }
                    var sum = 0.0
                    for point in samples where point.y > 0 {
                        sum += point.y
                        if value <= sum {
                            select(point.row.index)
                            return
                        }
                    }
                })
        )
        .frame(height: 224)
    }
    @ChartContentBuilder
    func marks(_ p: Sample) -> some ChartContent {
        let label = data.columns[0].id
        let chosen = p.row.index == data.selected
        let color = PlottableValue<String>.value("系列", p.column.id)
        let pointX = PlottableValue<String>.value(label, p.row.id)
        let pointY = PlottableValue<Double>.value(data.unit, p.y)
        let series = PlottableValue<String>.value("段", p.series)
        switch data.kind {
        case "scatter":
            if let n = p.row.number(0) {
                PointMark(x: .value(label, n), y: pointY).foregroundStyle(by: color)
                    .symbol(by: color).symbolSize(chosen ? 115 : 55)
            }
        case "line", "area":
            if data.kind == "area" {
                AreaMark(x: pointX, y: pointY, series: series, stacking: .unstacked)
                    .foregroundStyle(by: color).opacity(0.19).accessibilityHidden(true)
            }
            LineMark(x: pointX, y: pointY, series: series).foregroundStyle(by: color)
                .lineStyle(.init(lineWidth: 2.2)).accessibilityHidden(true)
            PointMark(x: pointX, y: pointY).foregroundStyle(by: color)
                .symbol(by: color).symbolSize(chosen ? 92 : 32)
        case "horizontal":
            BarMark(x: pointY, y: pointX).foregroundStyle(by: color)
                .position(by: color, axis: .vertical).cornerRadius(3).opacity(chosen ? 1 : 0.65)
        default:
            BarMark(x: pointX, y: pointY).foregroundStyle(by: color)
                .position(by: color, axis: .horizontal).cornerRadius(3).opacity(chosen ? 1 : 0.65)
        }
    }
    var graph: some View {
        Chart {
            ForEach(samples) { p in
                marks(p).accessibilityLabel(p.row.id + " " + p.column.id).accessibilityValue(p.y.formatted() + data.unit)
            }
            if let current = data.current {
                if horizontal {
                    RuleMark(y: .value("选择", current.id)).foregroundStyle(Color(uiColor: theme.accent).opacity(0.55))
                        .lineStyle(.init(lineWidth: 1, dash: [3, 4])).accessibilityHidden(true)
                } else if data.kind == "scatter" {
                    if let x = current.number(0) {
                        RuleMark(x: .value("选择", x)).foregroundStyle(Color(uiColor: theme.accent).opacity(0.55))
                            .lineStyle(.init(lineWidth: 1, dash: [3, 4])).accessibilityHidden(true)
                    }
                } else {
                    RuleMark(x: .value("选择", current.id)).foregroundStyle(Color(uiColor: theme.accent).opacity(0.55))
                        .lineStyle(.init(lineWidth: 1, dash: [3, 4])).accessibilityHidden(true)
                }
            }
        }.chartForegroundStyleScale(
            domain: data.measures.map(\.id),
            range: Array([Color(uiColor: theme.accent), Color.orange, Color.indigo].prefix(data.measures.count))
        )
        .chartLegend(data.measures.count > 1 ? .visible : .hidden)
    }
    var plot: some View {
        Group {
            if horizontal {
                graph.chartYScale(domain: data.rows.map(\.id))
            } else if data.kind == "scatter" {
                graph.chartXAxisLabel(data.columns[0].id)
            } else {
                graph.chartXScale(domain: data.rows.map(\.id))
            }
        }
        .frame(height: horizontal ? CGFloat(max(188, data.rows.count * 32)) : 200)
        .chartOverlay { proxy in
            GeometryReader { g in
                Color.clear.contentShape(Rectangle()).gesture(
                    SpatialTapGesture().onEnded { tap in
                        guard let frame = proxy.plotFrame else { return }
                        let rect = g[frame], x = tap.location.x - g[frame].minX, y = tap.location.y - g[frame].minY
                        if horizontal {
                            guard (0...rect.height).contains(y), let label: String = proxy.value(atY: y),
                                let r = data.rows.first(where: { $0.id == label })
                            else { return }
                            select(r.index)
                        } else if data.kind == "scatter" {
                            guard let closest = samples.min(by: { distance($0, x, y, proxy) < distance($1, x, y, proxy) }) else { return }
                            select(closest.row.index)
                        } else {
                            guard (0...rect.width).contains(x), let label: String = proxy.value(atX: x),
                                let r = data.rows.first(where: { $0.id == label })
                            else { return }
                            select(r.index)
                        }
                    })
            }
        }
    }
    private func distance(_ sample: Sample, _ x: CGFloat, _ y: CGFloat, _ proxy: ChartProxy) -> CGFloat {
        guard let v = sample.row.number(0), let px = proxy.position(forX: v), let py = proxy.position(forY: sample.y) else {
            return .infinity
        }
        return hypot(px - x, py - y)
    }
}
