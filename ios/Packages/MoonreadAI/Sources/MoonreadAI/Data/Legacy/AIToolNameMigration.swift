import AISDKProvider
import Foundation

/// 1.10 renamed and merged the AI tools (#378). Saved conversations are rewritten once to the
/// new names, and saved book-filter arguments to the nested form, so the model does not copy the
/// old shape back from history. Other inputs and all outputs are kept as saved.
enum AIToolNameMigration {
    static let renamed: [String: String] = [
        "ls": "list_shelf", "search_books": "find_books", "query_books_by_filter": "find_books",
        "list_filter_options": "list_filter_values", "show_book_list": "show_books", "get_book": "get_book_info",
        "get_chapters": "list_chapters", "read": "read_text", "rg": "search_text",
        "get_marks": "list_marks", "get_mark": "list_marks", "get_environment": "get_current_time", "find_cover": "search_cover",
    ]
    static let version = 3

    /// The payload with old tool names (and old filter arguments) replaced, or nil when nothing changed.
    static func rewritten(_ payload: Data, key: String = "toolName", under parent: String? = nil) -> Data? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: payload) else { return nil }
        var changed = false
        func walk(_ value: JSONValue, inside: Bool) -> JSONValue {
            switch value {
            case .object(var fields):
                if key == "toolName", fields["type"] == .string("tool-call"), case .string(let tool)? = fields["toolName"],
                    let input = fields["input"], let nested = nestedFilterInput(tool: renamed[tool] ?? tool, input)
                {
                    fields["input"] = nested
                    changed = true
                }
                var result: [String: JSONValue] = [:]
                for (name, field) in fields {
                    if name == key, inside || parent == nil, case .string(let old) = field, let new = renamed[old] {
                        result[name] = .string(new)
                        changed = true
                    } else {
                        result[name] = walk(field, inside: inside || name == parent)
                    }
                }
                return .object(result)
            case .array(let items): return .array(items.map { walk($0, inside: inside) })
            default: return value
            }
        }
        let result = walk(value, inside: false)
        return changed ? try? JSONEncoder().encode(result) : nil
    }

    /// Old find_books/propose_book_filter arguments in the nested form; nil when already nested
    /// or deeper than the two levels the model may write (those stay as saved).
    static func nestedFilterInput(tool: String, _ input: JSONValue) -> JSONValue? {
        guard case .object(var fields) = input else { return nil }
        switch tool {
        case "propose_book_filter":
            guard let nodes = fields["nodes"]?.array, let filter = nested(nodes) else { return nil }
            fields["nodes"] = nil
            if filter != .null { fields["filter"] = filter }
            return .object(fields)
        case "find_books":
            if let old = fields["filter"]?.object, let nodes = old["nodes"]?.array {
                guard let filter = nested(nodes) else { return nil }
                fields["filter"] = filter == .null ? nil : filter
                if let sorts = old["sorts"], sorts != .array([]) { fields["sorts"] = sorts }
                return .object(fields)
            }
            // Old search_books fields become conditions of the same filter.
            var rules: [JSONValue] = []
            if let author = fields.removeValue(forKey: "author"), case .string(let name) = author, !name.isEmpty {
                rules.append(.object(["authors": .array([.string(name)])]))
            }
            if let tags = fields.removeValue(forKey: "tags"), case .array(let names) = tags, !names.isEmpty {
                rules.append(.object(["tags": .array(names), "tagMatch": .string("all")]))
            }
            if let status = fields.removeValue(forKey: "readingStatus"), case .string(let name) = status {
                rules.append(.object(["status": .array([.string(name)])]))
            }
            let sort = fields.removeValue(forKey: "sort")
            guard !rules.isEmpty || sort != nil else { return nil }
            if !rules.isEmpty { fields["filter"] = .object(["match": .string("all"), "rules": .array(rules)]) }
            if case .string(let field)? = sort {
                fields["sorts"] = .array([.object(["field": .string(field), "descending": .bool(field == "recent")])])
            }
            return .object(fields)
        default: return nil
        }
    }

    /// Flat nodes (parents first, root at index 0) as {match, exclude?, rules}; .null for no nodes, nil when deeper than two levels.
    static func nested(_ nodes: [JSONValue]) -> JSONValue? {
        if nodes.isEmpty { return .null }
        func condition(_ node: [String: JSONValue]) -> JSONValue? {
            var rule: [String: JSONValue] = [:]
            let values = node["values"] ?? .array([])
            switch node["kind"]?.string {
            case "status": rule["status"] = values
            case "tag":
                rule["tags"] = values
                rule["tagMatch"] = node["relation"] ?? .string("any")
            case "untagged": rule["untagged"] = .bool(true)
            case "author": rule["authors"] = values
            case "shelf": rule["shelves"] = values
            default: return nil
            }
            if node["excluded"] == .bool(true) { rule["exclude"] = .bool(true) }
            return .object(rule)
        }
        let objects = nodes.compactMap(\.object)
        guard objects.count == nodes.count, objects[0]["kind"] == .string("group") else { return nil }
        var rules: [JSONValue] = []
        for (index, node) in objects.enumerated().dropFirst() {
            guard node["parent"]?.int == 0 else { continue }
            if node["kind"] == .string("group") {
                var children: [JSONValue] = []
                for child in objects where child["parent"]?.int == index {
                    guard child["kind"] != .string("group"), let value = condition(child) else { return nil }
                    children.append(value)
                }
                var group: [String: JSONValue] = ["match": node["relation"] ?? .string("all"), "rules": .array(children)]
                if node["excluded"] == .bool(true) { group["exclude"] = .bool(true) }
                rules.append(.object(group))
            } else {
                guard let value = condition(node) else { return nil }
                rules.append(value)
            }
        }
        var root: [String: JSONValue] = ["match": objects[0]["relation"] ?? .string("all"), "rules": .array(rules)]
        if objects[0]["excluded"] == .bool(true) { root["exclude"] = .bool(true) }
        return .object(root)
    }
}
