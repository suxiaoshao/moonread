import AISDKProvider
import AISDKProviderUtils
import AnthropicProvider
import Foundation
import GoogleProvider
import OpenAIProvider
import SwiftAISDK

/// Runs only the selected provider's hosted tool, never a recursive application agent.
@MainActor public final class AINativeExecutor {
    public let providers: AIConnectionService
    public let owner: String
    public let images: AIImageStore
    public let makeTransport: @Sendable () -> AITransport
    public init(
        providers: AIConnectionService, owner: String, images: AIImageStore,
        makeTransport: @escaping @Sendable () -> AITransport
    ) {
        self.providers = providers
        self.owner = owner
        self.images = images
        self.makeTransport = makeTransport
    }
    public func perform(_ purpose: AIModelPurpose, prompt: String, refs: [String], forCover: Bool = false) async throws -> AINativeResult {
        try await providers.availability.perform {
            if forCover && !self.providers.canFindCover { throw AIToolError("unsupported") }
            return try await self.performAvailable(purpose, prompt: prompt, refs: refs)
        }
    }
    private func performAvailable(_ purpose: AIModelPurpose, prompt: String, refs: [String]) async throws -> AINativeResult {
        let connection = providers.purposeSelection(purpose).flatMap { selection in
            providers.connections.first { $0.id == selection.connectionID }
        }
        do { return try await execute(purpose, prompt: prompt, refs: refs) } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let error = error as? AIToolError { throw error }
            if purpose == .search, connection?.authMethod != .chatGPT, let api = error as? APICallError {
                throw AIHostedSearch.rejection(api.statusCode)
            }
            if let connection, connection.authMethod == .chatGPT {
                if let failure = AIChatGPTResponses.failure(error) {
                    switch failure {
                    case .responseFailure(let code, let parameter, _):
                        throw AIToolError(code ?? "execution_failed", field: parameter, message: failure.localizedDescription)
                    case .refreshExpired(let code, let sessionID):
                        try await providers.confirmLoginInvalid(connection, sessionID: sessionID)
                        throw AIToolError(code, message: failure.localizedDescription)
                    default: throw AIToolError("execution_failed", message: failure.localizedDescription)
                    }
                }
                if case AIError.loginRequired = error { try await providers.confirmLoginInvalid(connection, sessionID: nil) }
                if providers.requiresLogin(connection.id) {
                    throw AIToolError("login_required", message: AIError.loginRequired.localizedDescription)
                }
            }
            throw AIToolError(error is URLError ? "network" : "execution_failed", message: AIConnectionService.connectionError(error))
        }
    }
    private func execute(_ purpose: AIModelPurpose, prompt: String, refs: [String]) async throws -> AINativeResult {
        guard let selection = providers.purposeSelection(purpose),
            let connection = providers.connections.first(where: { $0.id == selection.connectionID }),
            let model = providers.model(selection.modelID, in: connection),
            let route = AINativeCapabilities.route(purpose, connection: connection, model: model)
        else { throw AIToolError("unsupported", message: "Select an available model for this purpose in AI settings.") }
        // Resolve only at the image tool boundary, including direct-image routes.
        for ref in refs {
            do { _ = try await images.read(owner: owner, ref: ref) } catch {
                throw AIToolError(
                    "not_found", field: "referenceAttachmentRefs", message: "The image reference is unavailable in this session.")
            }
        }
        let sharingGeneration = try providers.sharing.destination(connection).accountGeneration
        let credential = try await providers.credential(connection)
        try Task.checkCancellation()
        guard providers.connections.contains(where: { $0.id == connection.id }) else { throw CancellationError() }
        var scopes = providers.sharing.scopes(owner: owner).union([.conversation])
        if purpose == .search { scopes.insert(.webSources) }
        if !refs.isEmpty { scopes.insert(.images) }
        // Kimi chat stays on Chat Completions. Its search-only Responses request
        // is a different consent destination, even with the same base URL and key.
        var recipientModel = model
        if route == .kimiSearch { recipientModel.wireProtocol = .responses }
        try await providers.authorizeSharing(
            connection: connection, model: recipientModel, credential: credential,
            owner: owner, purpose: purpose.title, scopes: scopes, accountGeneration: sharingGeneration,
            searchQuery: purpose == .search ? prompt : nil)
        try Task.checkCancellation()
        guard providers.purposeSelection(purpose) == selection else { throw CancellationError() }
        let transport = makeTransport()
        try transport.protect(using: providers.availability)
        let token = try providers.trackNativeRequest(connectionID: connection.id, cancel: { transport.cancel() })
        defer {
            providers.finishNativeRequest(token)
            transport.finish()
        }
        if route == .deepSeekSearch || route == .mimoSearch || route == .kimiSearch {
            return try await withTaskCancellationHandler {
                let base = connection.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let raw = try await jsonRequest(
                    base + (route == .kimiSearch ? "/responses" : "/chat/completions"),
                    body: AIHostedSearch.body(route, model: model.id, prompt: prompt), credential: credential, transport: transport,
                    search: true)
                try Task.checkCancellation()
                return try AIHostedSearch.decode(raw, route: route, selection: selection)
            } onCancel: {
                transport.cancel()
            }
        }
        if !refs.isEmpty, [.openAIImage, .googleImage, .xaiImage].contains(route), model.capabilities?.imageInput != true {
            throw AIToolError("unsupported", message: "The selected image model does not support reference images.")
        }
        if route == .openAIImage || (route == .googleImage && model.capabilities?.text != true) {
            return try await withTaskCancellationHandler {
                try await directImage(
                    route, connection: connection, model: model, credential: credential,
                    prompt: prompt, refs: refs, transport: transport)
            } onCancel: {
                transport.cancel()
            }
        }
        if route == .xaiSearch || route == .xaiImage {
            return try await withTaskCancellationHandler {
                try await xai(
                    route, connection: connection, model: model, credential: credential,
                    prompt: prompt, refs: refs, transport: transport)
            } onCancel: {
                transport.cancel()
            }
        }
        let inlineImage = route == .googleImage
        let instructions =
            purpose == .search
            ? AIHostedSearch.instructions
            : "Generate or edit the requested image. Return an image, not only text."
        let request = try AIProviderRequest(
            connection: connection, model: model, credential: credential, thinking: nil, conversationID: owner, instructions: instructions,
            transport: transport,
            onUnauthorized: {
                try await self.providers.confirmLoginInvalid(connection, sessionID: credential.sessionID)
            })
        var nativeOptions = request.options
        if inlineImage { nativeOptions["google", default: [:]]["responseModalities"] = .array([.string("TEXT"), .string("IMAGE")]) }
        if connection.authMethod == .chatGPT {
            nativeOptions["openai", default: [:]]["parallelToolCalls"] = .bool(false)
            nativeOptions["openai", default: [:]]["textVerbosity"] = .string("low")
        }
        var parts: [UserContentPart] = [.text(.init(text: prompt))]

        for ref in refs {
            let data = try await images.read(owner: owner, ref: ref)

            parts.append(.image(.init(image: .data(data))))
        }
        let hosted: Tool =
            switch route {
            case .googleSearch: GoogleTools().googleSearch()
            case .anthropicSearch: AnthropicTools().webSearch20250305(.init(maxUses: 1))
            default: purpose == .search ? OpenAITools().webSearch() : OpenAITools().imageGeneration(.init(outputFormat: "png"))
            }
        let name = route == .googleSearch ? "google_search" : purpose == .search ? "web_search" : "image_generation"
        var saved: [String] = []
        let abort = AIStreamAbort()
        do {
            return try await withTaskCancellationHandler {
                let result = try streamText(
                    model: request.model, tools: inlineImage ? nil : [name: hosted],
                    toolChoice: connection.authMethod == .chatGPT || route == .googleSearch || route == .anthropicSearch || inlineImage
                        ? .auto : .required,
                    instructions: request.system.map(Instructions.text),
                    messages: [.user(.init(content: .parts(parts)))], providerOptions: nativeOptions,
                    onError: { _ in nil }, settings: .init(maxRetries: 0, abortSignal: { abort.isAborted }))
                var finishedSearch = false
                var returned = Set<String>()
                var citations = Set<String>()
                for try await event in result.fullStream {
                    if route == .anthropicSearch {
                        switch event {
                        case .finish(_, let reason, _): finishedSearch = reason == "end_turn"
                        case .toolResult(let item) where item.toolName == name:
                            if let rows = item.output.array {
                                returned.insert(item.toolCallId)
                                if rows.isEmpty { throw AIHostedSearch.empty }
                            }
                        case .textEnd(_, _, let references):
                            for reference in references ?? [] {
                                if case .url(_, let url, _, _) = reference.source { citations.insert(url) }
                            }
                        case .toolError: throw AIHostedSearch.failed
                        default: break
                        }
                    }
                    try Task.checkCancellation()
                    if case .error(let error) = event {
                        if error is CancellationError { throw CancellationError() }
                        if connection.authMethod == .chatGPT { throw error }
                        if purpose == .search { throw AIHostedSearch.rejection((error as? APICallError)?.statusCode) }
                        throw AIToolError("execution_failed", message: "The selected service could not complete this request.")
                    }
                }
                try Task.checkCancellation()
                var value = AINativeResult(data: .init(connectionID: connection.id, modelID: model.id))
                let usage = try await result.totalUsage
                value.data.inputTokens = usage.inputTokens
                value.data.outputTokens = usage.outputTokens
                if purpose == .search {
                    if route == .anthropicSearch && !finishedSearch { throw AIHostedSearch.incomplete }
                    let calls = try await result.toolCalls
                    guard route == .googleSearch || calls.contains(where: { $0.toolName == name }) else {
                        throw AIHostedSearch.notRun
                    }
                    if route == .anthropicSearch && !calls.contains(where: { returned.contains($0.toolCallId) }) {
                        throw AIHostedSearch.incomplete
                    }
                    let text = try await result.text
                    value.data.answer = text
                    for source in try await result.sources {
                        if case .url(_, let rawURL, let title, _) = source,
                            let source = AIWebSource.make(title: title ?? "", url: rawURL)
                        {
                            value.sources.append(source)
                        }
                    }

                    value.sources = AIWebSource.merge(value.sources)
                    guard !value.sources.isEmpty else { throw AIHostedSearch.empty }
                    if route == .anthropicSearch {
                        value.data.citedSourceRefs = value.sources.filter { citations.contains($0.url) }.map(\.id)
                    }
                    guard !text.isEmpty else { throw AIToolError("invalid_response") }
                } else {
                    var attachments: [AIImageAttachment] = []
                    if inlineImage {
                        for file in try await result.files where file.mediaType.hasPrefix("image/") {
                            let attachment = try await images.save(file.data, owner: owner)
                            saved.append(attachment.attachmentRef)
                            attachments.append(attachment)
                        }
                    }
                    for output in try await result.toolResults where output.toolName == name {
                        guard let encoded = output.output.object["result"]?.string,
                            let data = Data(base64Encoded: encoded)
                        else { throw AIToolError("invalid_response") }
                        let attachment = try await images.save(data, owner: owner)
                        saved.append(attachment.attachmentRef)
                        attachments.append(attachment)
                    }
                    guard !attachments.isEmpty else { throw AIToolError("invalid_response") }
                    value.data.attachments = attachments
                }
                try Task.checkCancellation()
                return value
            } onCancel: {
                abort.cancel()
                transport.cancel()
            }
        } catch {
            await images.discardStaged(owner: owner, refs: Set(saved))
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw error  // Classify once at perform(), after releasing staged assets.
        }
    }
}

extension AINativeExecutor {
    private func jsonRequest(
        _ url: String, body: JSONValue, credential: RuntimeCredential,
        transport: AITransport, search: Bool = false
    ) async throws -> JSONValue {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + credential.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let response = try await transport.fetch(request)
        guard let http = response.urlResponse as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            if search { throw AIHostedSearch.rejection((response.urlResponse as? HTTPURLResponse)?.statusCode) }
            throw AIToolError("execution_failed", message: "The selected service rejected this request.")
        }
        var data = Data()
        for try await chunk in response.body.makeStream() {
            try Task.checkCancellation()
            data.append(chunk)
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }
    /// pi-web-access/xai-search.ts: deliberately minimal request; sources can be
    /// annotations, action.sources, or response-level citations. No OpenAI-only options.
    private func xai(
        _ route: AINativeCapabilities.Route, connection: AIConnection, model: AIModelOption,
        credential: RuntimeCredential, prompt: String, refs: [String], transport: AITransport
    ) async throws -> AINativeResult {
        var result = AINativeResult(data: .init(connectionID: connection.id, modelID: model.id))
        if route == .xaiSearch {
            let raw = try await jsonRequest(
                "https://api.x.ai/v1/responses",
                body: .object([
                    "model": .string(model.id), "input": .string(prompt),
                    "tools": .array([.object(["type": .string("web_search")])]),
                ]), credential: credential, transport: transport, search: true)
            guard raw.object["error"] == nil || raw.object["error"] == .null else { throw AIHostedSearch.failed }
            if let status = raw.object["status"]?.string, status != "completed" { throw AIHostedSearch.incomplete }
            var text: [String] = []
            var sources = raw.object["citations"]?.array ?? []
            for item in raw.object["output"]?.array ?? [] {
                if item.object["type"]?.string == "web_search_call", let status = item.object["status"]?.string, status != "completed" {
                    throw AIHostedSearch.failed
                }
                sources += item.object["action"]?.object["sources"]?.array ?? []
                sources += item.object["sources"]?.array ?? []
                for part in item.object["content"]?.array ?? [] {
                    if let value = part.object["text"]?.string { text.append(value) }
                    sources += part.object["annotations"]?.array ?? []
                }
            }
            let answer = text.joined(separator: "\n")
            guard !sources.isEmpty else { throw AIHostedSearch.notRun }
            guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIHostedSearch.incomplete }
            result.data.answer = answer
            for source in sources {
                let raw = source.string ?? source.object["url"]?.string ?? source.object["url_citation"]?.object["url"]?.string ?? ""
                if let source = AIWebSource.make(title: source.object["title"]?.string ?? "", url: raw) { result.sources.append(source) }
            }

            result.sources = AIWebSource.merge(result.sources)
            guard !result.sources.isEmpty else { throw AIHostedSearch.empty }
            result.data.inputTokens = raw.object["usage"]?.object["input_tokens"]?.int
            result.data.outputTokens = raw.object["usage"]?.object["output_tokens"]?.int
            return result
        }
        // pi-xai-oauth routing.ts and image-edit.ts: Images endpoints for BOTH API keys and OAuth.
        var body: [String: JSONValue] = [
            "model": .string(model.id), "prompt": .string(prompt), "n": .number(1), "response_format": .string("b64_json"),
        ]
        var references: [JSONValue] = []
        for ref in refs {
            let data = try await images.read(owner: owner, ref: ref)

            let mime = try await images.attachment(owner: owner, ref: ref).mimeType
            references.append(.object(["url": .string("data:\(mime);base64," + data.base64EncodedString())]))
        }
        if references.count == 1 { body["image"] = references[0] }
        if references.count > 1 {
            body["images"] = .array(references)
            body["aspect_ratio"] = .string("auto")
        }
        let path = refs.isEmpty ? "generations" : "edits"
        let raw = try await jsonRequest(
            "https://api.x.ai/v1/images/\(path)", body: .object(body), credential: credential, transport: transport)
        var saved: [AIImageAttachment] = []
        do {
            for item in raw.object["data"]?.array ?? [] {
                guard let encoded = item.object["b64_json"]?.string, let data = Data(base64Encoded: encoded) else {
                    throw AIToolError("invalid_response")
                }
                saved.append(try await images.save(data, owner: owner))
            }
            guard !saved.isEmpty else { throw AIToolError("invalid_response") }
            try Task.checkCancellation()
            result.data.attachments = saved
            return result
        } catch {
            await images.discardStaged(owner: owner, refs: Set(saved.map(\.attachmentRef)))
            throw error
        }
    }
    private func directImage(
        _ route: AINativeCapabilities.Route, connection: AIConnection, model: AIModelOption,
        credential: RuntimeCredential, prompt: String, refs: [String], transport: AITransport
    ) async throws -> AINativeResult {
        let fetch: FetchFunction = { try await transport.fetch($0) }
        let imageModel: any ImageModelV4
        if route == .googleImage {
            imageModel = try createGoogle(settings: .init(baseURL: connection.baseURL, apiKey: credential.accessToken, fetch: fetch))
                .imageModel(modelId: model.id)
        } else {
            imageModel = try createOpenAI(settings: .init(baseURL: connection.baseURL, apiKey: credential.accessToken, fetch: fetch))
                .imageModel(modelId: model.id)
        }
        var files: [ImageModelV4File] = []
        for ref in refs {
            let data = try await images.read(owner: owner, ref: ref)

            let mime = try await images.attachment(owner: owner, ref: ref).mimeType
            files.append(.file(mediaType: mime, data: .binary(data), providerOptions: nil))
        }
        let output = try await generateImage(model: imageModel, prompt: prompt, files: files.isEmpty ? nil : files, maxRetries: 0)
        var saved: [AIImageAttachment] = []
        do {
            for file in output.images { saved.append(try await images.save(file.data, owner: owner)) }
            guard !saved.isEmpty else { throw AIToolError("invalid_response") }
            try Task.checkCancellation()
            return .init(data: .init(attachments: saved, connectionID: connection.id, modelID: model.id))
        } catch {
            await images.discardStaged(owner: owner, refs: Set(saved.map(\.attachmentRef)))
            throw error
        }
    }
}
