import AISDKProvider
import AISDKProviderUtils
import AuthenticationServices
import CryptoKit
import Foundation
import Litext
import MarkdownView
import MoonreadCoreBindings
import Security
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadAI

final class AIProviderAdapterConversationTests: AppConversationFixture {
    // S185: 应用取消在未收到 header/静默 body 时也终止自有请求，不等待网络事件；两个 gate，无 sleep。
    func testCancellationBeforeHeadersAndDuringSilentBody() async throws {
        for mode in ["headers-wait", "body-wait"] {
            let (service, _, connection, suite) = try await fixture(mode)
            defer { cleanup(connection, suite: suite) }
            let stopped = expectation(description: "URLProtocol stopped: \(mode)")
            AITestURLProtocol.state.events(request: {}, stop: { stopped.fulfill() })
            let conversation = try await created(service)
            service.updateDraft(conversation.id, text: "等待测试")
            service.send(conversation.id)
            await wait { AITestURLProtocol.state.counts.0 == 1 }
            service.stop(conversation.id)
            await wait { !conversation.running }
            XCTAssertEqual(conversation.turns.last?.outcome, .stopped)
            XCTAssertNil(conversation.turns.last?.error)
            await fulfillment(of: [stopped], timeout: 3)
            XCTAssertGreaterThan(AITestURLProtocol.state.counts.1, 0)
        }
    }

}
