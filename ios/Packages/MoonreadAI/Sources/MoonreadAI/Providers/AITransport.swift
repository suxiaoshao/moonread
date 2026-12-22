import AISDKProviderUtils
import Foundation

/// Each authorized step owns its HTTP session. Byte delivery is independent of view
/// lifetime and does not inherit the SDK default's 16 KB streaming threshold.
public final class AITransport: @unchecked Sendable {
    private let session: URLSession
    // Set once alongside access before handing off to the SDK.
    var trace: AIResponseTrace?
    private let channelLock = NSLock()
    private var currentChannel: AIResponseChannel?
    var channel: AIResponseChannel? {
        get { channelLock.withLock { currentChannel } }
        set { channelLock.withLock { currentChannel = newValue } }
    }
    public let network = AINetworkAccess()
    private var access: (AIAvailability, UUID)?
    /// Install before handing this transport to any SDK fetch closure.
    @MainActor public func protect(using availability: AIAvailability) throws {
        let token = try availability.register { [weak self] in self?.cancel() }
        access = (availability, token)
        network.bind(availability)
    }
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForRequest = .infinity
        configuration.timeoutIntervalForResource = .infinity
        session = URLSession(configuration: configuration)
    }
    public func cancel() {
        session.invalidateAndCancel()
        if let channel { Task { await channel.close() } }
    }
    func responses(_ request: URLRequest, streaming: Bool) async throws -> FetchResponse {
        trace?.mark("fullBodyBytes", count: request.httpBody?.count ?? 0)
        if streaming, let channel {
            if let (availability, token) = access { try await availability.validate(token) }
            let result = try await network.perform { [trace] in
                try await withTaskCancellationHandler {
                    try await channel.start(request, trace: trace)
                } onCancel: {
                    Task { await channel.close() }
                }
            }
            if let result { return result }
        }
        try Task.checkCancellation()
        return try await fetch(request)
    }
    public func finish() {
        session.finishTasksAndInvalidate()
        if let (availability, token) = access { Task { @MainActor in availability.finish(token) } }
    }
    public func fetch(_ request: URLRequest) async throws -> FetchResponse {
        if let (availability, token) = access { try await availability.validate(token) }
        let trace = self.trace
        trace?.mark("send", count: request.httpBody?.count ?? 0)
        let (bytes, response) = try await network.perform { [session] in try await session.bytes(for: request) }
        trace?.mark("headers")
        let isSSE =
            (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let pump = Task {
                do {
                    var buffer = Data()
                    var first = true
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if first {
                            trace?.mark("firstByte")
                            first = false
                        }
                        buffer.append(byte)
                        if (isSSE && byte == 10) || buffer.count >= 4096 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }
        return FetchResponse(body: .stream(stream), urlResponse: response)
    }
}
