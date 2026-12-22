import AISDKProvider
import Foundation

/// Only committed reads before the reply may supply a book destination.
/// A shelf folder has a fileRef too. Never scan arbitrary payloads for handles.
struct AIAnswerBooks: Equatable {
    private(set) var identities: [String: String] = [:]
    private(set) var shown = Set<String>()

    init(_ turn: AIConversationTurn) {
        guard let final = turn.process.lastIndex(where: { $0.kind == .text }) else { return }
        for item in turn.process[..<final] where item.kind == .tool && item.resultID != nil {
            guard let output = item.output?.object, let status = output["status"]?.string,
                status == "ok" || status == "partial", let data = output["data"]
            else { continue }
            let rows = data.object["items"]?.array ?? []
            switch item.name {
            case "find_books", "get_reading_statistics": for row in rows { register(row) }
            case "list_shelf": for row in rows where row.object["kind"]?.string == "file" { register(row) }
            case "get_book_info":
                register(data)
                for file in data.object["files"]?.array ?? [] { register(file, parent: data.object["bookRef"]?.string) }
            case "list_chapters", "list_marks", "read_text": register(data)
            case "search_text":
                register(data)
                for row in data.object["hits"]?.array ?? [] { register(row) }
            default: break
            }
        }
        for result in turn.results {
            if case .bookList(let books) = result.body {
                for book in books { shown.insert(identities[book.id] ?? book.id) }
            }
        }
    }

    private mutating func register(_ row: JSONValue, parent: String? = nil) {
        let book = row.object["bookRef"]?.string ?? parent
        if let book, book.hasPrefix("b:"), Self.valid(book) { identities[book] = book }
        if let file = row.object["fileRef"]?.string, file.hasPrefix("f:"), Self.valid(file) {
            identities[file] = book.flatMap { identities[$0] } ?? identities[file] ?? file
        }
    }

    private static func valid(_ ref: String) -> Bool {
        (try? AIShowBookListInput(refs: [ref]).validate()) != nil
    }

    /// Hold a trailing partial marker out of Markdown while its reference streams.
    /// Do not consume an inline example, an indented code block or a fenced one.
    static func marker(_ text: String) -> (text: String, requested: [String]?)? {
        guard text.contains("[[books:") else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        let start = normalized.lastIndex(of: "\n").map { normalized.index(after: $0) } ?? normalized.startIndex
        let raw = normalized[start...]
        guard !raw.hasPrefix("    "), !raw.hasPrefix("\t") else { return nil }
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("[[books:"), line.utf8.count <= 360 else { return nil }
        let prefix = normalized[..<start]
        var fence: (Character, Int)?
        for row in prefix.split(separator: "\n") {
            let value = row.drop(while: { $0 == " " || $0 == "\t" })
            guard let c = value.first, c == "~" || c == "`" else { continue }
            let length = value.prefix { $0 == c }.count
            if let (delimiter, required) = fence {
                if delimiter == c, length >= required, value.dropFirst(length).allSatisfy(\.isWhitespace) { fence = nil }
            } else if length >= 3 {
                fence = (c, length)
            }
        }
        guard fence == nil else { return nil }
        let ordinary = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = line.dropFirst("[[books:".count)
        guard tail.hasSuffix("]]") else {
            let partial = tail.dropLast(tail.hasSuffix("]") ? 1 : 0)
            guard partial.allSatisfy({ $0.isHexDigit || $0.isWhitespace || $0 == ":" }) else { return nil }
            return (ordinary, nil)
        }
        return (ordinary, tail.dropLast(2).split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// Reject a forged batch as a whole. A file and its book alias count as one.
    mutating func take(_ requested: [String]) -> [String]? {
        guard (1...5).contains(requested.count), requested.allSatisfy({ identities[$0] != nil }) else { return nil }
        return requested.filter { shown.insert(identities[$0]!).inserted }
    }
}
