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

final class AIConversationProjectionBookAITests: BookAIValueFixture {
    // S102: 结果卡只从已加载且有效的所属消息投影，跨页无调用消息也保留结果自身 owner。
    func testLoadedResultProjectionRetainsOwnerAndDropsChangedInvalidPayload() throws {
        let owner = "loaded-owner"
        let conversation = AIConversation(.init(id: "loaded-owner", title: "Loaded"))
        let proposal = AIMetadataProposal(
            proposalRef: "loaded", bookRef: "b:" + String(repeating: "a", count: 64), author: "Original")
        var message = entry(
            try AIAgentEntry.json(AIToolResponse(data: AIProposalSnapshot.metadata(proposal))),
            name: "propose_book_metadata")
        conversation.mergeEntries([message])
        let value = try XCTUnwrap(conversation.turns.flatMap(\.results).first)
        XCTAssertEqual(value.sessionID, owner)
        conversation.partialText = "Streaming activity"
        conversation.activity.reasoning = "Reasoning"
        XCTAssertEqual(conversation.turns.flatMap(\.results).map(\.id), [value.id])
        message.outcome = .failed
        conversation.mergeEntries([message])
        XCTAssertEqual(
            conversation.turns.flatMap(\.results).map(\.id), [value.id],
            "A terminal-only change does not invalidate an already committed result")
        let old = message
        message.message =
            entry(.object(["status": .string("error")]), name: "propose_book_metadata").message
        conversation.mergeEntries([message])
        XCTAssertTrue(conversation.turns.flatMap(\.results).isEmpty)
        conversation.mergeEntries([old], updatingExisting: false)
        XCTAssertTrue(
            conversation.turns.flatMap(\.results).isEmpty,
            "A stale page cannot revive a result invalidated by a newer payload")
        let page = entry(
            try AIAgentEntry.json(AIToolResponse(data: AIProposalSnapshot.metadata(proposal))),
            name: "propose_book_metadata", sequence: 50)
        let pageResults = AICommittedResultDecoder.results(page, sessionID: owner)
        let pageTurns = AIConversationTurn.project(
            [page], head: .init(), running: false, resultsByEntry: [page.id: pageResults])
        XCTAssertEqual(pageTurns.first?.results.first?.sessionID, owner)
        XCTAssertTrue(
            pageTurns.first?.process.isEmpty == true, "unloaded earlier call is not fabricated")
    }
}
