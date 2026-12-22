import AISDKProvider
import AISDKProviderUtils
import Foundation

/// References come only from committed results of this turn. They are not book or file capabilities.
struct AIInteractiveBlock: Equatable {
    struct Excerpt: Identifiable, Equatable {
        let id: String
        let text: String
        var target: AIInteractiveReference? = nil
    }

    let source: String
    let complete: Bool
    let live: Bool
    let interrupted: Bool
    let excerpts: [String: Excerpt]
    var destinations: [String: Excerpt] = [:]
    var trace: AIResponseTrace? = nil

    static func split(_ turn: AIConversationTurn, active: Bool) -> (text: String, block: Self)? {
        guard turn.answer.contains("```moonui") else { return nil }
        let answer = turn.answer.replacingOccurrences(of: "\r\n", with: "\n")
        guard let marker = answer.range(of: "```moonui\n"),
            marker.lowerBound == answer.startIndex || answer[answer.index(before: marker.lowerBound)] == "\n",
            let final = turn.process.lastIndex(where: { $0.kind == .text })
        else { return nil }
        let earlier = turn.process[..<final].filter { $0.kind == .tool && $0.resultID != nil }
        guard
            earlier.contains(where: {
                $0.name == AIInteractiveGuide.name && $0.output?.object["version"]?.string == AIInteractiveGuide.version
            })
        else { return nil }

        var excerpts: [String: Excerpt] = [:]
        var destinations: [String: Excerpt] = [:]
        var conflicts = Set<String>()
        func addBook(_ ref: String?) {
            guard let ref, (try? AIReadingReferences.parseBookReference(ref)) != nil else { return }
            destinations[ref] = Excerpt(id: ref, text: "", target: .book(ref))
        }
        for item in earlier {
            guard let output = item.output?.object, let data = output["data"] else { continue }
            let bookRef = data.object["bookRef"]?.string
            func record(_ payload: JSONValue, key: String) {
                guard let ref = payload.object["sourceRef"]?.string, !conflicts.contains(ref),
                    let text = payload.object[key]?.string, !text.isEmpty,
                    case .text(let book, let start, let end, _)? = AIResolvedSource.verifiedText(payload, fallbackBook: bookRef)
                else { return }
                let value = Excerpt(id: ref, text: text, target: .passage(book: book, start: start, end: end, exact: key == "text"))
                if let prior = excerpts[ref], prior.text != text || prior.target?.bookRef != book {
                    excerpts[ref] = nil
                    conflicts.insert(ref)
                } else {
                    excerpts[ref] = value
                    addBook(book)
                }
            }
            switch (item.name, output["status"]?.string) {
            case ("read_text", "ok"): record(data, key: "text")
            case ("search_text", "ok"), ("search_text", "partial"):
                for hit in data.object["hits"]?.array ?? [] { record(hit, key: "excerpt") }
            case ("get_book_info", "ok"): addBook(bookRef)
            case ("find_books", "ok"), ("list_shelf", "ok"), ("get_reading_statistics", "ok"):
                for row in data.object["items"]?.array ?? [] { addBook(row.object["bookRef"]?.string) }
            case ("list_chapters", "ok"):
                guard let bookRef, (try? AIReadingReferences.parseBookReference(bookRef)) != nil else { continue }
                addBook(bookRef)
                for row in data.object["items"]?.array ?? [] {
                    guard let id = row.object["chapterRef"]?.string, !conflicts.contains(id),
                        let start = row.object["range"]?.object["startUtf8"]?.int,
                        id == AIReadingTools.ref("c", "\(bookRef):\(start)"),
                        let title = row.object["title"]?.string
                    else { continue }
                    let value = Excerpt(id: id, text: title, target: .chapter(book: bookRef, id: id, title: title))
                    if let prior = destinations[id], prior != value {
                        destinations[id] = nil
                        conflicts.insert(id)
                    } else {
                        destinations[id] = value
                    }
                }
            default: break
            }
        }

        let tail = answer[marker.upperBound...]
        let end = tail.range(of: "\n```")
        var summary = String(answer[..<marker.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let end {
            let after = tail[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !after.isEmpty { summary += "\n\n" + after }
        }
        // A closing fence may arrive in four separate deltas. Keep pending fence
        // bytes out of the monotone script prefix until its delimiter is known.
        var source = tail[..<(end?.lowerBound ?? tail.endIndex)]
        if end == nil, let suffix = ["\n``", "\n`", "\n"].first(where: { source.hasSuffix($0) }) {
            source = source.dropLast(suffix.count)
        }
        let invalid = source.utf8.count > 12288 || (!active && (turn.outcome != .completed || end == nil))
        return (
            summary,
            Self(
                source: invalid ? "" : String(source), complete: end != nil, live: active,
                interrupted: invalid, excerpts: excerpts, destinations: destinations, trace: .init(turn: turn.id))
        )
    }
}
