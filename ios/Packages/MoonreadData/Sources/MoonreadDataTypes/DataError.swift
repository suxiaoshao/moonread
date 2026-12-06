/// Failures decided by Swift data code. Errors thrown by the FFI retain their original type.
public enum DataError: Error, Equatable, Hashable, Sendable {
    case notFound
    case invalidRange
    case invalidValue
    case sourceChanged
    case importBusy
    case paused
    case emptyBook
    case textCapacityExceeded
    case metadataExchange(message: String)
}
