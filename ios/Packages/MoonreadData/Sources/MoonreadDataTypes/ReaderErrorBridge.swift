import Foundation
import MoonreadCoreBindings

extension ReaderError {
    /// Expresses a Swift failure in the released import and presentation vocabulary.
    public init(_ error: DataError) {
        self =
            switch error {
            case .notFound: .NotFound
            case .invalidRange: .InvalidRange
            case .invalidValue: .InvalidSettings
            case .sourceChanged: .SourceChanged
            case .importBusy: .ImportBusy
            case .paused: .Paused
            case .emptyBook: .EmptyBook
            case .textCapacityExceeded: .TextCapacityExceeded
            case .metadataExchange(let message): .MetadataExchange(message: message)
            }
    }

    /// Returns the released variant for known data and FFI failures.
    public init?(bridging error: any Error) {
        if let error = error as? ReaderError {
            self = error
        } else if let error = error as? DataError {
            self = ReaderError(error)
        } else {
            return nil
        }
    }
}

extension DataError {
    /// Recovers the Swift data meaning when the released variant has one.
    public init?(_ error: ReaderError) {
        switch error {
        case .NotFound: self = .notFound
        case .InvalidRange: self = .invalidRange
        case .InvalidSettings: self = .invalidValue
        case .SourceChanged: self = .sourceChanged
        case .ImportBusy: self = .importBusy
        case .Paused: self = .paused
        case .EmptyBook: self = .emptyBook
        case .TextCapacityExceeded: self = .textCapacityExceeded
        case .MetadataExchange(let message): self = .metadataExchange(message: message)
        case .Backup, .Io, .Storage, .Decode, .GraphemeTooLong, .BinaryContent, .IncompatibleStore, .StoreTooNew,
            .CloudAccountChanged, .SearchPattern, .SearchLineTooLong:
            return nil
        }
    }
}

extension DataError: LocalizedError {
    public var errorDescription: String? { ReaderError(self).errorDescription }
}
