import MoonreadCoreBindings

public struct ReadingSegmentBatch: Sendable {
    public let bookID: String
    public let values: [ReadingSegment]
    public let generation: UInt64
    public let admission: DataSessionLease?

    public init(bookID: String, values: [ReadingSegment], generation: UInt64, admission: DataSessionLease? = nil) {
        self.bookID = bookID
        self.values = values
        self.generation = generation
        self.admission = admission
    }
}
