import MoonreadDesign
import SwiftUI
import XCTest

@testable import MoonreadAI
@testable import MoonreadReader

@MainActor
class AIReadingMoonFixture: XCTestCase {
    func snapshot(_ status: AIAgentStatus, running: Bool, pose: MoonPose = .idle, id: String = "c1")
        -> AIMoonSnapshot
    {
        AIMoonSnapshot(conversationID: id, running: running, status: .init(status), pose: pose, label: "")
    }
}
