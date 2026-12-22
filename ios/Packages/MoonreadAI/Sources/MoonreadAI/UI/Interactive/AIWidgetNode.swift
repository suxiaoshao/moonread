import Foundation

enum AIWidgetIssue: Error { case invalid }

struct AIWidgetNode: Identifiable {
    let id: String
    let tag: String
    let attributes: [String: Any]
    private(set) var children: [AIWidgetNode]
    func string(_ name: String) -> String { attributes[name] as? String ?? "" }
    func number(_ name: String) -> Double { (attributes[name] as? NSNumber)?.doubleValue ?? 0 }
    var label: String { string("label") }
    var key: String { string("id") }
    var initial: Double { number("initial") }
    var unit: String { string("unit") }
    var choices: [Double] { string("options").split(separator: ",").compactMap { Double($0) } }
    init(_ dict: [String: Any], path: String = "root") throws {
        guard let t = dict["tag"] as? String, let p = dict["props"] as? [String: Any], let kids = dict["children"] as? [[String: Any]]
        else { throw AIWidgetIssue.invalid }
        tag = t
        attributes = p
        if let control = p["id"] as? String {
            id = "control:" + control
        } else if let key = p["key"] as? String {
            id = "key:" + key
        } else if let number = p["key"] as? NSNumber {
            id = "number:" + number.stringValue
        } else {
            id = path + ":" + t
        }
        children = try kids.enumerated().map { try AIWidgetNode($0.element, path: path + "." + String($0.offset)) }
        // SwiftUI identity uses Unicode canonical equivalence; JSON key comparison need not.
        guard Set(children.map(\.id)).count == children.count else { throw AIWidgetIssue.invalid }
        if ["Chart", "Table", "Timeline"].contains(t) {
            let matrix = AIWidgetData(self)
            guard Set(matrix.columns.map(\.id)).count == matrix.columns.count,
                Set(matrix.rows.map(\.id)).count == matrix.rows.count
            else { throw AIWidgetIssue.invalid }
        }
        if tag == "Graph" && AIWidgetGraph.Network(self) == nil { throw AIWidgetIssue.invalid }
        if tag == "Slider" {
            let l = number("min"), h = number("max")
            guard h > l, l >= 0, h <= 100000, initial >= l, initial <= h else { throw AIWidgetIssue.invalid }
        }
        if tag == "Choice" && (!choices.contains(initial) || choices.count > 6) { throw AIWidgetIssue.invalid }

        if tag == "Metric" && abs(number("value")) > 1e10 { throw AIWidgetIssue.invalid }
    }
    /// Filter the displayed tree, leaving the evaluator's original state and control keys intact.
    func uniqueBooks(_ evidence: inout AIAnswerBooks) -> AIWidgetNode {
        var copy = self
        copy.children = children.compactMap { child in
            if child.tag == "Book" {
                if let refs = evidence.take([child.string("ref")]), refs.isEmpty { return nil }
                return child
            }
            return child.uniqueBooks(&evidence)
        }
        return copy
    }

    func control(_ id: String) -> AIWidgetNode? {
        if key == id { return self }
        for item in children { if let found = item.control(id) { return found } }
        return nil
    }
}
