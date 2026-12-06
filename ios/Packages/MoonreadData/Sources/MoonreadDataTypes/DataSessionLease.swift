import Foundation

/// Identifies a mounted user scope without exposing its database.
public struct DataSessionLease: Equatable, Sendable {
    public let scope: DataScope
    private let identity: UUID

    package init(scope: DataScope, identity: UUID) {
        self.scope = scope
        self.identity = identity
    }
}
