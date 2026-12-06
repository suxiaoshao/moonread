import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import MoonreadCoreBindings
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI

final class AIAgentPersistenceBookAITests: BookAIValueFixture {
    // S106: 普通与阅读会话首发入队时用首问作临时标题，后续入队保留标题，快捷任务沿用原名。
    func testFirstSendTitleSharesQueueListing() async throws {
        let repository = try await AIRepository.open(inMemory: true)
        let owner = UUID().uuidString
        try await repository.create(.init(id: owner, title: String(localized: "新对话"), listed: false))
        let first = "先聊月亮，再聊阅读"
        var head = AIAgentHead()
        head.queue = [.init(text: first, mode: .steering)]
        try await repository.commit(owner, head: head, listed: true)
        let sent = try await repository.session(owner)
        let queued = try await repository.head(owner)
        XCTAssertEqual(sent.title, first)
        XCTAssertTrue(sent.listed)
        XCTAssertEqual(queued.queue.first?.text, first)
        head.queue.append(.init(text: "后来改聊统计", mode: .followUp))
        try await repository.commit(owner, head: head, listed: true)
        let later = try await repository.session(owner)
        XCTAssertEqual(later.title, first)
        let contextual = AISessionValue(
            title: "当前小说", context: .init(contentSHA: String(repeating: "a", count: 64), title: "当前小说"),
            listed: false)
        let task = AISessionValue(title: "文件夹整理", kind: .organization, listed: false)
        let question = "这一章发生了什么？"
        for (original, expectedTitle) in [(contextual, question), (task, task.title)] {
            try await repository.create(original)
            var input = AIAgentHead()
            input.queue = [.init(text: question, mode: .steering)]
            try await repository.commit(original.id, head: input, listed: true)
            let saved = try await repository.session(original.id)
            XCTAssertEqual(saved.title, expectedTitle)
            XCTAssertEqual(saved.context, original.context)
        }
    }
}
