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

final class AIAvailabilityAgentRuntimeTests: AgentRuntimeFixture {
    // S004: 关闭状态不得从旧运行交接重新启动发送；与允许重新启用的队列规则分开。
    func testDisabledAvailabilityPreventsStoppedRunHandoff() async throws {
        try await assertStoppedRunHandoff(toggleAvailability: true, disableBeforeExit: true)
    }
}
