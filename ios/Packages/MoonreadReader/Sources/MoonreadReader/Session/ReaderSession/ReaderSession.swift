import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftUI
import UIKit

@MainActor @Observable
public final class ReaderSession {
    let opening = ReaderOpeningState()
    private var systemDonationOpening: UUID?
    var monitorToken = UUID()
    struct ReadingContext {
        var request: OpeningRequest
        let lease: ReadingLease
        var snapshot: ReadingSnapshot?
        var window: ReadingWindow?
    }
    private struct ClosingContext {
        let reading: ReadingContext?
        let progress: (bookID: String, offset: UInt64)?
    }
    private struct OpenFailure {
        let request: OpeningRequest
        let cause: any Error
        var reading: ReadingContext?
    }
    private enum OpeningState {
        case unopened
        case preparing(OpeningRequest, sourceProgress: Double?)
        case active(ReadingContext)
        case closing(ClosingContext)
        case failed(OpenFailure)

        var reading: ReadingContext? {
            switch self {
            case .active(let reading): reading
            case .closing(let closing): closing.reading
            case .failed(let failure): failure.reading
            case .unopened, .preparing: nil
            }
        }
    }
    private var openingState: OpeningState = .unopened
    private struct OpeningWork {
        let id: UUID
        let task: Task<ReadingLease, any Error>
    }
    @ObservationIgnored private var openingWork: OpeningWork?
    var isFetchingSource: Bool {
        if case .preparing(let request, _) = openingState, case .source = request.target { true } else { false }
    }
    var sourceProgress: Double? {
        if case .preparing(_, let progress) = openingState { progress } else { nil }
    }
    private func updateSourceProgress(_ progress: Double?, attempt: UUID, workID: UUID) {
        guard let work = openingWork, work.id == workID, !work.task.isCancelled,
            case .preparing(let request, _) = openingState,
            request.id == attempt, opening.request?.id == attempt
        else { return }
        openingState = .preparing(request, sourceProgress: progress)
    }
    private func updateReadingContext(_ change: (inout ReadingContext) -> Void) {
        switch openingState {
        case .active(var reading):
            change(&reading)
            openingState = .active(reading)
        case .failed(var failure):
            guard var reading = failure.reading else { return }
            change(&reading)
            failure.reading = reading
            openingState = .failed(failure)
        case .closing, .unopened, .preparing: break
        }
    }
    func activateOpening(_ request: OpeningRequest, lease: ReadingLease) {
        openingState = .active(.init(request: request, lease: lease))
    }
    func failOpening(_ error: any Error) {
        guard !isLeaving, let request = opening.request else { return }
        if window == nil { openingState = .failed(.init(request: request, cause: error, reading: openingState.reading)) }
        self.error = ReaderMessages.openingError(error)
        isLoading = false
        updateOpening()
    }
    var preparationFailure: (any Error)? {
        if case .failed(let failure) = openingState { return failure.cause }
        return snapshot?.preparation.failure
    }
    func resumeOpeningAfterFailure() {
        if case .failed(let failure) = openingState, let reading = failure.reading {
            openingState = .active(reading)
        }
    }
    var snapshot: ReadingSnapshot? {
        get { openingState.reading?.snapshot }
        set { updateReadingContext { $0.snapshot = newValue } }
    }
    public var book: BookInfo? { snapshot?.book }
    var window: ReadingWindow? {
        get { openingState.reading?.window }
        set { updateReadingContext { $0.window = newValue } }
    }
    let settingsStore: ReaderSettingsStore
    var settings: ReaderSettings? { settingsStore.value }
    var surface: ReadingSurface = .cover
    var anchor: UInt64 { surface.anchor?.offset ?? displayAnchor ?? 0 }
    var displayAnchor: UInt64?
    var showingCover: Bool { surface == .cover }

    func coverVisibilityChanged(_ visible: Bool) {
        if visible { surface = .cover } else if showingCover { surface = .body(SourceAnchor(anchor)) }
    }
    private var openedTask: Task<Void, Never>?
    private var openedAttempt: UUID?
    var hasEnteredBody = false
    var hasLocalReadingInteraction = false
    var continuation: ReadingContinuationCandidate?
    var continuationCollapsed = false
    var continuationSuppressed = false
    var seenContinuationTokens = Set<String>()
    var continuationTimer: Task<Void, Never>?
    var continuationRefresh = UUID()
    var firstContinuationReady = false
    var decodingPolicy: String?
    var encodingLabel: String? {
        guard let decodingPolicy, let encoding = book?.encoding else { return nil }
        return decodingPolicy == "auto" ? String(localized: "自动 · \(encoding.uppercased())") : encoding.uppercased()
    }
    var chapter: ChapterInfo?
    private var sessionError: String?
    var error: String? {
        get { sessionError ?? settingsStore.error }
        set {
            sessionError = newValue
            if newValue == nil { settingsStore.error = nil }
        }
    }
    private var hasPresentedCompatibilityNotice = false
    var isLoading = true
    var nearEdge = false
    var navigationRevision = 0
    var navigation: ReadingNavigation?
    let viewportAccess = ReadingViewportAccess()
    @ObservationIgnored private lazy var toolOwner = ReaderToolSession(reader: self, service: service)
    var toolsSession: ReaderToolSession { toolOwner }
    private(set) var execution = ReaderExecution.manual
    @ObservationIgnored private let listeningFactory: ((ReaderSession) -> ListeningSession)?
    var activeListening: ListeningSession? {
        if case .listening(let player) = execution { return player }
        return nil
    }
    var autoReading: ReaderAutoReading? {
        if case .automatic(let reader) = execution { return reader }
        return nil
    }
    var listeningWindowTask: Task<Void, Never>?
    var listeningUIActive = true
    var listeningOwnsPosition: Bool { activeListening?.ownsPosition == true }
    func pauseListening() { activeListening?.pause() }
    func stopListening(releasingPosition: Bool = false, returnToText: Bool = true) {
        listeningWindowTask?.cancel()
        activeListening?.end(returnToText: returnToText && !releasingPosition)
        if releasingPosition { activeListening?.userNavigated() }
    }
    func selectListening() -> ListeningSession {
        if let activeListening { return activeListening }
        if let autoReading, autoReading.phase != .idle, let offset = viewportAccess.capture()?.offset {
            moved(to: offset, settled: true, userInitiated: false)
        }
        autoReading?.end()
        let player = listeningFactory?(self) ?? makeListeningSession()
        execution = .listening(player)
        return player
    }
    func selectAutomaticReading() -> ReaderAutoReading {
        if let autoReading { return autoReading }
        stopListening()
        let reader = ReaderAutoReading(viewport: viewportAccess)
        reader.readable = { [weak activity, weak viewport = viewportAccess] in activity?.bodyReadable(through: viewport) == true }
        reader.motionChanged = { [weak activity] in activity?.sample() }
        execution = .automatic(reader)
        return reader
    }
    func resetExecution() {
        stopListening(releasingPosition: true, returnToText: false)
        autoReading?.end()
        execution = .manual
    }

    let activity: ReadingActivityRecorder
    var browseState: ReaderBrowseState = .reading(emptyReadingHistory())
    var browseOrigin: UInt64? { browseState.preview?.origin }
    var browseViewport: ReadingViewport? { browseState.preview?.viewport }
    var focusRange: TextRange? { browseState.preview?.focus }
    var history: ReadingHistory {
        get { browseState.history }
        set { browseState.history = newValue }
    }

    func finishBrowse() {
        browseState = .reading(history)
    }
    func resetBrowse() {
        browseState = .reading(emptyReadingHistory())
    }
    func clearSearchFocus() {
        guard var preview = browseState.preview else { return }
        preview.focus = nil
        browseState = .preview(preview)
    }
    var annotationWindow: ReaderAnnotationWindow?
    var annotations: [ReaderMark] { annotationWindow?.marks ?? [] }
    var bookmarkPositions: [UInt64] = []
    var bookmarked = false
    var changingBookmark = false
    var selectionStart: UInt64?
    var noteEditorModel: NoteEditorModel?
    var editor: AnnotationEdit? {
        didSet { noteEditorModel = editor.map { NoteEditorModel(edit: $0, service: service) } }
    }
    var chapterDraft: ChapterEditDraft?
    var marksRevision = 0
    var annotationTask: Task<Void, Never>?
    var selectionTask: Task<Void, Never>?
    var navigationTask: Task<Void, Never>?
    private(set) var navigationGeneration = 0
    private(set) var navigationWork: ReaderNavigationRequest?
    var navigating: Bool { navigationWork?.intent.blocksPositionInput == true }
    func beginNavigation(_ intent: ReaderNavigationIntent) -> ReaderNavigationRequest {
        navigationTask?.cancel()
        navigationGeneration += 1
        let request = ReaderNavigationRequest(generation: navigationGeneration, opening: opening.request?.id, intent: intent)
        navigationWork = request
        return request
    }
    func currentNavigation(_ request: ReaderNavigationRequest) -> Bool {
        !isLeaving && !Task.isCancelled && request.generation == navigationGeneration && request.opening == opening.request?.id
    }
    func finishNavigation(_ request: ReaderNavigationRequest) {
        if currentNavigation(request) { navigationWork = nil }
    }
    func cancelNavigation() {
        navigationTask?.cancel()
        navigationGeneration += 1
        navigationWork = nil
    }
    var readingLease: ReadingLease? { openingState.reading?.lease }
    public var readingID: String? { readingLease?.id }
    public var expectedContentSHA: String? { opening.request?.expectedContentSHA }
    var bodyDisplayed: ((ReaderSession) -> Void)?
    let service: any ReaderDataAccess
    let launchEnvironment: LaunchEnvironment
    private var activityStartTask: Task<Void, Never>?
    var monitorTask: Task<Void, Never>?
    var saveTask: Task<Void, Never>?
    private var positionAdoptionGeneration: Int?
    var windowTask: Task<Void, Never>?
    var chapterTask: Task<Void, Never>?
    var pendingChapterAnchor: UInt64?
    public var isLeaving: Bool { if case .closing = openingState { true } else { false } }
    private var leavingProgress: (bookID: String, offset: UInt64)? {
        if case .closing(let closing) = openingState { closing.progress } else { nil }
    }
    private var leaveTask: Task<Void, Never>?
    var restartTask: Task<Void, Never>?
    var restartingEncoding: Bool { restartTask != nil }
    let restartReading: @Sendable (String, String?) async throws -> ReadingLease
    let openSource: @Sendable (SourceFile, ReaderOpenTrace?, @escaping @Sendable (Double?) -> Void) async throws -> ReadingLease
    let readContinuation: @Sendable (String, UInt64?) async throws -> ReadingResumeContext

    init(
        service: any ReaderDataAccess, activity: ReadingActivityRecorder? = nil,
        settingsStore: ReaderSettingsStore, launchEnvironment: LaunchEnvironment = .production,
        openSource: (@Sendable (SourceFile, ReaderOpenTrace?, @escaping @Sendable (Double?) -> Void) async throws -> ReadingLease)? = nil,
        restartReading: (@Sendable (String, String?) async throws -> ReadingLease)? = nil,
        readContinuation: (@Sendable (String, UInt64?) async throws -> ReadingResumeContext)? = nil,
        makeListening: ((ReaderSession) -> ListeningSession)? = nil
    ) {
        self.listeningFactory = makeListening
        self.service = service
        self.launchEnvironment = launchEnvironment
        self.activity =
            activity
            ?? ReadingActivityRecorder(launchEnvironment: launchEnvironment, preferences: { await service.statisticsPreferences() })
        self.settingsStore = settingsStore
        self.openSource = openSource ?? { try await service.openSourceFile($0, diagnostic: $1, progress: $2) }
        self.restartReading = restartReading ?? { try await service.restartImport($0, encoding: $1) }
        self.readContinuation = readContinuation ?? { try await service.readingResumeContext($0, currentOffset: $1) }
    }

    isolated deinit {
        if case .listening(let player) = execution { Task { @MainActor in player.end() } }
    }

    var preparing: Bool {
        guard let snapshot else { return isLoading }
        return snapshot.preparation.isActive
    }
    var incomplete: Bool { snapshot.map { !$0.preparation.isComplete } ?? true }
    var atPreparedEdge: Bool { nearEdge && incomplete && window?.isPreparedTail == true }

    func open(_ route: ReaderRoute, request: OpeningRequest? = nil, preparedSource: ReadingLease? = nil) async {
        guard !isLeaving else { return }
        if opening.request == nil { opening.begin(request ?? OpeningRequest(target: route)) }
        guard let openingRequest = opening.request else { return }
        let attempt = openingRequest.id
        if let work = openingWork {
            guard work.task.isCancelled else { return }
            openingWork = nil
        }
        toolsSession.beginOpening(attempt)
        ReaderOpenDiagnostics.mark(attempt, "sessionOpen")
        if readingID == nil {
            openingState = .preparing(openingRequest, sourceProgress: nil)
            isLoading = true
            let workID = UUID()
            defer { if openingWork?.id == workID { openingWork = nil } }
            do {
                ReaderOpenDiagnostics.mark(attempt, "settingsRequested")
                try settingsStore.load()
                ReaderOpenDiagnostics.mark(attempt, "settingsLoaded")
                guard !isLeaving, !Task.isCancelled, opening.request?.id == attempt else { return }
                ReaderOpenDiagnostics.mark(attempt, "leaseRequested")
                let diagnostic = ReaderOpenDiagnostics.trace(attempt)
                diagnostic?.mark("lease.queued")
                let work = Task { [service, openSource, weak self] in
                    if let preparedSource { return preparedSource }
                    switch openingRequest.target {
                    case let .book(id): return try await service.openReading(id.value, diagnostic: diagnostic)
                    case let .source(file):
                        return try await openSource(file, diagnostic) { [weak self] fraction in
                            Task { @MainActor [weak self] in self?.updateSourceProgress(fraction, attempt: attempt, workID: workID) }
                        }
                    }
                }
                openingWork = OpeningWork(id: workID, task: work)
                let lease = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }
                diagnostic?.mark("lease.mainResumed")
                guard !isLeaving, !Task.isCancelled, opening.request?.id == attempt, openingWork?.id == workID else { return }
                activateOpening(openingRequest, lease: lease)
                let policy = await service.readingDecoding(lease.id)
                guard current(lease.id, attempt: attempt) else { return }
                decodingPolicy = policy
            } catch {
                if !isLeaving, !Task.isCancelled, opening.request?.id == attempt,
                    openingWork == nil || openingWork?.id == workID
                {
                    failOpening(error)
                }
                return
            }
        } else if var reading = openingState.reading, reading.request.id != attempt {
            reading.request = openingRequest
            openingState = .active(reading)
        }
        guard !isLeaving else { return }
        if let readingLease {
            ReaderOpenDiagnostics.bind(readingLease.id, to: attempt)
            ReaderOpenDiagnostics.mark(opening.request?.id, "leaseCreated")
        }
        guard !isLeaving, !Task.isCancelled, opening.request?.id == attempt else { return }
        startMonitoring()
        startActivity(attempt: attempt)
    }

    func startActivity(attempt: UUID?) {
        guard let attempt, let lease = readingLease, !isLeaving else { return }
        activityStartTask?.cancel()
        activity.prepareStart(attempt)
        activityStartTask = Task { [weak self] in
            guard let self, current(lease.id, attempt: attempt) else { return }
            ReaderOpenDiagnostics.mark(attempt, "activityStart")
            await activity.start(lease: lease, viewport: viewportAccess, attempt: attempt)
            guard current(lease.id, attempt: attempt) else { return }
            ReaderOpenDiagnostics.mark(attempt, "activityStarted")
        }
    }

    func updateOpening() {
        opening.update(
            ready: settings != nil && window.map { $0.status != .awaiting && $0.projectionAnchor != nil } == true,
            terminal: error != nil || preparationFailure != nil
                || snapshot.map { $0.preparation.isPaused || $0.preparation.isFailed } == true)
    }
    func retry(_ route: ReaderRoute) async {
        guard !isLeaving, openingWork == nil else { return }
        opening.begin(
            OpeningRequest(
                target: route, expectedContentSHA: opening.request?.expectedContentSHA,
                metadataHint: opening.request?.metadataHint, coverHint: opening.request?.coverHint), navigationSettled: true)
        error = nil
        await open(route)
    }
    func current(_ id: String, attempt: UUID?, monitor: UUID? = nil) -> Bool {
        !isLeaving && !Task.isCancelled && readingID == id && opening.request?.id == attempt
            && (monitor == nil || monitor == monitorToken)
    }
    func systemReadingBecameReadable() {
        guard !isLeaving, browseOrigin == nil, let openingID = opening.request?.id,
            systemDonationOpening != openingID, let id = readingID,
            case .formal? = book?.readingKey
        else { return }
        systemDonationOpening = openingID
        Task { await service.systemReadingBegan(id) }
    }

    func bodyDidDisplay() {
        guard !isLeaving, let attempt = opening.request?.id, openedAttempt != attempt,
            let id = readingID, book != nil
        else { return }
        openedAttempt = attempt
        #if DEBUG
            bodyDisplayed?(self)
        #endif
        let at = Int64(Date().timeIntervalSince1970 * 1000)
        let admission = readingLease?.writeAdmission
        openedTask = Task { [service] in try? await service.recordBookOpened(id, at: at, admission: admission) }
    }

    func beganReadingInteraction() {
        toolsSession.send(.manualInteraction)
        if browseOrigin == nil { hasLocalReadingInteraction = true }
    }

    /// The user has selected a formal position. Stop creating audio writes,
    /// let accepted writes finish, then relinquish the old anchor and save.
    func adoptReadingPosition(
        _ position: UInt64?, bookID: String, request: ReaderNavigationRequest,
        expectedConfiguration: UUID? = nil, whileCurrent: () -> Bool = { true }
    ) async throws -> Bool {
        guard currentNavigation(request), readingID == bookID, whileCurrent() else { return false }
        let admission = readingLease?.writeAdmission
        autoReading?.end()
        activeListening?.pause(savePosition: false)
        await saveTask?.value
        guard currentNavigation(request), readingID == bookID, whileCurrent() else { return false }

        positionAdoptionGeneration = request.generation
        listeningWindowTask?.cancel()
        activeListening?.end(savePosition: false, returnToText: false)
        if let position {
            // Leaving waits for this already accepted write. Cancelling the
            // regular save waiter does not cancel the explicit commit.
            let commit = Task { [service] in
                try await service.writePosition(
                    bookID, offset: position, expectedConfiguration: expectedConfiguration, admission: admission)
            }
            saveTask = Task { _ = await commit.result }
            try await commit.value
        }
        guard currentNavigation(request), readingID == bookID else { return false }
        hasEnteredBody = position != nil
        if position != nil { hasLocalReadingInteraction = true }
        return true
    }

    func flush() async {
        let adoption = positionAdoptionGeneration
        let adopting = if case .positionAdoption = navigationWork?.intent { true } else { false }
        if !adopting { saveTask?.cancel() }
        let audioOwnedPosition = listeningOwnsPosition
        let currentAnchor =
            listeningPosition ?? ((autoReading?.phase ?? .idle) == .idle ? anchor : (viewportAccess.capture()?.offset ?? anchor))
        let admission = readingLease?.writeAdmission
        // Capture before any suspension. Exit clears preview state, and settings
        // writes may finish after the reader's UI has started disappearing.
        let progress =
            isLeaving
            ? leavingProgress
            : readingID.flatMap { id in
                window == nil || !hasEnteredBody || !hasLocalReadingInteraction
                    ? nil : (bookID: id, offset: listeningPosition ?? browseOrigin ?? currentAnchor)
            }
        await settingsStore.flush()
        await saveTask?.value
        // A flush can outlive either kind of explicit position adoption. Its
        // captured position must not overwrite the selected point.
        guard !adopting, adoption == positionAdoptionGeneration,
            !audioOwnedPosition || listeningOwnsPosition
        else { return }
        guard let progress else { return }
        do { try await service.savePosition(bookID: progress.bookID, offset: progress.offset, admission: admission) } catch {
            if isLeaving { self.error = ReaderMessages.error(error) } else { reportAutomaticReadingError(error) }
        }
    }

    @discardableResult
    public func leave() -> Task<Void, Never> {
        if let leaveTask { return leaveTask }
        let committingPosition = navigationWork?.generation == positionAdoptionGeneration && positionAdoptionGeneration != nil
        toolsSession.invalidateOpening()
        stopListening(returnToText: false)
        restartTask?.cancel()
        openingWork?.task.cancel()
        openingWork = nil
        activityStartTask?.cancel()
        activityStartTask = nil
        if let autoReading, autoReading.phase != .idle, let visible = viewportAccess.capture()?.offset {
            moved(to: visible, settled: true, userInitiated: false)
        }
        autoReading?.end()
        activity.stop()
        let progress: (bookID: String, offset: UInt64)? =
            committingPosition
            ? nil
            : readingID.flatMap { id in
                window == nil || !hasEnteredBody || !hasLocalReadingInteraction
                    ? nil : (bookID: id, offset: listeningPosition ?? browseOrigin ?? anchor)
            }
        clearContinuation()
        openingState = .closing(.init(reading: openingState.reading, progress: progress))
        opening.leave()
        monitorToken = UUID()
        saveTask?.cancel()
        monitorTask?.cancel()
        windowTask?.cancel()
        chapterTask?.cancel()
        annotationTask?.cancel()
        selectionTask?.cancel()
        selectionTask = nil
        cancelNavigation()
        pendingChapterAnchor = nil
        error = nil
        let task = Task {
            await openedTask?.value
            await flush()
            await StatisticsWriter.shared.drain()
        }
        leaveTask = task
        return task
    }

    func clearTransientState() {
        // Keep the presented panel's content stable until its dismissal ends.
        // The exit flag hides reader overlays immediately and blocks late work.
        resetBrowse()
        selectionStart = nil
        editor = nil
        navigation = nil
        chapterDraft = nil
    }

    func relinquishClosingBody() -> AsyncStream<Void>? {
        guard case .closing(let closing) = openingState else { return nil }
        let released = closing.reading?.lease.released
        openingState = .closing(.init(reading: nil, progress: nil))
        return released
    }

    /// Automatic refreshes/saves must not repeatedly interrupt a read-only session.
    /// Explicit editing actions keep their normal operation-specific error paths.
    func presentCompatibilityNotice(_ notice: String) {
        guard !isLeaving, !hasPresentedCompatibilityNotice, error == nil else { return }
        hasPresentedCompatibilityNotice = true
        error = notice
    }

    func reportAutomaticReadingError(_ error: Error) {
        if error is UserSyncCompatibilityError {
            presentCompatibilityNotice(ReaderMessages.error(error))
        } else {
            self.error = ReaderMessages.error(error)
        }
    }

    @discardableResult
    func synchronizeHistory() {
        history = updateReadingHistory(history: history, event: .synchronize(position: visibleHistoryPosition))
    }

    func refreshOutline() async {
        guard !isLeaving, let id = readingID else { return }
        await refreshWindow(id, at: anchor)
        refreshChapter(at: anchor, bookID: id)
    }

    func foreground() {
        guard !isLeaving, readingID != nil else { return }
        startMonitoring()
    }
}
