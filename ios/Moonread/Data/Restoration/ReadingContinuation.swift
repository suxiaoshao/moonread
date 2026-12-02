import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadReader

extension AppDataService {
    /// A suggestion reads only the selected position, its device baseline
    /// and, if distant enough, the heading at the target.
    func readingResumeContext(_ id: String, currentOffset: UInt64? = nil) async throws -> ReadingResumeContext {
        let configuration = userCloudConfigurationRevision
        switch try await fixedReaderRead({ try $0.readerResume(id, currentOffset: currentOffset) }) {
        case .none: return .none
        case .quarantined(let reason): return .quarantined(reason)
        case .candidate(let value):
            return .candidate(
                localOffset: value.localOffset,
                candidate: .init(contentSHA: value.key, token: value.token, configuration: configuration, location: value.location))
        }
    }
}
