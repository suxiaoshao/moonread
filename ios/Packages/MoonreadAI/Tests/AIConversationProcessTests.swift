import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI

@MainActor
final class AINativeMarkdownRenderingTests: XCTestCase {
    func testRichReplyRetainsNativeRenderingAndTextSelection() throws {
        let body = """
            ### 合成消息

            1. 第一项
            2. 第二项

            ```swift
            let count = 2
            ```

            $$
            x^2 + y^2 = z^2
            $$

            """ + String(repeating: "\n可选择的合成正文与组合字符 e\u{301}。\n", count: 36)
        let cache = AINativeMarkdownCache()
        let theme = MarkdownTheme()
        let width: CGFloat = 360
        let height = cache.height(id: "reply", text: body, streaming: false, theme: theme, width: width)
        let view = cache.view(id: "reply", text: body, streaming: false, theme: theme)
        XCTAssertGreaterThan(height, 600)
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()

        let label = view.textLabelView
        let rendered = label.attributedText
        let text = rendered.string as NSString
        let selection = text.range(of: "可选择的合成正文")
        guard selection.location != NSNotFound else {
            return XCTFail("The reply must contain selectable body text")
        }
        label.selectionRange = selection
        XCTAssertEqual(label.selectionRange, selection)
        let accessibilityLabel = try XCTUnwrap(view.accessibilityLabel)
        XCTAssertTrue(accessibilityLabel.contains("let count = 2"))
        XCTAssertTrue(accessibilityLabel.contains("x^2 + y^2 = z^2"))

        view.backgroundColor = .systemBackground
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: min(height, 640))).image { context in
            view.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Synthetic rich Markdown reply"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

final class AIConversationProjectionConversationTests: ConversationFixture {
    func testCompletedTurnAutomaticallyCollapsesItsProcessAndKeepsTheReply() throws {
        let (conversation, entry) = runningProcessTurn()
        XCTAssertEqual(processToggle(in: conversation), true)
        XCTAssertTrue(hasReasoning(in: conversation))
        let reply = try XCTUnwrap(conversation.messageRows.first { $0.nativeText != nil })

        setProcessOutcome(.completed, for: conversation, entry: entry)

        XCTAssertEqual(processToggle(in: conversation), false)
        XCTAssertFalse(hasReasoning(in: conversation))
        XCTAssertEqual(conversation.messageRows.first { $0.nativeText != nil }?.id, reply.id)
    }

    func testCompletedTurnKeepsAnExplicitProcessChoiceUntilReopened() {
        for expanded in [false, true] {
            let (conversation, entry) = runningProcessTurn()
            conversation.toggleProcessItem(.turn(entry.turn))
            XCTAssertEqual(processToggle(in: conversation), false)
            if expanded { conversation.toggleProcessItem(.turn(entry.turn)) }
            XCTAssertEqual(processToggle(in: conversation), expanded)

            setProcessOutcome(.completed, for: conversation, entry: entry)

            XCTAssertEqual(processToggle(in: conversation), expanded)
            XCTAssertEqual(hasReasoning(in: conversation), expanded)
            conversation.beginMessagePresentation()
            XCTAssertEqual(processToggle(in: conversation), false)
        }
    }

    func testFailureStopAndConfirmationKeepTheProcessVisible() {
        for outcome in [AIAgentStatus.failed, .stopped, .waitingConfirmation] {
            let (conversation, entry) = runningProcessTurn()
            conversation.toggleProcessItem(.turn(entry.turn))
            XCTAssertFalse(hasReasoning(in: conversation))

            setProcessOutcome(outcome, for: conversation, entry: entry)

            XCTAssertTrue(hasReasoning(in: conversation), outcome.rawValue)
            XCTAssertNil(processToggle(in: conversation), outcome.rawValue)
        }
    }

    // S239: 流式显示单调追加且不拆 Unicode，结束 flush 不丢尾字；固定事件序列，不验证逐帧追赶速度。
    func testStreamDisplayPreservesGraphemesAndFlushesBoundaries() {
        func row(_ text: String, status: AIAgentStatus = .running) -> AIMessageViewportRow {
            AIMessageRow(
                id: "text", turnID: "turn",
                content: .block(.init(items: [.init(id: "text", kind: .text, text: text)]), status)
            ).viewportRow
        }
        let buffer = AIStreamDisplayBuffer()
        let text = "你好👨‍👩‍👧‍👦e\u{301}结束"
        buffer.receive([], enabled: true, now: 0)
        var previous = ""
        for (index, prefix) in ["你好", "你好👨‍👩‍👧‍👦", text].enumerated() {
            buffer.receive([row(prefix)], enabled: true, now: Double(index + 1))
            buffer.advance(now: Double(index + 1) + 0.01)
            XCTAssertTrue(prefix.hasPrefix(buffer.displayed), "display must not split a grapheme")
            XCTAssertTrue(buffer.displayed.hasPrefix(previous), "displayed text must not go backwards")
            previous = buffer.displayed
        }
        buffer.receive([row(text, status: .completed)], enabled: true, now: 4)
        XCTAssertFalse(buffer.pending)
        XCTAssertEqual(buffer.project([row(text, status: .completed)])[0].nativeText?.text, text)
    }

    private func runningProcessTurn() -> (AIConversation, AIAgentEntry) {
        let conversation = AIConversation(.init(id: "conversation", title: "Process"))
        let entry = AIAgentEntry(
            sequence: 0, turn: "turn", provider: "fixture", model: "fixture",
            message: .object([
                "role": .string("assistant"),
                "content": .object([
                    "parts": .array([
                        .object(["type": .string("reasoning"), "text": .string("Check the source")]),
                        .object(["type": .string("text"), "text": .string("Answer")]),
                        .object([
                            "type": .string("tool-call"), "toolCallId": .string("call"),
                            "toolName": .string("search_text"), "input": .object([:]),
                        ]),
                    ])
                ]),
            ]))
        conversation.head.currentTurn = entry.turn
        conversation.head.status = .running
        conversation.running = true
        conversation.mergeEntries([entry])
        return (conversation, entry)
    }

    private func setProcessOutcome(_ outcome: AIAgentStatus, for conversation: AIConversation, entry: AIAgentEntry) {
        var entry = entry
        entry.outcome = outcome
        conversation.head.status = outcome
        conversation.running = outcome == .waitingConfirmation
        conversation.mergeEntries([entry])
    }

    private func processToggle(in conversation: AIConversation) -> Bool? {
        for row in conversation.messageRows {
            if case .processToggle(let expanded, _) = row.content { return expanded }
        }
        return nil
    }

    private func hasReasoning(in conversation: AIConversation) -> Bool {
        conversation.messageRows.contains { row in
            guard case .block(let block, _, _) = row.content else { return false }
            return block.items.contains { $0.kind == .reasoning }
        }
    }
}
