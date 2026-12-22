import CryptoKit
import Foundation

/// Only the most recent completed response on this socket can be referenced.
/// Keep fingerprints, not a second copy of the conversation.
struct AIResponsesContinuation: Sendable {
    typealias Object = [String: Any]
    let id: String
    private let settings: SHA256.Digest
    private let history: SHA256.Digest
    private let count: Int
    private let output: [SHA256.Digest]
    let inputTokens: Int?

    private static func digest(_ object: Any) throws -> SHA256.Digest {
        try SHA256.hash(data: JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
    }

    init?(request: Data, completed: Object) throws {
        guard let id = completed["id"] as? String, !id.isEmpty,
            let items = completed["output"] as? [Object], !items.isEmpty,
            var body = try JSONSerialization.jsonObject(with: request) as? Object,
            let input = body.removeValue(forKey: "input") as? [Object]
        else { return nil }
        self.id = id
        settings = try Self.digest(body)
        history = try Self.digest(input)
        count = input.count
        output = try items.compactMap { try Self.replayDigest($0, fromServer: true) }
        guard output.count == items.count else { return nil }
        inputTokens = (completed["usage"] as? Object)?["input_tokens"] as? Int
    }

    /// Match the SDK's store=false replay. Ignore output-only metadata, never a
    /// changed tool argument, opaque reasoning item, phase or tool result.
    private static func replayDigest(_ value: Object, fromServer: Bool) throws -> SHA256.Digest? {
        var item = value
        if fromServer { item["status"] = nil }
        switch item["type"] as? String {
        case "function_call":
            if fromServer { item["id"] = nil }
            guard let args = item["arguments"] as? String,
                let parsed = try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? Object
            else { return nil }
            item["arguments"] = parsed
        case "reasoning":
            guard item["encrypted_content"] is String else { return nil }
        case "message", nil:
            guard item["role"] as? String == "assistant" else { return nil }
            if fromServer {
                guard let parts = item["content"] as? [Object], parts.count == 1,
                    parts[0]["type"] as? String == "output_text", let text = parts[0]["text"] as? String
                else { return nil }
                item["id"] = nil
                item["content"] = text
                if item["phase"] is NSNull { item["phase"] = nil }
            }
            item["type"] = nil
        default: return nil
        }
        return try digest(item)
    }

    func tail(in body: Object) throws -> [Object]? {
        var parameters = body
        guard let input = parameters.removeValue(forKey: "input") as? [Object],
            input.count > count + output.count, try Self.digest(parameters) == settings,
            try Self.digest(Array(input.prefix(count))) == history
        else { return nil }
        for (offset, expected) in output.enumerated() {
            guard try Self.replayDigest(input[count + offset], fromServer: false) == expected else { return nil }
        }
        return Array(input.dropFirst(count + output.count))
    }

    static func payload(_ request: Data, after previous: Self?) throws -> (text: String, incremental: Bool) {
        guard var body = try JSONSerialization.jsonObject(with: request) as? Object,
            body["store"] as? Bool == false, body["stream"] as? Bool == true,
            body["previous_response_id"] == nil, body["input"] is [Object]
        else { throw AIError.invalidResponse }
        if let previous, let tail = try previous.tail(in: body) {
            body["previous_response_id"] = previous.id
            body["input"] = tail
        }
        body["type"] = "response.create"
        body["stream"] = nil
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return (String(decoding: data, as: UTF8.self), body["previous_response_id"] != nil)
    }
}
