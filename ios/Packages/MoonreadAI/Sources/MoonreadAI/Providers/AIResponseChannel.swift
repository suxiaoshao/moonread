import AISDKProviderUtils
import Foundation

protocol AIResponseSocket: Sendable {
    var isClosed: Bool { get }
    func open() async throws
    func send(_ text: String) async throws
    func receive() async throws -> Data
    func close()
}

private final class ResponseSocket: AIResponseSocket {
    private final class Handshake: NSObject, URLSessionWebSocketDelegate {
        let ready = AsyncThrowingStream<Void, Error>.makeStream()
        func urlSession(
            _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
        ) {
            ready.continuation.yield(())
            ready.continuation.finish()
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            ready.continuation.finish(throwing: error ?? URLError(.cannotConnectToHost))
        }
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    private let handshake = Handshake()
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    init(_ request: URLRequest) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: handshake, delegateQueue: nil)
        task = session.webSocketTask(with: request)
    }
    var isClosed: Bool { task.state != .running || task.closeCode != .invalid }
    func open() async throws {
        task.resume()
        for try await _ in handshake.ready.stream { return }
        throw CancellationError()
    }
    func send(_ text: String) async throws { try await task.send(.string(text)) }
    func receive() async throws -> Data {
        switch try await task.receive() {
        case .data(let data): return data
        case .string(let text): return Data(text.utf8)
        @unknown default: throw AIError.invalidResponse
        }
    }
    func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

/// Lifetime is a single streamText loop. Each step still goes through the
/// normal authorization, cancellation and SDK Responses event checks.
actor AIResponseChannel {
    private let connect: @Sendable (URLRequest) -> any AIResponseSocket
    private var socket: (any AIResponseSocket)?
    private var handshake: URLRequest?
    private var previous: AIResponsesContinuation?
    private var stopped = false
    private var active = false

    init(connect: @escaping @Sendable (URLRequest) -> any AIResponseSocket = { ResponseSocket($0) }) {
        self.connect = connect
    }
    func close() {
        stopped = true
        active = false
        socket?.close()
        socket = nil
        handshake = nil
        previous = nil
    }

    func start(_ request: URLRequest, trace: AIResponseTrace?) async throws -> FetchResponse? {
        guard !active else { throw AIError.invalidResponse }
        guard !stopped, let url = request.url, url.absoluteString == AIChatGPTProtocol.resource + "/responses",
            let data = request.httpBody, let auth = request.value(forHTTPHeaderField: "Authorization"),
            let key = request.value(forHTTPHeaderField: "session-id")
        else { return nil }
        var headers = URLRequest(url: URL(string: "wss://api.openai.com/v1/responses")!)
        headers.timeoutInterval = 10  // Bound the opening handshake only.
        headers.setValue(auth, forHTTPHeaderField: "Authorization")
        headers.setValue(key, forHTTPHeaderField: "session-id")
        if socket?.isClosed == true || (handshake != nil && handshake?.allHTTPHeaderFields != headers.allHTTPHeaderFields) {
            close()
            return nil
        }
        let payload = try AIResponsesContinuation.payload(data, after: previous)
        active = true
        if socket == nil {
            handshake = headers
            let connection = connect(headers)
            socket = connection
            trace?.mark("socketOpening")
            do {
                try await connection.open()
            } catch {
                close()
                try Task.checkCancellation()
                trace?.mark("handshakeFallback")
                return nil
            }
            trace?.mark("socketReady")
        }
        try Task.checkCancellation()
        guard let socket, !stopped else { throw CancellationError() }
        trace?.mark(payload.incremental ? "incremental" : "full", count: data.count)
        trace?.mark("send", count: payload.text.utf8.count)
        // After dispatch, an ambiguous failure must not cause a second generation.
        let first: Data
        do {
            try await socket.send(payload.text)
            first = try await socket.receive()
        } catch {
            close()
            throw error
        }
        trace?.mark("firstByte")
        let event = try Self.event(first)
        if event["type"] as? String == "error" || event["type"] as? String == "response.failed" {
            let error =
                (event["response"] as? [String: Any])?["error"] as? [String: Any]
                ?? event["error"] as? [String: Any] ?? event
            if payload.incremental && error["code"] as? String == "previous_response_not_found" {
                close()
                trace?.mark("continuationFallback")
                return nil
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        let stream = AsyncThrowingStream<Data, Error> { sink in
            let pump = Task {
                do {
                    try await self.forward(first, request: data, incremental: payload.incremental, trace: trace, sink: sink)
                    sink.finish()
                } catch {
                    self.close()
                    sink.finish(throwing: error)
                }
            }
            sink.onTermination = { end in
                if case .cancelled = end {
                    pump.cancel()
                    Task { await self.close() }
                }
            }
        }
        return FetchResponse(body: .stream(stream), urlResponse: response)
    }

    private static func event(_ data: Data) throws -> [String: Any] {
        guard let event = try JSONSerialization.jsonObject(with: data) as? [String: Any], event["type"] is String else {
            throw AIError.invalidResponse
        }
        return event
    }

    private func forward(
        _ first: Data, request: Data, incremental: Bool, trace: AIResponseTrace?,
        sink: AsyncThrowingStream<Data, Error>.Continuation
    ) async throws {
        defer { active = false }
        guard let socket else { throw CancellationError() }
        var data = first
        while true {
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            let event = try Self.event(data)
            let type = event["type"] as? String
            // One WebSocket message is one JSON event, even when pretty printed.
            let lines = data.split(whereSeparator: { $0 == 10 || $0 == 13 })
            var frame = Data()
            for line in lines {
                frame.append(contentsOf: "data: ".utf8)
                frame.append(line)
                frame.append(10)
            }
            frame.append(10)
            sink.yield(frame)
            if type == "response.completed", let response = event["response"] as? [String: Any] {
                let old = previous
                previous = try? AIResponsesContinuation(request: request, completed: response)
                if incremental, let before = old?.inputTokens, let after = previous?.inputTokens {
                    trace?.mark("inputGrowth", count: after - before)
                }
                return
            }
            if ["response.failed", "error", "response.incomplete", "response.completed", "response.cancelled"].contains(type ?? "") {
                close()
                return
            }
            data = try await socket.receive()
        }
    }
}
