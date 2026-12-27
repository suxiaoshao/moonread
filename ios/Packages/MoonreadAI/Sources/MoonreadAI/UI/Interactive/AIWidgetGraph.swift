import MoonreadDesign
import SwiftUI

/// Edge indices follow the nodes. Model data never contains drawing commands or hit regions.
struct AIWidgetGraph: View {
    struct Vertex: Identifiable {
        let id: String
        let name: String
        let ref: String?
    }
    struct Link {
        let from: Int
        let to: Int
        let label: String
        let ref: String?
    }
    struct Network {
        let vertices: [Vertex]
        let links: [Link]

        init?(_ node: AIWidgetNode) {
            guard let vertices = node.attributes["nodes"] as? [[Any]],
                let links = node.attributes["edges"] as? [[Any]], (1...8).contains(vertices.count), links.count <= 12
            else { return nil }
            var indices: [String: Int] = [:]
            var parsed: [Vertex] = []
            for row in vertices {
                guard (2...3).contains(row.count), let id = row[0] as? String, indices[id] == nil,
                    let name = row[1] as? String
                else { return nil }
                indices[id] = parsed.count
                parsed.append(Vertex(id: id, name: name, ref: row.count == 3 ? row[2] as? String : nil))
            }
            var edges: [Link] = []
            for row in links {
                guard (3...4).contains(row.count), let a = row[0] as? String, let b = row[1] as? String,
                    let from = indices[a], let to = indices[b], from != to, let label = row[2] as? String
                else { return nil }
                edges.append(Link(from: from, to: to, label: label, ref: row.count == 4 ? row[3] as? String : nil))
            }
            self.vertices = parsed
            self.links = edges
        }

        func title(_ link: Link) -> String {
            vertices[link.from].name + " · " + link.label + " · " + vertices[link.to].name
        }

        static let minimumWidth: CGFloat = 278
        static let buttonSize = CGSize(width: 84, height: 60)
        var height: CGFloat { vertices.count <= 2 ? 68 : vertices.count <= 5 ? 218 : 306 }

        func centers(in size: CGSize) -> [CGPoint] {
            let x = size.width / 2
            let y = size.height / 2
            let n = vertices.count
            if n == 1 { return [CGPoint(x: x, y: y)] }
            let radiusX = max(0, x - Self.buttonSize.width / 2 - 3)
            let radiusY = max(0, y - Self.buttonSize.height / 2)
            if n > 5 {
                let left = (n + 1) / 2
                return vertices.indices.map { i in
                    let count = i < left ? left : n - left
                    let row = i < left ? i : n - 1 - i
                    let spread = CGFloat(row) * 2 / CGFloat(count - 1) - 1
                    return CGPoint(x: i < left ? x - radiusX : x + radiusX, y: y + spread * radiusY)
                }
            }
            return vertices.indices.map { index in
                let angle = Double(index) * .pi * 2 / Double(n) - (n == 2 ? 0 : Double.pi / 2)
                return CGPoint(x: x + radiusX * cos(angle), y: y + radiusY * sin(angle))
            }
        }
    }

    let node: AIWidgetNode
    let graph: Network
    let session: AIInteractiveSession
    let excerpts: [String: AIInteractiveBlock.Excerpt]
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    private var selected: Int { Int(node.initial) }
    private var activeLink: Link? {
        let i = selected - graph.vertices.count
        return graph.links.indices.contains(i) ? graph.links[i] : nil
    }
    private var accent: Color { Color(uiColor: theme.accent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(node.label).font(.headline)
            if typeSize > .xLarge {
                list
            } else {
                ViewThatFits(in: .horizontal) {
                    diagram.frame(minWidth: Network.minimumWidth)
                    list
                }
            }
            if let link = activeLink {
                selection(graph.title(link), ref: link.ref)
            } else if graph.vertices.indices.contains(selected) {
                let vertex = graph.vertices[selected]
                selection(vertex.name, ref: vertex.ref)
            }
            ForEach(graph.links.indices, id: \.self) { i in
                let link = graph.links[i]
                let index = graph.vertices.count + i
                Button {
                    session.move(node.key, Double(index))
                } label: {
                    HStack {
                        Image(systemName: selected == index ? "checkmark.circle.fill" : "link").accessibilityHidden(true)
                        Text(graph.title(link)).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(selected == index ? accent : Color(uiColor: theme.ink))
                    .frame(minHeight: LayoutTokens.hit).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == index ? .isSelected : [])
            }
        }
        .onAppear { session.graphAppeared() }
    }

    private func selection(_ label: String, ref: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.body.weight(.semibold)).foregroundStyle(accent)
            if let ref { AIWidgetSource(ref: ref, excerpts: excerpts, session: session) }
        }
    }

    private var list: some View {
        FlowLayout {
            ForEach(graph.vertices.indices, id: \.self) { index in vertex(index, compact: false) }
        }
    }

    private var diagram: some View {
        GeometryReader { proxy in
            let points = graph.centers(in: proxy.size)
            ZStack(alignment: .topLeading) {
                ForEach(graph.links.indices, id: \.self) { i in
                    let edge = graph.links[i]
                    let relevant = selected == graph.vertices.count + i || selected == edge.from || selected == edge.to
                    Path { path in
                        path.move(to: points[edge.from])
                        path.addLine(to: points[edge.to])
                    }
                    .stroke(relevant ? accent : Color(uiColor: theme.secondary).opacity(0.45), lineWidth: relevant ? 2 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
                ForEach(graph.vertices.indices, id: \.self) { index in
                    vertex(index, compact: true).position(points[index])
                }
            }
        }
        .frame(height: graph.height)
    }

    private func vertex(_ index: Int, compact: Bool) -> some View {
        let vertex = graph.vertices[index]
        let active = selected == index
        let connected = activeLink?.from == index || activeLink?.to == index
        return Button {
            session.move(node.key, Double(index))
        } label: {
            Text(vertex.name).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                .lineLimit(compact ? 2 : nil)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .frame(width: compact ? Network.buttonSize.width : nil).frame(minHeight: LayoutTokens.hit)
                .foregroundStyle(Color(uiColor: active ? theme.onAccent : theme.ink))
                .background(Color(uiColor: active ? theme.accent : theme.input), in: RoundedRectangle(cornerRadius: 13))
                .overlay(
                    RoundedRectangle(cornerRadius: 13).stroke(
                        connected ? accent : Color(uiColor: theme.separator), lineWidth: connected ? 2 : 1))
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}
