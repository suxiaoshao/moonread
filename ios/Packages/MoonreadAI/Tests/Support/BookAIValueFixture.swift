import AISDKProvider
import AISDKProviderUtils
import MoonreadCoreBindings
import SwiftData
import UIKit
import XCTest

@testable import MoonreadAI
@testable import MoonreadData

@MainActor class BookAIValueFixture: XCTestCase {
    func pixels() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 12))
        }
    }

    func entry(_ output: JSONValue, name: String, sequence: Int = 0) -> AIAgentEntry {
        .init(
            sequence: sequence, turn: "turn-\(sequence)", provider: "fixture", model: "fixture",
            message: .object([
                "role": .string("tool"),
                "content": .array([
                    .object([
                        "type": .string("tool-result"), "toolCallId": .string("call-\(sequence)"),
                        "toolName": .string(name),
                        "output": .object(["type": .string("json"), "value": output]),
                    ])
                ]),
            ]))
    }

    func append(_ entry: AIAgentEntry, repository: AIRepository, owner: String) async throws {
        var head = try await repository.head(owner)
        head.nextSequence = entry.sequence + 1
        try await AIAgentStore(repository: repository).commit(owner, head: head, entries: [entry])
    }
}
