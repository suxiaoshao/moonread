import Foundation
import OSLog

/// Debug timing markers. No persistent conversation or tool identifiers.
struct AIResponseTrace: Sendable, Equatable {
    #if DEBUG
        private static let logger = Logger(subsystem: "dev.moonread.Moonread", category: "AIResponse")
        private let tag: Int

        init?(turn: String) {
            tag = turn.hashValue & 0xffff_ffff
        }

        func mark(_ event: StaticString, step: Int = -1, count: Int = -1) {
            let ms = DispatchTime.now().uptimeNanoseconds / 1_000_000
            Self.logger.notice(
                "turn=\(tag, privacy: .public) ms=\(ms, privacy: .public) \(event.description, privacy: .public) step=\(step, privacy: .public) count=\(count, privacy: .public)"
            )
        }
    #else
        init?(turn: String) { return nil }
        func mark(_ event: StaticString, step: Int = -1, count: Int = -1) {}
    #endif
}
