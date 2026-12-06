import MoonreadCoreBindings

public protocol ReadingSearchJob: Sendable {
    func cancel()
    func nextBatch() throws -> SearchBatch
}

public protocol ChapterRebuildJob: Sendable {
    func cancel()
    func nextBatch() throws -> ChapterRebuildProgress
    func preview() throws -> [ChapterInfo]
    func apply() throws
}

public struct ChapterRebuildProgress: Sendable {
    public let fraction: Double
    public let count: UInt64
    public let newHeadings: [ChapterInfo]
    public let done: Bool
    public let cancelled: Bool

    package init(fraction: Double, count: UInt64, newHeadings: [ChapterInfo], done: Bool, cancelled: Bool) {
        self.fraction = fraction
        self.count = count
        self.newHeadings = newHeadings
        self.done = done
        self.cancelled = cancelled
    }
}
