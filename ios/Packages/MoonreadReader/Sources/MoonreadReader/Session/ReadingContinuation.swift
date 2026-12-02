import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes

public struct ReadingContinuationCandidate: Sendable {
    public let contentSHA: String
    public let token: String
    public let configuration: UUID
    public let location: ReadingContinuation

    public init(contentSHA: String, token: String, configuration: UUID, location: ReadingContinuation) {
        self.contentSHA = contentSHA
        self.token = token
        self.configuration = configuration
        self.location = location
    }
}
public enum ReadingResumeContext: Sendable {
    case none
    case quarantined(UserSyncCompatibilityError.Reason)
    case candidate(localOffset: UInt64, candidate: ReadingContinuationCandidate)

    var localOffset: UInt64? {
        if case .candidate(let offset, _) = self { return offset }
        return nil
    }
}
