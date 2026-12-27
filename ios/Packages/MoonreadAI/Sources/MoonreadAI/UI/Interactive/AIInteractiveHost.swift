import Foundation

/// Each answer gets an independent cancellation ticket. No host objects or callbacks cross this boundary.
public protocol AIInteractiveEvaluator: AnyObject, Sendable {
    func run(_ source: String, _ input: String, _ partial: Bool) throws -> Data
    func cancel()
}

@MainActor
public enum AIInteractiveHost {
    static private(set) var make: (@Sendable () -> any AIInteractiveEvaluator)?

    public static func install(_ factory: @escaping @Sendable () -> any AIInteractiveEvaluator) {
        make = factory
    }
}
