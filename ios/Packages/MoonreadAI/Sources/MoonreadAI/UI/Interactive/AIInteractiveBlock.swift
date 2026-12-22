import AISDKProvider
import AISDKProviderUtils
import Foundation

/// References come only from committed results of this turn. They are not book or file capabilities.
struct AIInteractiveBlock: Equatable {
    struct Excerpt: Identifiable, Equatable {
        let id: String
        let text: String
    }

    let source: String
    let complete: Bool
    let live: Bool
    let interrupted: Bool
    let excerpts: [String: Excerpt]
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
        var conflicts = Set<String>()
        for item in earlier {
            guard let output = item.output?.object, let data = output["data"] else { continue }
            func record(_ payload: JSONValue, key: String) {
                guard let ref = payload.object["sourceRef"]?.string, !conflicts.contains(ref),
                    let text = payload.object[key]?.string, !text.isEmpty,
                    AIResolvedSource.verifiedText(payload) != nil
                else { return }
                if let prior = excerpts[ref], prior.text != text {
                    excerpts[ref] = nil
                    conflicts.insert(ref)
                } else {
                    excerpts[ref] = Excerpt(id: ref, text: text)
                }
            }
            // A truncated search affects coverage, not the validity of committed hits.
            switch (item.name, output["status"]?.string) {
            case ("read_text", "ok"): record(data, key: "text")
            case ("search_text", "ok"), ("search_text", "partial"):
                for hit in data.object["hits"]?.array ?? [] { record(hit, key: "excerpt") }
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
                interrupted: invalid, excerpts: excerpts, trace: .init(turn: turn.id))
        )
    }
}
