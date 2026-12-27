import AISDKProvider
import AISDKProviderUtils
import Combine
import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import Observation

enum AIHistoryEdge: Equatable { case earlier, later }

private enum AIHistoryRequest: Equatable {
    case page(AIHistoryEdge, UUID)
    case window(UUID)
}

@MainActor @Observable public final class AIConversation {
    nonisolated public let id: String
    public var title: String
    public let context: AIContext
    public var updated: Date
    public var connectionID: String? { head.selection?.connectionID }
    public var modelID: String? { head.selection?.modelID }
    public var thinking: String? { head.selection?.thinking }
    public var draft = ""
    public var readingDraft: [AIReadingAttachment] = []
    var readingDraftInitialized = false
    private(set) public var entries: [AIAgentEntry] = []
    public var head = AIAgentHead()
    var partialText = ""
    var confirmations: [AIAgentConfirmation] = []
    public var activity = AIAgentActivity(status: .idle)
    public var hasEarlier = false
    /// The loaded entries are a window that ends before the newest message.
    public var hasLater = false
    fileprivate var historyRequest: AIHistoryRequest?
    var loadingHistoryEdge: AIHistoryEdge? {
        if case .page(let edge, _) = historyRequest { return edge }
        return nil
    }
    public var historyLoaded = false
    @ObservationIgnored private var entryResults: [String: [AIResultValue]] = [:]
    // Live output belongs after the newest message, so a window above it omits it.
    @ObservationIgnored private var committedTurns: [AIConversationTurn] = []
    var turns: [AIConversationTurn] {
        _ = entries
        return hasLater
            ? committedTurns
            : AIConversationTurn.live(
                committedTurns, head: head, parts: activity.parts, step: activity.step, reasoningActive: activity.reasoningActive,
                running: running)
    }
    public var processExpansion: [String: Bool] = [:]
    var processItemExpansion = Set<AIProcessExpansionID>()
    @ObservationIgnored var messageTurnCache: [String: AIMessageTurnCache] = [:]
    @ObservationIgnored var messageVersions: [String: AIMessageRow] = [:]
    @ObservationIgnored var messageRevision = 0
    @ObservationIgnored public let messagePresentation = AIMessagePresentation()
    public var running = false
    /// The latest visible message, from the newest page that connecting already loads.
    public var preview: String {
        if running, !partialText.isEmpty { return assistantPreview(partialText, turnID: head.currentTurn) }
        for entry in entries.reversed() {
            let object = entry.message.object
            switch object["role"]?.string {
            case "assistant":
                let parts = object["content"]?.object["parts"]?.array ?? []
                let text =
                    parts.filter { $0.object["type"]?.string == "text" }.compactMap { $0.object["text"]?.string }.joined()
                    + (object["content"]?.object["value"]?.string ?? "")
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return assistantPreview(text, turnID: entry.turn) }
            case "user":
                return Self.plain(entry.userText ?? AIConversationTurn.text(object["content"]))
            default: break
            }
        }
        return ""
    }
    private func assistantPreview(_ text: String, turnID: String) -> String {
        if text.contains("```moonui"), let turn = turns.last(where: { $0.id == turnID }),
            let result = AIInteractiveBlock.split(turn, active: running && head.currentTurn == turnID)
        {
            return Self.plain(AIAnswerBooks.marker(result.text)?.text ?? result.text)
        }
        return Self.plain(AIAnswerBooks.marker(text)?.text ?? text)
    }
    private static func plain(_ markdown: String) -> String {
        // A one-line list preview, not a Markdown rendering.
        let symbols = CharacterSet(charactersIn: "#*_`>|")
        return markdown.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: symbols).trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }.joined(separator: " ").replacingOccurrences(of: "**", with: "")
    }
    /// Committed deltas replace only their identity; pages cannot overwrite a newer live delta.
    /// A window above the newest message takes no new live entries; they load with later pages.
    func mergeEntries(_ incoming: [AIAgentEntry], updatingExisting: Bool = true, insertingNew: Bool = true) {
        defer { committedTurns = AIConversationTurn.committed(entries, resultsByEntry: entryResults) }
        for entry in incoming {
            if let index = entries.firstIndex(where: { $0.id == entry.id }) {
                if updatingExisting {
                    if entries[index].message != entry.message { decodeResults(entry) }
                    entries[index] = entry
                }
            } else if insertingNew {
                decodeResults(entry)
                if let index = entries.firstIndex(where: { $0.sequence > entry.sequence }) {
                    entries.insert(entry, at: index)
                } else {
                    entries.append(entry)
                }
            }
        }
    }
    /// Replaces the loaded history with one contiguous page window.
    func showWindow(_ page: [AIAgentEntry], newestSequence: Int) {
        entries = []
        entryResults = [:]
        messageTurnCache = [:]
        messageVersions = [:]
        messagePresentation.resetHistory()
        mergeEntries(page, updatingExisting: false)
        hasEarlier = (entries.first?.sequence ?? 0) > 0
        hasLater = (entries.last?.sequence ?? -1) < newestSequence
    }
    private func decodeResults(_ entry: AIAgentEntry) {
        let values = AICommittedResultDecoder.results(entry, sessionID: id)
        entryResults[entry.id] = values.isEmpty ? nil : values
    }
    public var origin: AITaskOrigin?
    public var kind: AITaskKind?
    public var listed: Bool
    public var deleting = false
    public var persisted = true
    private(set) var hasSentMessage = false
    var allowsAutomaticTitle = false
    var sendTask: Task<Void, Never>?
    public var submitting: Bool { sendTask != nil }
    init(_ value: AISessionValue) {
        id = value.id
        title = value.title
        context = value.context
        updated = value.updated
        origin = value.origin
        kind = value.kind
        listed = value.listed
        hasSentMessage = value.hasSentMessage == true
        allowsAutomaticTitle = value.allowsAutomaticTitle == true
    }
    func didSendMessage() { hasSentMessage = true }
    func applyInitialTitle(_ title: String) {
        self.title = title
        listed = true
        hasSentMessage = true
        allowsAutomaticTitle = true
    }
}

public extension Notification.Name { static let aiActionFailed = Notification.Name("Moonread.aiActionFailed") }

public struct AIActionNotice: Identifiable, Sendable {
    public let id = UUID()
    public let sessionID: String?
    public let message: String
}

public struct AISessionSummary: Identifiable {
    public let id: String
    public let title: String
    public let origin: AITaskOrigin?
    public let kind: AITaskKind?
    public let listed: Bool
    public let running: Bool
    public let waitingConfirmation: Bool
    public let deleting: Bool
}
@MainActor @Observable public final class AIService {
    public let proposals: AIProposalRegistry
    public let availability: AIAvailability
    public let providers: AIConnectionService
    public let usage: AIConnectionUsageService
    public let sharing: AIDataSharingConsent
    private(set) public var sessions: [AIConversation] = []
    public var conversations: [AIConversation] { sessions.filter(\.listed).sorted { $0.updated > $1.updated } }
    public var selectedID: String?
    public var error: String?
    public func notify(_ error: Error, sessionID: String? = nil) {
        notify(error, sessionID: sessionID, message: nil)
    }
    private func notify(_ error: Error, sessionID: String?, message: String?) {
        guard availability.isAvailable, !(error is CancellationError) else { return }
        NotificationCenter.default.post(
            name: .aiActionFailed, object: AIActionNotice(sessionID: sessionID, message: message ?? AIRequestError.message(error)))
    }
    public var loaded = false
    @ObservationIgnored private var repository: AIRepository?
    @ObservationIgnored private var coordinator: AIAgentCoordinator?
    @ObservationIgnored let readingAccess: AIReadingAccess
    @ObservationIgnored let privacyPolicy: @MainActor () -> URL
    @ObservationIgnored private let didLoad: (@MainActor (AIService) -> Void)?
    @ObservationIgnored private let makeTransport: @Sendable () -> AITransport
    @ObservationIgnored private var loading: Task<Void, Never>?
    private var closedOwners: Set<String> = []
    private var admittedApplications: [String: Set<UUID>] = [:]
    #if DEBUG
        @ObservationIgnored public var fixtureObserver: AnyCancellable?
        @ObservationIgnored public var fixtureSeeding = false
        @ObservationIgnored public var fixtureSeeded = false
    #endif
    @ObservationIgnored private let launchEnvironment: LaunchEnvironment

    public init(
        repository: AIRepository? = nil, defaults suppliedDefaults: UserDefaults? = nil, storefront: AIStorefrontSource = .live,
        auth: AIAuthentication = AIAuthentication(), proposals: AIProposalRegistry, readingAccess: AIReadingAccess,
        privacyPolicy: @escaping @MainActor () -> URL, makeTransport: @escaping @Sendable () -> AITransport = { AITransport() },
        availability suppliedAvailability: AIAvailability? = nil, launchEnvironment: LaunchEnvironment = .production,
        didLoad: (@MainActor (AIService) -> Void)? = nil
    ) {
        let defaults = suppliedDefaults ?? AIAvailability.applicationDefaults(launchEnvironment: launchEnvironment)
        self.launchEnvironment = launchEnvironment
        self.repository = repository
        self.makeTransport = makeTransport
        self.readingAccess = readingAccess
        self.proposals = proposals
        self.privacyPolicy = privacyPolicy
        self.didLoad = didLoad
        availability = suppliedAvailability ?? AIAvailability(defaults: defaults, storefront: storefront)
        sharing = AIDataSharingConsent(defaults: defaults)
        usage = AIConnectionUsageService(availability: availability, now: auth.now)
        providers = AIConnectionService(
            defaults: defaults, auth: auth, sharing: sharing, availability: availability, usage: usage, launchEnvironment: launchEnvironment
        )
        availability.didDisable = { [weak self] in
            guard let self else { return }
            for value in self.sessions { self.stop(value.id) }
            self.coordinator?.stopAll()
            self.providers.cancelAIWork()
        }
        sharing.waitingChanged = { [weak self] owner, waiting in self?.coordinator?.setSharingWaiting(owner, waiting: waiting) }
        sharing.revoked = { [weak self] connectionID, owners in
            guard let self else { return }
            self.providers.cancelNativeRequests(connectionID: connectionID)
            for value in self.sessions where owners.contains(value.id) || value.connectionID == connectionID { self.stop(value.id) }
        }
    }
    public func load() async {
        guard availability.isAvailable, !loaded else { return }
        if let loading {
            await loading.value
            return
        }
        let work = Task { @MainActor in
            do {
                if self.repository == nil { self.repository = try await AIRepository.open(launchEnvironment: self.launchEnvironment) }
                guard self.availability.isAvailable, let repository = self.repository else { return }
                self.proposals.canEdit = { [weak self] id in self?.admissionOpen(id) == true }
                self.proposals.beginApplication = { [weak self] id in
                    guard let self else { throw AIError.storage }
                    return try self.beginApplication(id)
                }
                self.proposals.endApplication = { [weak self] id, token in self?.endApplication(id, token: token) }
                self.proposals.attach = { [weak self] id, attachment, staged in
                    try await self?.addReadingAttachment(id, attachment: attachment, staged: staged)
                }
                let coordinator = AIAgentCoordinator(
                    repository: repository, providers: self.providers,
                    appTools: {
                        [
                            readingAccess = self.readingAccess, proposals = self.proposals, providers = self.providers,
                            makeTransport = self.makeTransport
                        ] id in
                        AIReadingTools(reader: readingAccess).definitions()
                            + proposals.definitions(owner: id, providers: providers, makeTransport: makeTransport)
                    },
                    classifyToolError: { error in
                        guard let issue = ReaderError(bridging: error) else { return nil }
                        switch issue {
                        case .NotFound: return AIToolError("not_found")
                        case .InvalidRange:
                            return AIToolError(
                                "invalid_argument", field: "startUtf8/endUtf8", message: "Use UTF-8 boundaries from tool results.")
                        default: return AIToolError("storage")
                        }
                    },
                    isOpen: { [weak self] id in self?.ownsSession(id) == true },
                    entriesCommitted: { [weak self] id, entries, head in
                        guard let value = self?.conversation(id) else { return }
                        if entries.contains(where: \.isUserInput) { value.didSendMessage() }
                        value.head = head
                        value.mergeEntries(entries, insertingNew: !value.hasLater)
                    },
                    initialTitleCommitted: { [weak self] id, title in self?.conversation(id)?.applyInitialTitle(title) },
                    titleRequested: { [weak self] request, destination in self?.generateTitle(request, destination: destination) },
                    makeTransport: self.makeTransport)
                self.coordinator = coordinator
                self.proposals.history = { id in try await coordinator.store(for: id).all(id) }
                self.sessions = try await repository.sessions().map(AIConversation.init)
                for value in self.sessions {
                    await AIImageStore.shared.bind(value.id, repository: repository)
                    try await self.connect(value)
                }
                self.error = nil
                self.loaded = true
                self.didLoad?(self)
            } catch { self.error = AIRequestError.message(error) }
        }
        loading = work
        await work.value
        loading = nil
    }
    #if DEBUG || AI_TESTING
        public func fixtureRepository(_ value: AISessionValue) async throws -> AIRepository {
            guard let repository else { throw AIError.storage }
            if conversation(value.id) == nil {
                try await repository.create(value)
                sessions.append(AIConversation(value))
            }
            await AIImageStore.shared.bind(value.id, repository: repository)
            return repository
        }
        public func installFixtureSession(_ value: AISessionValue, entries: [AIAgentEntry]) async throws {
            guard let repository else { throw AIError.storage }
            if conversation(value.id) == nil {
                try await repository.create(value)
                sessions.append(AIConversation(value))
            }
            await AIImageStore.shared.bind(value.id, repository: repository)
            let store = AIAgentStore(repository: repository)
            var head = AIAgentHead()
            head.nextSequence = entries.count
            head.status = .completed
            let changes = try await store.commit(value.id, head: head, entries: entries)
            guard let projection = conversation(value.id) else { return }
            if changes.contains(where: \.isUserInput) { projection.didSendMessage() }
            if projection.historyLoaded { projection.mergeEntries(changes) }
            try await connect(projection)
        }
    #endif
    #if DEBUG || AI_TESTING
        @ObservationIgnored var taskPersisted: (@MainActor () -> Void)?
    #endif
    private func ownsSession(_ id: String) -> Bool { !closedOwners.contains(id) && conversation(id) != nil }
    private func admissionOpen(_ id: String) -> Bool { availability.isAvailable && ownsSession(id) }
    private func requireAdmission(_ id: String) throws {
        try availability.requireAvailable()
        guard admissionOpen(id) else { throw AIToolError("not_found") }
    }
    private func beginApplication(_ id: String) throws -> UUID {
        try requireAdmission(id)
        let token = UUID()
        admittedApplications[id, default: []].insert(token)
        return token
    }
    private func endApplication(_ id: String, token: UUID) { admittedApplications[id]?.remove(token) }
    public func summary(_ id: String) -> AISessionSummary? {
        guard let value = conversation(id) else { return nil }
        return .init(
            id: id, title: value.title, origin: value.origin, kind: value.kind, listed: value.listed,
            running: value.running, waitingConfirmation: !value.confirmations.isEmpty || value.activity.status == .waitingDataSharing,
            deleting: value.deleting)
    }
    public func session(origin: AITaskOrigin, family: AIQuickTaskRequest.Family) -> AISessionSummary? {
        guard let locator = try? origin.locator(),
            let value = sessions.last(where: {
                !$0.listed && $0.kind.map(AIQuickTaskRequest.family) == family && (try? $0.origin?.locator()) == locator
            })
        else { return nil }
        return summary(value.id)
    }
    public func conversation(_ id: String) -> AIConversation? { sessions.first { $0.id == id } }
    func renameConversation(_ id: String, title: String) async {
        do {
            try requireAdmission(id)
            guard let repository, let value = conversation(id), value.hasSentMessage else { return }
            let saved = try await repository.rename(id, title: title)
            guard ownsSession(id) else { return }
            value.title = saved
            value.allowsAutomaticTitle = false
        } catch { notify(error, sessionID: id) }
    }
    private func generateTitle(_ request: AIConversationTitleRequest, destination: AIDataSharingConsent.Destination?) {
        guard let repository else { return }
        Task { [weak self] in
            guard let self else { return }
            let title: String?
            if let destination, self.admissionOpen(request.id) {
                title = try? await AIProviderRequest.conversationTitle(
                    request, destination: destination,
                    providers: self.providers, makeTransport: self.makeTransport)
            } else {
                title = nil
            }
            guard (try? await repository.finishAutomaticTitle(request.id, title: title)) == true,
                let value = self.conversation(request.id), value.allowsAutomaticTitle
            else { return }
            value.allowsAutomaticTitle = false
            if let title { value.title = title }
        }
    }
    @discardableResult public func create(context: AIContext = .general, noticeOwner: String? = nil) async -> AIConversation? {
        guard availability.isAvailable else { return nil }
        await load()
        do {
            try availability.requireAvailable()
            guard let repository else { throw AIError.storage }
            let value = AISessionValue(title: AIConversationTitle.untitled, context: context, listed: false)
            let projection = AIConversation(value)
            projection.persisted = false
            sessions.append(projection)
            selectedID = value.id
            await AIImageStore.shared.bind(value.id, repository: repository)
            return projection
        } catch {
            notify(error, sessionID: noticeOwner)
            return nil
        }
    }
    public func openDraft(context: AIContext = .general) async -> AIConversation? {
        guard availability.isAvailable else { return nil }
        await load()
        if let draft = sessions.last(where: { !$0.listed && $0.kind == nil && $0.context == context }) { return draft }
        return await create(context: context)
    }
    @discardableResult public func startTask(
        origin: AITaskOrigin, kind: AITaskKind, attachments: [AIReadingAttachment], instruction: String, selection: AIModelSelection,
        consentOwner: String? = nil
    ) async throws -> AIConversation {
        try await availability.perform {
            try await self.startAvailableTask(
                origin: origin, kind: kind, attachments: attachments, instruction: instruction, selection: selection,
                consentOwner: consentOwner)
        }
    }
    private func startAvailableTask(
        origin: AITaskOrigin, kind: AITaskKind, attachments: [AIReadingAttachment], instruction: String, selection: AIModelSelection,
        consentOwner: String?
    ) async throws -> AIConversation {
        try availability.requireAvailable()
        await load()
        try availability.requireAvailable()
        guard let repository, let coordinator else { throw AIError.storage }
        if let existing = session(origin: origin, family: AIQuickTaskRequest.family(kind)), let value = conversation(existing.id) {
            let runtime = try await coordinator.session(value.id)
            try requireAdmission(value.id)
            runtime.resumeQueued()
            return value
        }
        let value = AISessionValue(title: attachments.first?.title ?? kind.purpose, origin: origin, kind: kind, listed: false)
        try await authorizeSubmission(
            selection, owner: consentOwner ?? value.id, attachments: attachments,
            purpose: kind.purpose, webSources: kind == .cover(mode: .find))
        try Task.checkCancellation()
        var head = AIAgentHead()
        head.selection = .init(connectionID: selection.connectionID, modelID: selection.modelID, thinking: selection.thinking)
        head.queue = [.init(text: kind.initialRequest(instruction), mode: .steering, readingAttachments: attachments)]
        await AIImageStore.shared.bind(value.id, repository: repository)
        let refs = AIAssetReferences.head(head)
        let staged = await AIImageStore.shared.staged(owner: value.id, refs: refs)
        do {
            try await repository.create(value, head: head, assets: staged)
            await AIImageStore.shared.didCommit(owner: value.id, refs: refs)
        } catch {
            await AIImageStore.shared.forget(value.id)
            throw error
        }
        let projection = AIConversation(value)
        projection.head = head
        projection.didSendMessage()
        sessions.append(projection)
        #if DEBUG || AI_TESTING
            taskPersisted?()
        #endif
        try await connect(projection)
        try availability.requireAvailable()
        let runtime = try await coordinator.session(value.id)
        try availability.requireAvailable()
        runtime.resumeQueued()
        return projection
    }
    public func transferTask(_ id: String) async throws -> String {
        try requireAdmission(id)
        guard let repository, let value = conversation(id) else { throw AIError.storage }
        let reservation = try beginApplication(id)
        defer { endApplication(id, token: reservation) }
        try await repository.list(id)
        guard admissionOpen(id), conversation(id) === value else { throw CancellationError() }
        value.listed = true
        value.origin = nil
        return id
    }
    public func removeTask(_ id: String) async throws {
        guard conversation(id)?.listed == false else { throw AIError.storage }
        try await deleteSession(id)
    }
    public func delete(_ id: String) {
        Task { do { try await deleteSession(id) } catch { notify(error) } }
    }
    public func deleteSession(_ id: String) async throws {
        try requireAdmission(id)
        guard admittedApplications[id, default: []].isEmpty else {
            throw AIToolError("busy", message: String(localized: "操作正在保存，请完成后再删除。"))
        }
        guard let repository, let value = conversation(id) else { throw AIError.storage }
        // Close synchronously before any suspension; terminal persistence still drains.
        closedOwners.insert(id)
        value.deleting = true
        sharing.cancel(owner: id)
        value.sendTask?.cancel()
        await value.sendTask?.value
        await coordinator?.stopAndWait(id)
        await AIImageStore.shared.close(id)
        do {
            if value.persisted { try await repository.delete(id) }
            coordinator?.forget(id)
            proposals.remove(id)
            sessions.removeAll { $0.id == id }
            admittedApplications[id] = nil
            await AIImageStore.shared.forget(id)
            closedOwners.remove(id)
            if selectedID == id { selectedID = nil }
        } catch {
            value.running = false
            value.deleting = false
            closedOwners.remove(id)
            await AIImageStore.shared.reopen(id)
            throw error
        }
    }
    private func connect(_ value: AIConversation) async throws {
        guard let coordinator else { throw AIError.storage }
        let runtime = try await coordinator.session(value.id)
        runtime.setObserver { [weak self, weak value, weak runtime] activity in
            guard self != nil, let value, let runtime else { return }
            value.activity = activity
            value.partialText = activity.text
            if value.head != runtime.head { value.head = runtime.head }
            if value.running != runtime.isRunning { value.running = runtime.isRunning }
            if value.confirmations != runtime.pendingConfirmations { value.confirmations = runtime.pendingConfirmations }
        }
        if !value.historyLoaded {
            let entries = try await runtime.history(before: Int.max)
            guard conversation(value.id) === value else { return }
            value.mergeEntries(entries, updatingExisting: false)
            value.historyLoaded = true
            value.hasEarlier = (value.entries.first?.sequence ?? 0) > 0
        }
    }
    func cancelHistoryRequest(_ id: String) {
        conversation(id)?.historyRequest = nil
    }

    func loadHistory(_ id: String, toward edge: AIHistoryEdge) async {
        guard !Task.isCancelled, let value = conversation(id), value.historyRequest == nil, let coordinator else { return }
        let cursor =
            switch edge {
            case .earlier: value.hasEarlier ? value.entries.first?.sequence : nil
            case .later: value.hasLater ? value.entries.last?.sequence : nil
            }
        guard let cursor else { return }
        let request = AIHistoryRequest.page(edge, UUID())
        value.historyRequest = request
        defer { if value.historyRequest == request { value.historyRequest = nil } }
        do {
            let runtime = try await coordinator.session(id)
            let page =
                switch edge {
                case .earlier: try await runtime.history(before: cursor)
                case .later: try await runtime.history(after: cursor)
                }
            guard !Task.isCancelled, conversation(id) === value, value.historyRequest == request else { return }
            value.mergeEntries(page, updatingExisting: false)
            switch edge {
            case .earlier:
                let first = value.entries.first?.sequence ?? cursor
                value.hasEarlier = first > 0 && first < cursor
            case .later:
                value.hasLater = (value.entries.last?.sequence ?? cursor) < runtime.head.nextSequence - 1
            }
        } catch {
            if !Task.isCancelled, conversation(id) === value, value.historyRequest == request {
                notify(error, sessionID: id, message: String(localized: "消息未能载入。继续朝同一方向滚动可重试。"))
            }
        }
    }
    /// Opens history around a search match: the page that ends at it and the page after it.
    @discardableResult public func showMessage(_ id: String, around anchor: AIConversationAnchor) async -> Bool {
        await replaceHistoryWindow(id) { runtime in
            let before = try await runtime.history(before: anchor.sequence + 1)
            let after = try await runtime.history(after: anchor.sequence)
            return before + after
        }
    }
    /// Returns a window to the newest page, where live output continues.
    @discardableResult public func showLatest(_ id: String) async -> Bool {
        guard !Task.isCancelled, let value = conversation(id) else { return false }
        if !value.hasLater {
            value.historyRequest = nil
            return true
        }
        return await replaceHistoryWindow(id) { try await $0.history(before: Int.max) }
    }

    private func replaceHistoryWindow(
        _ id: String, read: (AIAgentRuntime) async throws -> [AIAgentEntry]
    ) async -> Bool {
        guard !Task.isCancelled, let value = conversation(id), let coordinator else { return false }
        let request = AIHistoryRequest.window(UUID())
        value.historyRequest = request
        defer { if value.historyRequest == request { value.historyRequest = nil } }
        do {
            let runtime = try await coordinator.session(id)
            let page = try await read(runtime)
            guard !Task.isCancelled, conversation(id) === value, value.historyRequest == request else { return false }
            value.showWindow(page, newestSequence: runtime.head.nextSequence - 1)
            return true
        } catch {
            if !Task.isCancelled, conversation(id) === value, value.historyRequest == request { notify(error, sessionID: id) }
            return false
        }
    }
    /// Listed conversations whose title or visible messages contain the text, newest first;
    /// each carries its newest matching message. Drafts and unlisted tasks are not searched.
    public func searchConversations(_ text: String) async throws -> [AIConversationSearchHit] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard availability.isAvailable, !term.isEmpty else { return [] }
        await load()
        guard availability.isAvailable else { return [] }
        guard let repository else { throw AIError.storage }
        let listed = conversations
        let matches = try await repository.newestMatches(term, in: Set(listed.map(\.id)))
        return listed.compactMap { value in
            let entry = matches[value.id]
            guard entry != nil || value.title.localizedStandardContains(term) else { return nil }
            return AIConversationSearchHit(
                id: value.id, title: value.title,
                snippet: entry.map { AIConversationSearchHit.snippet($0.searchableText, term: term) },
                fromUser: entry?.message.object["role"]?.string == "user",
                anchor: entry.map { AIConversationAnchor(sequence: $0.sequence, turn: $0.turn) })
        }
    }
    private func requireEditableDraft(_ id: String) throws -> AIConversation {
        try requireAdmission(id)
        guard let value = conversation(id), !value.submitting else { throw AIToolError("busy") }
        return value
    }
    public func seedReadingDraft(_ id: String, attachments: [AIReadingAttachment]) {
        guard admissionOpen(id), let value = conversation(id), !value.submitting,
            !value.readingDraftInitialized, value.draft.isEmpty, value.readingDraft.isEmpty
        else { return }
        value.readingDraft = attachments
        value.readingDraftInitialized = true
    }
    public func addReadingAttachment(_ id: String, attachment: AIReadingAttachment, staged: AIStagedAsset? = nil) async throws {
        _ = try requireEditableDraft(id)
        if let staged { try await AIImageStore.shared.stageInput(staged) }
        let value = try requireEditableDraft(id)
        var occurrence = attachment
        occurrence.id = UUID().uuidString
        value.readingDraft.append(occurrence)
        value.readingDraftInitialized = true
    }
    public func removeReadingAttachment(_ id: String, attachmentID: String) {
        guard let value = try? requireEditableDraft(id) else { return }
        value.readingDraft.removeAll { $0.id == attachmentID }
        value.readingDraftInitialized = true
    }
    public func updateDraft(_ id: String, text: String) {
        guard let value = try? requireEditableDraft(id) else { return }
        value.draft = text
    }
    public func send(_ id: String, mode: AIAgentQueueMode = .steering) {
        guard admissionOpen(id), let value = conversation(id), !value.submitting, let coordinator, let repository else { return }
        let text = value.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let selection = modelSelection(for: .session(id)) else {
            notify(AIError.noModel, sessionID: id)
            return
        }
        let attachments = value.readingDraft
        value.sendTask = Task {
            defer { value.sendTask = nil }
            do {
                try requireAdmission(id)
                try await authorizeSubmission(
                    selection, owner: id, attachments: attachments, purpose: String(localized: "阅读问答"), entries: value.entries)
                try requireAdmission(id)
                guard modelSelection(for: .session(id)) == selection else { throw CancellationError() }
                if !value.persisted {
                    var head = value.head
                    head.selection = .init(connectionID: selection.connectionID, modelID: selection.modelID, thinking: selection.thinking)
                    head.queue = [.init(text: text, mode: mode, readingAttachments: attachments)]
                    var session = AISessionValue(id: id, title: AIConversationTitle.temporary(text), context: value.context)
                    session.allowsAutomaticTitle = true
                    let refs = AIAssetReferences.head(head)
                    let staged = await AIImageStore.shared.staged(owner: id, refs: refs)
                    try requireAdmission(id)
                    try await repository.create(session, head: head, assets: staged)
                    value.persisted = true
                    value.applyInitialTitle(session.title)
                    value.head = head
                    value.draft = ""
                    value.readingDraft = []
                    value.readingDraftInitialized = false
                    await AIImageStore.shared.didCommit(owner: id, refs: refs)
                    try requireAdmission(id)
                    try await connect(value)
                    let runtime = try await coordinator.session(id)
                    runtime.resume()
                    value.updated = Date()
                    return
                }
                let runtime = try await coordinator.session(id)
                try requireAdmission(id)
                try await runtime.enqueue(
                    text, mode: mode, attachments: attachments,
                    selection: .init(connectionID: selection.connectionID, modelID: selection.modelID, thinking: selection.thinking),
                    listed: value.kind == nil ? true : nil)
                value.draft = ""
                value.readingDraft = []
                value.readingDraftInitialized = false
                value.didSendMessage()
                if value.kind == nil { value.listed = true }
                value.updated = Date()
            } catch { notify(error, sessionID: value.id) }
        }
    }
    private func authorizeSubmission(
        _ selection: AIModelSelection, owner: String, attachments: [AIReadingAttachment], purpose: String, webSources: Bool = false,
        entries: [AIAgentEntry] = []
    ) async throws {
        guard let connection = providers.connections.first(where: { $0.id == selection.connectionID }),
            let model = providers.model(selection.modelID, in: connection)
        else { throw AIError.noModel }
        let tools =
            providers.catalog.resolve(model, providerID: connection.catalogID, authentication: connection.authMethod).capabilities.tools
            == true
        var scopes = AIDataSharingConsent.chatScopes(tools: tools, attachments: attachments, entries: entries)
        if webSources { scopes.insert(.webSources) }
        let sharingGeneration = try providers.sharing.destination(connection).accountGeneration
        let credential = try await providers.credential(connection)
        try await providers.authorizeSharing(
            connection: connection, model: model, credential: credential,
            owner: owner, purpose: purpose, scopes: scopes, accountGeneration: sharingGeneration)
    }
    func selectRuntime(_ selection: AIModelSelection, conversation: AIConversation) async throws {
        _ = try requireEditableDraft(conversation.id)
        guard let coordinator else { throw AIError.storage }
        if !conversation.persisted {
            conversation.head.selection = .init(
                connectionID: selection.connectionID, modelID: selection.modelID, thinking: selection.thinking)
            return
        }
        try await coordinator.select(
            .init(connectionID: selection.connectionID, modelID: selection.modelID, thinking: selection.thinking),
            conversationID: conversation.id)
        conversation.head = try await coordinator.session(conversation.id).head
    }
    public func stop(_ id: String) {
        sharing.cancel(owner: id)
        conversation(id)?.sendTask?.cancel()
        coordinator?.stop(id)
    }
    public func answer(_ id: String, confirmationID: String, approved: Bool) {
        guard admissionOpen(id), let coordinator else { return }
        Task { try? await coordinator.session(id).answer(confirmationID, approved: approved) }
    }
    public func cancelQueued(_ id: String, inputID: String) {
        guard admissionOpen(id), let coordinator else { return }
        Task { try? await coordinator.session(id).cancelQueued(inputID) }
    }
    public func removeConnection(_ id: String) async -> Bool {
        for value in sessions where value.connectionID == id { stop(value.id) }
        return await providers.removeConnection(id)
    }
    @discardableResult public func logout(_ id: String) async -> Bool {
        for value in sessions where value.connectionID == id { stop(value.id) }
        return await providers.logout(id)
    }
    public func resolveSources(_ refs: [String], session: String) async throws -> [AIResolvedSource] {
        try await proposals.resolveSources(refs, owner: session)
    }
}

/// Provider failures may contain private bodies/headers. Only expose known safe causes.
