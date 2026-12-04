import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadLibrary
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadAI
@testable import MoonreadReader

final class AIConversationProjectionAIReadingMoonTests: AIReadingMoonFixture {
    // S125: 只保留未读任务结果在打开会话后消费、不因刷新重复通知；删除月亮姿态/短暂完成动画/时长断言。
    func testReviewAndFailureStayUnseenUntilTheConversationOpens() throws {
        var presence = AIMoonPresence()
        presence.observe(snapshot(.running, running: true), chatOpen: false) { false }
        presence.observe(snapshot(.completed, running: false), chatOpen: false) { true }
        XCTAssertNotNil(presence.unseen, "review remains unread outside the conversation")
        _ = presence.reveal()
        presence.observe(snapshot(.completed, running: false), chatOpen: false) { true }
        XCTAssertNil(presence.reveal(), "refresh does not repeat an acknowledged notification")
        XCTAssertNotNil(presence.unseen)
        presence.chatOpened()
        XCTAssertNil(presence.unseen)
        presence.observe(snapshot(.running, running: true), chatOpen: false) { false }
        presence.observe(snapshot(.failed, running: false), chatOpen: false) { false }
        XCTAssertNotNil(presence.unseen, "failed tasks also remain unread")
        presence.chatOpened()
        XCTAssertNil(presence.unseen)
    }
}
