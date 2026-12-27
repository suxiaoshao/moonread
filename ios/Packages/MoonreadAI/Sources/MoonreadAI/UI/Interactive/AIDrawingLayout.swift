import SwiftUI
import UIKit

/// The compiler has already checked every coordinate, command and key. Projection, picking
/// and the accessible alternative must use the same stable objects, including during a stream.
struct AIDrawing {
    struct Item: Identifiable {
        let id: String
        let title: String
        let mark: AIWidgetNode
    }

    let width: CGFloat
    let height: CGFloat
    let marks: [AIWidgetNode]
    let items: [Item]

    init(_ node: AIWidgetNode) {
        let size = node.attributes["size"] as? [Double] ?? [1, 1]
        width = size[0]
        height = size[1]
        let points = node.children.filter { $0.tag == "Point" }
        let names = Dictionary(uniqueKeysWithValues: points.map { ($0.string("key"), $0.drawingName) })
        let ready = node.children.filter {
            $0.tag != "Link" || (names[$0.string("from")] != nil && names[$0.string("to")] != nil)
        }
        let choices = ready.compactMap { mark -> Item? in
            let key = mark.string("key")
            guard !key.isEmpty else { return nil }
            let title: String
            if mark.tag == "Link", mark.string("name").isEmpty, let a = names[mark.string("from")], let b = names[mark.string("to")] {
                title = [a, mark.drawingName, b].joined(separator: " · ")
            } else {
                title = mark.drawingName
            }
            return Item(id: key, title: title, mark: mark)
        }
        items = choices
        let keys = Set(choices.map(\.id))
        marks = ready.filter { $0.string("pick").isEmpty || keys.contains($0.string("pick")) }
    }

    func related(to key: String) -> Set<String> {
        Set(
            marks.compactMap { mark in
                guard mark.tag == "Link", !key.isEmpty,
                    mark.string("from") == key || mark.string("to") == key
                else { return nil }
                return mark.pick
            })
    }
}

extension AIWidgetNode {
    var pick: String { string("key").isEmpty ? string("pick") : string("key") }
    var drawingName: String { string("name").isEmpty ? string("text") : string("name") }
}

@MainActor struct AIDrawingLayout {
    struct Dot {
        let key: String
        let text: String
        let frame: CGRect
        var hit: CGRect { frame.insetBy(dx: min(0, (frame.width - 44) / 2), dy: min(0, (frame.height - 44) / 2)) }
    }
    struct Caption {
        let key: String
        let text: String
        let frame: CGRect
        let tone: String
    }
    struct Stroke {
        let key: String
        let path: Path
        let mark: AIWidgetNode
        let arrow: Path?
        let target: Path
    }
    let size: CGSize
    let pointFont: CGFloat
    let captionFont: CGFloat
    let sparse: Bool
    private(set) var dots: [Dot] = []
    private(set) var captions: [Caption] = []
    private(set) var strokes: [Stroke] = []
    private(set) var fits = true

    init(_ drawing: AIDrawing, width: CGFloat, font: CGFloat, labels: Bool, selected: String) {
        let scale = max(1, width) / drawing.width
        self.size = CGSize(width: width, height: scale * drawing.height)
        let sparse = drawing.marks.lazy.filter { $0.tag == "Point" }.prefix(4).count <= 3
        self.sparse = sparse
        let pointFont = font + (sparse ? 1.5 : 1)
        let captionFont = sparse ? pointFont : font - 0.5
        self.pointFont = pointFont
        self.captionFont = captionFont
        let bounds = CGRect(origin: .zero, size: size)
        func point(_ values: [Double]) -> CGPoint {
            .init(x: values[0] * scale, y: values[1] * scale)
        }
        func box(_ at: CGPoint, _ text: String, _ isPoint: Bool, radius: CGFloat = 0) -> CGRect {
            let f = UIFont.systemFont(ofSize: isPoint ? pointFont : captionFont, weight: .semibold)
            let measured = (text as NSString).size(withAttributes: [.font: f])
            let height: CGFloat = sparse ? 32 : (isPoint ? 30 : 24)
            let padding: CGFloat = sparse ? 20 : (isPoint ? 15 : 12)
            let h = max(2 * radius, text.isEmpty ? 0 : max(height, ceil(measured.height) + 8))
            let w = max(isPoint ? h : 0, text.isEmpty ? 0 : ceil(measured.width) + padding)
            return .init(x: at.x - w / 2, y: at.y - h / 2, width: w, height: h)
        }
        var positions: [String: CGPoint] = [:]
        for m in drawing.marks where m.tag == "Point" {
            guard let coords = m.attributes["at"] as? [Double] else {
                fits = false
                return
            }
            let c = point(coords)
            let text = m.string("text")
            let r = m.attributes["radius"] == nil ? (text.isEmpty ? 21 : 0) : CGFloat(m.number("radius"))
            var frame = box(c, text, true, radius: r)
            // Allow a name at the edge to move inward by at most one glyph.
            // Route links to its actual center. Never move data points on an axis.
            if !text.isEmpty,
                drawing.marks.contains(where: { $0.tag == "Link" && ($0.string("from") == m.pick || $0.string("to") == m.pick) })
            {
                let inset = max(4, (44 - frame.width) / 2)
                let dx = min(max(inset, frame.minX), bounds.width - frame.width - inset) - frame.minX
                if abs(dx) <= font { frame.origin.x += dx }
            }
            positions[m.pick] = CGPoint(x: frame.midX, y: frame.midY)
            let dot = Dot(key: m.pick, text: text, frame: frame)
            if !bounds.contains(frame) || dots.contains(where: { $0.hit.intersects(dot.hit) }) { fits = false }
            dots.append(dot)
        }

        var labelsToPlace: [(Caption, Path?)] = []
        for m in drawing.marks where m.tag != "Point" {
            var caption = (m.attributes["at"] as? [Double]).map(point)
            var path = Path()
            var firstPoint: CGPoint?
            var tangent: CGPoint?
            var tip: CGPoint?
            if m.tag == "Link", let from = positions[m.string("from")], let to = positions[m.string("to")] {
                path.move(to: from)
                let control: CGPoint
                if let via = m.attributes["via"] as? [Double] {
                    control = point(via)
                    path.addQuadCurve(to: to, control: control)
                } else {
                    control = from
                    path.addLine(to: to)
                }
                tangent = control
                tip = to
                if caption == nil { caption = path.trimmedPath(from: 0, to: 0.5).currentPoint }
            } else if m.tag == "Path", let commands = m.attributes["d"] as? [[Any]] {
                for cmd in commands {
                    let values = cmd.dropFirst().compactMap { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } }
                    func p(_ i: Int = 0) -> CGPoint { .init(x: values[i] * scale, y: values[i + 1] * scale) }
                    tangent = path.currentPoint
                    switch cmd[0] as? String {
                    case "M":
                        path.move(to: p())
                        firstPoint = p()
                    case "L": path.addLine(to: p())
                    case "Q":
                        path.addQuadCurve(to: p(2), control: p())
                        tangent = p()
                    case "C":
                        path.addCurve(to: p(4), control1: p(), control2: p(2))
                        tangent = p(2)
                    default:
                        path.closeSubpath()
                        tangent = nil
                    }
                }
                tip = path.currentPoint
            }
            if !path.isEmpty {
                let corridor = path.strokedPath(.init(lineWidth: 5, lineCap: .round, lineJoin: .round))
                if m.tag == "Link" || !m.pick.isEmpty {
                    for dot in dots where dot.key != m.string("from") && dot.key != m.string("to") {
                        if m.tag == "Path" && [path.currentPoint, firstPoint].contains(where: { $0.map(dot.frame.contains) == true }) {
                            continue
                        }
                        if corridor.cgPath.intersects(
                            CGPath(
                                roundedRect: dot.frame, cornerWidth: dot.frame.height / 2, cornerHeight: dot.frame.height / 2,
                                transform: nil))
                        {
                            fits = false
                        }
                    }
                }
                var arrow: Path?
                if m.number("arrow") == 1, let tangent, let tip {
                    let length = hypot(tip.x - tangent.x, tip.y - tangent.y)
                    if length > 0 {
                        let dx = (tip.x - tangent.x) / length, dy = (tip.y - tangent.y) / length
                        let target = dots.first(where: { $0.frame.contains(tip) })
                        let d =
                            target.map { min($0.frame.width / 2 / max(abs(dx), 0.001), $0.frame.height / 2 / max(abs(dy), 0.001)) + 3 } ?? 0
                        let x = tip.x - d * dx, y = tip.y - d * dy
                        var head = Path()
                        head.move(to: .init(x: x - 8 * dx - 4 * dy, y: y - 8 * dy + 4 * dx))
                        head.addLine(to: .init(x: x, y: y))
                        head.addLine(to: .init(x: x - 8 * dx + 4 * dy, y: y - 8 * dy - 4 * dx))
                        arrow = head
                    }
                }
                let target = path.strokedPath(.init(lineWidth: 26, lineCap: .round, lineJoin: .round))
                strokes.append(.init(key: m.pick, path: path, mark: m, arrow: arrow, target: target))
            }
            let text = m.string("text")
            if let at = caption, !text.isEmpty, labels || m.pick.isEmpty {
                var frame = box(at, text, false)
                if frame.width > bounds.width || frame.height > bounds.height { continue }
                frame.origin.x = min(max(0, frame.minX), bounds.width - frame.width)
                frame.origin.y = min(max(0, frame.minY), bounds.height - frame.height)
                let item = Caption(key: m.pick, text: text, frame: frame, tone: m.string("tone"))
                let candidate = (item, m.tag == "Link" ? path : nil)
                if m.pick == selected { labelsToPlace.insert(candidate, at: 0) } else { labelsToPlace.append(candidate) }
            }
        }
        // Keep the supplied position when possible. Only move a link's label along
        // its own curve. Point coordinates and free-standing text never reflow.
        for (item, link) in labelsToPlace {
            func available(_ frame: CGRect) -> Bool {
                let padded = frame.insetBy(dx: -1, dy: -1)
                return bounds.contains(frame) && !dots.contains { padded.intersects($0.frame) }
                    && !captions.contains { padded.intersects($0.frame) }
            }
            if available(item.frame) {
                captions.append(item)
            } else if let link {
                for position in [0.5, 0.47, 0.53, 0.43, 0.57, 0.37, 0.63, 0.31, 0.69, 0.27, 0.73] {
                    guard let c = link.trimmedPath(from: 0, to: position).currentPoint else { continue }
                    let frame = item.frame.offsetBy(dx: c.x - item.frame.midX, dy: c.y - item.frame.midY)
                    guard available(frame) else { continue }
                    captions.append(.init(key: item.key, text: item.text, frame: frame, tone: item.tone))
                    break
                }
            }
        }
    }

    func capsule(for key: String) -> CGRect? {
        guard !key.isEmpty else { return nil }
        return dots.first(where: { $0.key == key })?.frame ?? captions.first(where: { $0.key == key })?.frame
    }

    func center(of key: String) -> CGPoint {
        if let frame = capsule(for: key) {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        return strokes.first { $0.key == key }?.path.trimmedPath(from: 0, to: 0.5).currentPoint
            ?? CGPoint(x: size.width / 2, y: size.height / 2)
    }

    func targets(at p: CGPoint) -> [String] {
        // A neighbouring point's enlarged target must not steal a visible caption.
        if let dot = dots.first(where: { Capsule().path(in: $0.frame).contains(p) }) { return [dot.key] }
        if let word = captions.first(where: { !$0.key.isEmpty && Capsule().path(in: $0.frame).contains(p) }) { return [word.key] }
        if let dot = dots.first(where: { $0.hit.contains(p) }) { return [dot.key] }
        let words = captions.filter {
            !$0.key.isEmpty && $0.frame.insetBy(dx: min(-2, ($0.frame.width - 44) / 2), dy: min(-3, ($0.frame.height - 44) / 2)).contains(p)
        }.map(\.key)
        let hits = words.isEmpty ? strokes.filter { !$0.key.isEmpty && $0.target.contains(p) }.map(\.key) : words
        var seen = Set<String>()
        return hits.filter { seen.insert($0).inserted }
    }
}
