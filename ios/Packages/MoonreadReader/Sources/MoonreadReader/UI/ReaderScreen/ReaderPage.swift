import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI
import TipKit
import UIKit

private enum ReaderExitPhase { case reading, saving, ready, returned }

private struct ReaderRotorRequest: Equatable {
    let book: String
    let bytes: UInt64
    let revision: UInt64
    let marks: Int
}

public struct ReaderPage: View {
    let route: ReaderRoute
    let host: ReaderPageHost
    var openingRequest: OpeningRequest? = nil
    @State private var contentVisible = false
    @State private var completedOpeningID: UUID?
    let onExit: (String?, UInt64) -> Void
    @State private var reviewExitIsNormal = false
    @State private var session: ReaderSession
    @State var coverInformation: ReaderCoverInformation?
    @State private var coverRequest = UUID()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var sourceCurrent = false
    @State private var layoutStatus = ReadingLayoutStatus()
    private var isWide: Bool { horizontalSizeClass == .regular }
    @State private var controlsTipHeight: CGFloat = 0
    @State private var dockHeight: CGFloat = 220
    @State private var settingsPreview = ReadingPreviewSource.sample
    @State private var readerWidth: CGFloat = 390
    @State private var headerPlacement = ReadingHeaderPlacement()
    @State private var battery = ReaderBattery()
    @State private var exitPhase = ReaderExitPhase.reading
    @State private var storageExit: CheckedContinuation<Bool, Never>?
    @State private var navigationPresentation = NavigationPresentationState()
    @State private var toolSheetPresenter = ReaderToolSheet.Presenter()
    @State private var rotorStops = ReaderRotorStops()
    // Same View-owned storage; extensions only read the existing owner/binding values.
    var readerSession: ReaderSession { session }
    var readerTools: ReaderToolsModel { tools }
    var readerDockHeight: CGFloat { dockHeight }

    private var automatic: ReaderAutoReading? { session.autoReading }
    private var listening: ListeningSession? { session.activeListening }
    var toolSession: ReaderToolSession { session.toolsSession }
    private var tools: ReaderToolsModel { toolSession.tools }
    private var nativeHost: ReaderPresentationHost { toolSession.host }
    private var render: ReaderRenderSnapshot { toolSession.render }
    private var rendered: ReaderRenderSnapshot { nativeHost.node ?? render }
    var controlsVisible: Bool { rendered.controls }
    private var taskID: String? { rendered.taskID }
    private var isLibrary: Bool { rendered.taskID == "library" }
    private var isAI: Bool { rendered.taskID == "ai" }
    private var sheetPresented: Bool { nativeHost.token != nil }

    func sendTool(_ action: ReaderToolSession.Action, from context: ReaderActionContext? = nil) {
        switch action {
        case .startListening:
            // The listening sheet animates its detent change in UIKit.
            // An inherited SwiftUI transition can briefly draw both faces.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { toolSession.send(action, from: context) }
        default:
            withAnimation(MotionTokens.panel(reduced: reduceMotion)) { toolSession.send(action, from: context) }
        }
    }

    @State private var aiConversationID: String?
    @State private var aiMoonPosition: CGPoint?
    @State private var aiPresence = AIMoonPresence()
    private let compactHeaderHeight = ReadingTextMetrics.compactHeaderHeight
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dismiss) private var dismissReader
    @Environment(\.moonreadReduceMotion) var reduceMotion
    @Environment(\.theme) var theme

    public init(
        route: ReaderRoute, openingRequest: OpeningRequest? = nil, service: any ReaderDataAccess,
        launchEnvironment: LaunchEnvironment = .production,
        settingsStore: ReaderSettingsStore, host: ReaderPageHost,
        openSource: (@Sendable (SourceFile, ReaderOpenTrace?, @escaping @Sendable (Double?) -> Void) async throws -> ReadingLease)? = nil,
        onExit: @escaping (String?, UInt64) -> Void
    ) {
        self.route = route
        self.openingRequest = openingRequest
        self.host = host
        self.onExit = onExit
        _session = State(
            initialValue: ReaderSession(
                service: service, settingsStore: settingsStore, launchEnvironment: launchEnvironment, openSource: openSource))
    }

    func readingView(window: ReadingWindow, settings: ReaderSettings) -> some View {
        // Keep the representable (and its selection/pager) alive when the native
        // host changes size class; only its geometry input changes.
        GeometryReader { geometry in
            readingView(
                window: window, settings: settings,
                geometry: isWide ? ReadingContentGeometry(size: geometry.size) : nil
            )
            .overlay(alignment: .top) {
                if settings.showReadingInfo, let localHeader = headerPlacement.frame, !session.isLeaving, !readerNavigationVisible,
                    let book = session.book
                {
                    ReaderCompactHeader(
                        session: session, battery: battery, book: book, readerWidth: localHeader.width,
                        compactHeaderHeight: compactHeaderHeight, sharingExcerpt: sharingExcerpt,
                        showControls: { sendTool(.showChrome) }
                    )
                    .frame(width: localHeader.width, height: localHeader.height)
                    .position(x: localHeader.midX, y: localHeader.midY)
                    .opacity(navigationPresentation.isSuspended ? 0 : 1)
                }
            }
        }
        .ignoresSafeArea(.container)
        .overlay {
            if isWide, !layoutStatus.hasValidLayout {
                ReaderTitlePage(
                    title: session.book?.title ?? route.title, information: coverInformation,
                    contentSHA256: session.book?.readingKey.formalSHA256, renderCover: host.cover)
            }
        }
    }

    private func readingView(window: ReadingWindow, settings: ReaderSettings, geometry: ReadingContentGeometry?) -> some View {
        ReadingView(
            window: window, settings: settings, anchor: session.displayAnchor ?? session.anchor,
            openingID: session.opening.request?.id,
            requestWindow: { direction, keep in session.requestWindow(direction, retaining: keep) },
            dark: colorScheme == .dark, dynamicTypeSize: dynamicTypeSize,
            navigationRevision: session.navigationRevision,
            navigation: session.navigation,
            automaticTouchBegan: toolSession.automaticTouchBegan,
            automaticBodyTap: { wasRunning in
                switch automatic?.bodyTapAction(wasRunning: wasRunning) ?? .ordinary {
                case .pause:
                    sendTool(.showAutomaticControls)
                    return true
                case .resume:
                    requestAutomaticStart()
                    return true
                case .ordinary: return false
                }
            },
            showAutomaticControls: { sendTool(.showAutomaticControls) },
            endAutomaticReading: { sendTool(.endAutomatic) },
            didSelectText: host.didSelectText, annotationWitness: host.annotationWitness,
            readingSelectionChanged: { if $0 { sendTool(.selectionChanged) } },
            listening: listening, listeningUIActive: listeningBodyVisible, autoReading: automatic, viewportAccess: session.viewportAccess,
            annotations: session.annotations, bookmarkPositions: session.bookmarkPositions,
            rotorStops: rotorStops, navigateFromRotor: navigateFromRotor,
            keyboardNavigationEnabled: allowsKeyboardNavigation, openKeyboardTool: openKeyboardTool,
            focusRange: session.focusRange,
            selectionStart: session.selectionStart, selection: selectText,
            annotationsTapped: { sendTool(.open(.annotations($0))) },
            allowsBackGesture: allowsReaderBack,
            prepareInteractivePop: {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { navigationPresentation.prepareInteractivePop() }
            },
            endUnstartedInteractivePop: { navigationPresentation.endUnstartedInteractivePop() },
            allowsSelection: (taskID == nil && rendered.sourcePage == nil) && toolSession.editor == nil && session.noteEditorModel == nil,
            allowsChapterEditing: !session.incomplete,
            coverTitle: session.book?.title ?? route.title,
            coverInformation: coverInformation, renderCover: host.cover,
            showBookDetails: { openBookDetails() },
            showingCover: session.showingCover,
            coverChanged: { if !navigationPresentation.isSuspended { session.coverVisibilityChanged($0) } },
            brightnessChanged: { brightness in
                guard var value = session.settings else { return }
                value.brightness = brightness
                session.updateSettings(value)
            },
            orientationFailed: {
                guard var value = session.settings else { return }
                value.orientation = .system
                session.updateSettings(value)
                session.error = String(localized: "当前无法切换屏幕方向，已恢复跟随系统。")
            },
            bodyDisplayed: { session.bodyDidDisplay() },
            statisticsInteraction: { session.activity.interacted() },
            statisticsPresentationChanged: {
                [weak activity = session.activity, weak automatic, weak viewport = session.viewportAccess, weak toolSession] in
                activity?.sample()
                Task { @MainActor in toolSession?.sampleNativePresentation() }
                if automatic?.running == true, activity?.bodyReadable(through: viewport) != true { automatic?.pause() }
            },
            annotationChooserChanged: { choosingAnnotations = $0 },
            edgeChanged: { session.nearEdge = $0 },
            compactHeaderHeight: compactHeaderHeight,
            guideHeight: host.showsControlsTip && !controlsVisible ? controlsTipHeight : 0,
            contentGeometry: geometry, layoutStatus: layoutStatus,
            headerPositionChanged: { headerPlacement = $0 },
            controlsVisible: controlsVisible,
            toggleControls: toggleReadingControls,
            readingBegan: {
                sendTool(.endAutomatic)
                session.beganReadingInteraction()
                session.collapseContinuation()
                if controlsVisible { sendTool(.hideChrome) }
            },
            positionChanged: { offset, end in
                if !navigationPresentation.isSuspended { session.moved(to: offset, settled: end, userInitiated: false) }
            }
        )
        .allowsHitTesting(rendered.sourcePage == nil)
        .ignoresSafeArea(.container)
        .accessibilityIdentifier("readingContent")
        .modifier(ReaderImportDiagnosticStatus(complete: session.snapshot?.preparation.isComplete == true))
        .transition(.opacity)
    }

    private func toggleReadingControls() {
        guard taskID == nil, rendered.sourcePage == nil else { return }
        sendTool(.toggleChrome)
    }

    private var allowsReaderBack: Bool {
        exitPhase == .reading && !navigationPresentation.isSuspended
            && (taskID == nil && rendered.sourcePage == nil) && !rendered.expanded
            && !nativeHost.dismissing
            && session.editor == nil && session.error == nil && !session.navigating
    }

    private var rotorRequest: ReaderRotorRequest? {
        guard voiceOverEnabled, let id = session.readingID, let book = session.book, let window = session.window else { return nil }
        return ReaderRotorRequest(book: id, bytes: book.byteCount, revision: window.revision, marks: session.marksRevision)
    }

    private func loadRotorStops(_ request: ReaderRotorRequest?) async {
        guard let request else {
            rotorStops = ReaderRotorStops()
            return
        }
        async let chapters = try? session.service.chapterStructure(request.book)
        async let bookmarks = try? session.service.bookmarkPositions(request.book, start: 0, end: request.bytes)
        let stops = await ReaderRotorStops(
            chapters: chapters?.items.filter { $0.level > 0 }.map(\.startUtf8) ?? [],
            bookmarks: bookmarks ?? [])
        guard !Task.isCancelled, rotorRequest == request, !session.isLeaving else { return }
        rotorStops = stops
    }

    private func navigateFromRotor(_ offset: UInt64) -> Bool {
        guard allowsReaderBack, readerNativeReady, scenePhase == .active else { return false }
        sendTool(.navigate(.userJump(.init(start: offset, placement: .start, focusAccessibility: true))))
        return true
    }

    private var allowsKeyboardNavigation: Bool {
        allowsReaderBack && readerNativeReady && scenePhase == .active && rendered.compact != .search
            && toolSession.editor == nil && session.noteEditorModel == nil && excerptShare == nil
            && !session.viewportAccess.hasBlockingPresentation(allowingReaderAccessory: sheetPresented)
    }

    private func openKeyboardTool(_ tool: ReaderKeyboardTool) {
        guard allowsKeyboardNavigation else { return }
        switch tool {
        case .directory: sendTool(.open(.library(.listing(.chapters))))
        case .search: sendTool(.openSearch)
        case .back: dismissReader()
        }
    }

    private var navigableReader: some View {
        readerContent
    }

    /// Reading-time Moon notices for the conversation selected in this opening.
    private var moonAwareReader: some View {
        navigableReader
            .onChange(of: aiCurrentSnapshot, initial: true) { _, snapshot in
                aiPresence.observe(snapshot, chatOpen: isAI) { aiConversationID.map(host.aiProposes) ?? false }
                revealAIMoonNotice()
            }
            .onChange(of: isAI) { _, open in
                if open {
                    aiPresence.chatOpened()
                } else {
                    aiPresence.chatClosed()
                    revealAIMoonNotice()
                }
            }
            .onChange(of: host.aiAvailable) { _, available in
                if !available {
                    if isAI, let visit = render.visit { sendTool(.closeVisit(visit.id)) }
                    aiPresence.conceal()
                }
            }
            .onChange(of: aiNoticeAllowed) { _, allowed in
                if allowed { revealAIMoonNotice() } else { aiPresence.conceal() }
            }
            .task(id: aiPresence.shown?.id) {
                guard let shown = aiPresence.shown else { return }
                do { try await Task.sleep(for: shown.notice.duration) } catch { return }
                aiPresence.expire(shown.id)
            }
    }

    private var presentedReader: some View {
        return
            moonAwareReader
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if session.navigating && !sheetPresented && !session.isLeaving {
                    LoadingActivity(size: 32, waitingLabel: "正在定位").allowsHitTesting(false)
                }
            }
            .overlay { aiMoon }
            #if DEBUG
                .overlay(alignment: .bottomTrailing) {
                    if host.smokeEnabled, session.launchEnvironment.readerSettingsFixture == nil {
                        Button("测试批注") { selectText(start: 0, end: 3, action: .comment) }
                        .accessibilityIdentifier("smokeAddNote")
                    }
                }
            #endif
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                readerWidth = $0
            }
            // The keyboard belongs to the presented tools, never to the reading page.
            .ignoresSafeArea(.keyboard)
            .background(Color(uiColor: theme.paper))
            .toolbarVisibility(.hidden, for: .tabBar)
            // In an iPad window, hiding the status bar moves the traffic lights
            // into the desktop's still-visible clock and application name.
            .statusBarHidden(!readerNavigationVisible && !headerPlacement.keepsStatusBar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if host.showsControlsTip, !controlsVisible,
                    session.opening.phase == .reading, !session.isLeaving
                {
                    host.controlsTip().padding(.horizontal)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            controlsTipHeight = $0
                        }
                        .background(Color(uiColor: theme.paper)).accessibilityIdentifier("readerControlsTip")
                }
            }
            // The reader fills the container independently of navigation visibility.
            // Only the quiet chapter/time header is an overlay; navigation is native.
            .overlay(alignment: .top) {
                if session.settings?.showReadingInfo != false, !isWide, headerPlacement.frame == nil, !session.isLeaving,
                    !readerNavigationVisible, let book = session.book
                {
                    compactHeader(book: book)
                        .opacity(navigationPresentation.isSuspended ? 0 : 1)
                } else if session.settings?.showReadingInfo == false, sharingExcerpt, !readerNavigationVisible {
                    InlineTaskProgress(title: Text("正在准备分享"))
                        .font(.caption).padding(LayoutTokens.compact)
                        .background(Color(uiColor: theme.paper), in: .capsule)
                }
            }
            // The presentation has one identity. Routes change inside it, including
            // library, history and notes; they never dismiss and re-present the dock.
            .background {
                ReaderToolSheet(
                    presenter: toolSheetPresenter, configuration: toolSheetConfiguration,
                    dismissed: toolSheetDismissed
                )
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                if !session.isLeaving, session.selectionStart != nil {
                    HStack {
                        Text("跨页选取中").font(.caption)
                        Button("取消") { session.selectionStart = nil }
                    }
                    .padding(12).background(theme.floatingBackground(), in: .capsule).padding(.top, 26)
                }
            }
    }

    private var monitoredReader: some View {
        presentedReader
            .overlay(alignment: .bottom) {
                if !controlsVisible, taskID == nil, rendered.sourcePage == nil, !session.isLeaving,
                    session.opening.phase == .reading, !session.continuationCollapsed,
                    let message = session.continuationMessage
                {
                    continuationContent(message)
                        .padding(10)
                        .background(Color(uiColor: theme.surface), in: .rect(cornerRadius: 14))
                        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color(uiColor: theme.separator), lineWidth: 0.5) }
                        .padding(.horizontal, 16).padding(.bottom, 24)
                }
            }
            .allowsHitTesting(!session.isLeaving)
            .task {
                let tools = toolSession
                host.register(
                    session, openingRequest?.id,
                    ReaderEdits(
                        saving: { [weak session, weak tools] in
                            session?.noteEditorModel?.saving == true || session?.chapterDraft?.saving == true || tools?.savingDraft == true
                        },
                        unsaved: { [weak session, weak tools] in
                            session?.noteEditorModel?.hasUnsavedChanges == true || session?.chapterDraft?.hasUnsavedChanges == true
                                || tools?.hasUnsavedChanges == true
                        },
                        hasEditor: { [weak session, weak tools] in
                            session?.noteEditorModel != nil || tools?.hasEditableDraft == true
                        },
                        discard: { [weak session, weak tools] in
                            session?.editor = nil
                            session?.chapterDraft = nil
                            if let current = tools?.editor { tools?.finishEditing(current.id) }
                        }
                    ))
                session.bodyDisplayed = host.bodyDisplayed
                if coverInformation == nil {
                    if let metadata = openingRequest?.metadataHint {
                        coverInformation = .details(BookDetails(metadata: metadata, body: nil))
                    } else if let hint = openingRequest?.coverHint {
                        coverInformation = .hint(hint)
                    }
                }
                await session.open(route, request: openingRequest, preparedSource: host.takePreparedSource(openingRequest?.id))
            }
            .onChange(of: session.error) { _, error in
                if error != nil, let id = openingRequest?.id { host.openingFailed(id) }
            }
            .onChange(of: host.pendingSystemRead) { _, request in
                if request != nil { sendTool(.systemRequest) }
            }

            .onChange(of: session.opening.request?.id) { _, id in
                if let id, completedOpeningID == id { session.opening.settled(id, reason: "observedAppearance") }
            }
            .task(id: session.book?.readingKey.formalSHA256) {
                await loadCoverInformation()
                if statisticsReadable { session.systemReadingBecameReadable() }
            }
            .task(id: rotorRequest) { [request = rotorRequest] in await loadRotorStops(request) }
            .onReceive(NotificationCenter.default.publisher(for: .bookMetadataChanged).receive(on: DispatchQueue.main)) { _ in
                Task { await loadCoverInformation() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .cloudDataReceived).receive(on: DispatchQueue.main)) { _ in
                session.notesChanged()  // CloudSync also posts bookMetadataChanged once for this import.
            }
            .onReceive(NotificationCenter.default.publisher(for: .cloudReadingPositionsReceived).receive(on: DispatchQueue.main)) { _ in
                Task { await session.refreshSyncedContinuation() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readingContinuationInvalidated).receive(on: DispatchQueue.main)) { _ in
                session.stopListening()
                session.invalidateSyncedContinuation()
            }
            .onChange(of: statisticsVisibility, initial: true) { _, visibility in
                session.activity.update(visibility: visibility, preview: session.browseOrigin != nil)
                if statisticsReadable { session.systemReadingBecameReadable() }
            }
            .onChange(of: session.browseOrigin != nil) { _, preview in
                session.activity.update(visibility: statisticsVisibility, preview: preview)
            }
            .onReceive(NotificationCenter.default.publisher(for: .statisticsPreferencesChanged).receive(on: DispatchQueue.main)) { _ in
                Task { await session.activity.reloadPreferences() }
            }
    }

    private var presentationAwareReader: some View {
        monitoredReader
            .onAppear {
                synchronizeNativePresentation()
                contentVisible = true
                session.opening.visibility(true, active: scenePhase == .active)
                session.opening.reduceMotion(reduceMotion)
                battery.start()
                session.activity.update(visibility: statisticsVisibility, preview: session.browseOrigin != nil)
            }
            .onChange(of: sourceNavigation.tab) { _, _ in
                sendTool(.sourceChanged)
                synchronizeNativePresentation()
            }
            .onChange(of: automatic?.panelRequest) { _, _ in
                guard scenePhase == .active, !session.isLeaving, !sheetPresented,
                    !session.viewportAccess.hasBlockingPresentation(allowingReaderAccessory: false),
                    render.sourcePage == nil
                else { return }
                sendTool(.openAutomatic)
            }
            .onChange(of: session.opening.navigationSettled) { _, _ in synchronizeNativePresentation() }
            .onChange(of: sourceCurrent) { _, _ in synchronizeNativePresentation() }
            .onChange(of: nativeHost.phase) { _, _ in synchronizeNativePresentation() }
            .onChange(of: desiredPresentation, initial: true) { _, _ in synchronizeNativePresentation() }
            .onChange(of: render.context.revision) { _, _ in synchronizeNativePresentation() }
            .onChange(of: render.hasUndo) { _, _ in synchronizeNativePresentation() }
            .onChange(of: session.settings?.mode) { _, _ in
                if rendered.compact == .settings { synchronizeNativePresentation() }
            }
            .onChange(of: nativeHost.token?.id) { _, token in
                if token == nil {
                    synchronizeNativePresentation(animatePage: true)
                    startAutomaticAfterDismissal()
                }
            }
            .onChange(of: nativeHost.hasModalChild) { _, child in if !child { synchronizeNativePresentation() } }
            .onChange(of: session.opening.phase) { _, _ in synchronizeNativePresentation() }
            .onChange(of: theme.plan) { _, _ in synchronizeNativePresentation() }
    }

    private var lifecycleReader: some View {
        presentationAwareReader
            .onChange(of: resumeSource, initial: true) { _, source in
                if let id = openingRequest?.id { host.resumeSourceChanged(id, source) }
            }
            .onChange(of: session.readingID, initial: true) { _, bookID in
                guard let id = openingRequest?.id else { return }
                if let bookID {
                    host.storageReader(id, bookID) { await closeForStorage(id) }
                } else {
                    host.storageReader(id, nil) { false }
                }
            }
            .onChange(of: controlsVisible) { _, visible in
                if visible {
                    session.refreshBookmark()
                    host.didShowControls()
                }
            }
            .onChange(of: controlsVisible ? session.continuation?.token : nil) { _, token in
                if token != nil { session.collapseContinuation() }
            }
            .onChange(of: session.chapterDraft?.id) { _, id in
                if id != nil, let draft = session.chapterDraft {
                    toolSession.beginEditing(.chapter(draft), presenter: .readerTask)
                    session.chapterDraft = nil
                }
            }
            .onChange(of: session.editor?.presentationID) { _, _ in sendTool(.noteChanged(session.noteEditorModel)) }
            .onChange(of: undoCapsuleVisible, initial: true) { _, visible in tools.setUndoVisible(visible) }
            .onChange(of: reduceMotion) { _, value in session.opening.reduceMotion(value) }
            .onChange(of: listeningBodyVisible, initial: true) { _, visible in
                session.listeningUIActive = visible
                if visible {
                    if listening?.active != true, let offset = session.listeningPosition {
                        session.finishListeningPosition(offset, reveal: true)
                    } else {
                        session.followListeningPosition()
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                session.opening.visibility(contentVisible, active: phase == .active)
                if phase != .active { sendTool(.backgrounded) }
                guard !session.isLeaving else { return }
                if phase == .active {
                    battery.refresh()
                    session.foreground()
                } else if phase == .background {
                    BackgroundSave.perform(name: "保存阅读位置") { await session.flush() }
                } else {
                    Task { await session.flush() }
                }
            }
            .onDisappear {
                if let id = openingRequest?.id { host.resumeSourceChanged(id, nil) }
                sendTool(.backgrounded)
                contentVisible = false
                session.opening.visibility(false, active: false)
                session.activity.update(visibility: .init(body: false), preview: session.browseOrigin != nil)
                battery.stop()
                // Settings are pushed above the reader in the same navigation stack.
                // Only leaving its navigation destination ends the reading session.
                if session.isLeaving { completeReturning() }
            }
    }

    private var resumeSource: ReaderResumeSource? {
        guard contentVisible, sourceCurrent, sourceSelected, render.sourcePage == nil,
            !session.isLeaving, session.opening.contentReady, session.error == nil,
            case .source(let file) = route, let sha = session.book?.readingKey.formalSHA256,
            let scope = session.readingLease?.writeAdmission?.scope
        else { return nil }
        return ReaderResumeSource(fileID: file.id, sha: sha, scope: scope)
    }

    private var readingErrorPresented: Binding<Bool> {
        Binding(
            get: { !session.isLeaving && session.error != nil && session.book != nil },
            set: { if !$0 && !session.isLeaving { session.error = nil } })
    }

    private var sourceObserver: some View {
        NavigationTransitionObserver(
            openingID: session.opening.request?.id ?? openingRequest?.id, expectedDepth: sourceDepth,
            appeared: { id, reason in
                completedOpeningID = id
                session.opening.settled(id, reason: reason)
            },
            visibilityChanged: { visible in
                contentVisible = visible
                session.opening.visibility(visible, active: scenePhase == .active)
            },
            willLeave: { popping in
                if popping { navigationPresentation.begin(hasPresentation: sheetPresented) }
                if popping || render.sourcePage != nil || !sourceRoutePresent {
                    sourceCurrent = false
                    toolSheetPresenter.setSource(nil)
                }
                ReaderSceneDiagnostics.record(
                    "source.willLeave", enabled: session.launchEnvironment.readerEvents, opening: session.opening.request?.id,
                    fields: ["popping": popping])
            },
            completed: { popping, cancelled in
                if cancelled { sourceCurrent = true }
                ReaderSceneDiagnostics.record(
                    "source.completed", enabled: session.launchEnvironment.readerEvents, opening: session.opening.request?.id,
                    fields: ["popping": popping, "cancelled": cancelled])
                guard popping else { return }
                navigationPresentation.finish(cancelled: cancelled)
                if !cancelled, !sourceRoutePresent { completeReturning() }
            }, removed: { if !sourceRoutePresent { completeReturning() } },
            becameCurrent: { owner in
                toolSheetPresenter.setSource(owner)
                sourceCurrent = true
                synchronizeNativePresentation()
                ReaderSceneDiagnostics.record(
                    "source.current", enabled: session.launchEnvironment.readerEvents, opening: session.opening.request?.id)
            })
    }

    private var sourceReader: some View {
        lifecycleReader
            .background(sourceObserver)
            .navigationTitle(session.book?.title ?? route.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: navigationPresentation.revealsNavigation || !render.controls ? .title : nil)
            .toolbar {
                if sharingExcerpt && readerOwnsChrome && readerNavigationVisible && !navigationPresentation.revealsNavigation {
                    ToolbarItem(placement: .principal) {
                        InlineTaskProgress(title: Text("正在准备分享"))
                            .font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("小说详情", systemImage: "info.circle") { openBookDetails() }
                        .labelStyle(.iconOnly).toolbarGlyph()
                        .accessibilityIdentifier("readerBookDetails")
                }
            }
            .toolbarVisibility(readerOwnsChrome ? (readerNavigationVisible ? .visible : .hidden) : .automatic, for: .navigationBar)
            .navigationDestination(isPresented: sourcePageBinding(.settings)) {
                let visit = render.visit?.id
                host.settings(
                    .init(
                        settings: readingSettings, preview: settingsPreview, encoding: session.encodingLabel,
                        restartingEncoding: session.restartingEncoding, changeEncoding: changeEncoding,
                        editing: toolSession.settingsEditing, editorClosed: readerEditorClosed)
                )
                .environment(\.readerNativeToolScope, toolSession.nativeToolScope(for: render.context))
                .themeScope(theme)
                .preferredColorScheme(theme.scheme)
                .background(sourceToolReturn(visit))
            }
            .navigationDestination(isPresented: sourcePageBinding(.details)) {
                let visit = render.visit?.id
                // Like reading settings, the pushed page's UIKit chrome follows the reader appearance.
                host.details(detailsTarget) { if let visit { sendTool(.closeVisit(visit)) } }
                    .environment(\.readerNativeToolScope, toolSession.nativeToolScope(for: render.context))
                    .themeScope(theme).preferredColorScheme(theme.scheme).toolbarVisibility(.hidden, for: .tabBar)
                    .background(sourceToolReturn(visit))
            }
    }

    private func sourceToolReturn(_ visit: UUID?) -> some View {
        NavigationTransitionObserver(
            willLeave: { _ in },
            completed: { popping, cancelled in
                guard popping, !cancelled, let visit else { return }
                sendTool(.closeVisit(visit))
            }
        ).allowsHitTesting(false)
    }

    private var detailsTarget: ReaderDetailsTarget {
        if case .details(let target, _) = render.visit?.route { return target }
        return bookDetailsTarget
    }

    private func sourcePageBinding(_ destination: ReaderSourcePage) -> Binding<Bool> {
        let visit = render.visit?.id
        return Binding(
            get: { render.sourcePage == destination && !sheetPresented },
            set: { shown in
                if !shown, let visit, render.sourcePage == destination { sendTool(.closeVisit(visit)) }
            })
    }

    @State private var excerptShare: NoteSharePayload?
    @State private var sharingExcerpt = false
    @State private var choosingAnnotations = false
    @Environment(\.systemReadingRouter) private var systemReadingRouter
    public var body: some View {
        sourceReader
            .onChange(of: isLibrary) { old, new in
                if old && !new { tools.finishNoteSelection() }
            }
            .sheet(item: $excerptShare) { ShareSheet(files: $0.files, text: $0.text) }
            .modifier(SystemReadingConfirmation(active: !sheetPresented))
            .alert("阅读遇到问题", isPresented: readingErrorPresented) {
                Button("知道了", role: .cancel) { session.error = nil }
            } message: {
                Text(session.error ?? "")
            }
    }

    /// Where the Moon may appear at all: reading this book, with no task, panel or search on top.
    private var aiMoonAllowed: Bool {
        guard host.aiAvailable, case .formal? = session.book?.readingKey, !session.isLeaving else { return false }
        return taskID == nil && [.none, .progress, .browse, .search].contains(rendered.compact) && !rendered.expanded
    }
    /// Notices wait for a calm page: foreground, not navigating or selecting across pages.
    private var aiNoticeAllowed: Bool {
        aiMoonAllowed && scenePhase == .active && !session.navigating && session.selectionStart == nil
            && !navigationPresentation.isSuspended
    }
    @ViewBuilder private var aiMoon: some View {
        if aiMoonAllowed {
            let snapshot = aiCurrentSnapshot
            let pose = aiPresence.pose(live: snapshot?.pose ?? .idle)
            AIReadingMoon(
                pose: pose, label: snapshot?.running == true ? snapshot?.label ?? "" : pose.outcomeLabel,
                visible: controlsVisible || aiPresence.shown != nil,
                reservedBottom: sheetPresented ? dockHeight + 36 : 40, position: $aiMoonPosition
            ) {
                if let selection = session.viewportAccess.controller?.selectedSourceRange() {
                    session.readSelection(start: selection.0, end: selection.1) { openAI(selection: $0) }
                } else {
                    openAI()
                }
            }
        }
    }
    private func openAI(selection: TextRange? = nil) {
        guard host.aiAvailable, !session.isLeaving else { return }
        sendTool(.open(.ai(assistantContext(selection: selection))))
    }
    private func revealAIMoonNotice() {
        guard aiNoticeAllowed, let shown = aiPresence.reveal() else { return }
        let message: String
        switch shown.notice {
        case .working: return
        case .needsYou: message = String(localized: "月读助手正在等你确认")
        case .outcome(let pose): message = String(localized: "月读助手：\(pose.outcomeLabel)")
        }
        var announcement = AttributedString(message)
        announcement.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(announcement).post()
    }

    private var aiCurrentSnapshot: AIMoonSnapshot? { aiConversationID.flatMap(host.aiSnapshot) }

    private var statisticsVisibility: ReaderStatisticsVisibility {
        ReaderStatisticsVisibility(
            body: scenePhase == .active && !session.isLeaving && session.opening.phase == .reading && session.window != nil
                && !session.showingCover
                && !session.isLoading && !session.navigating && session.error == nil && listening?.running != true
                && !navigationPresentation.isSuspended && !controlsVisible && !rendered.expanded
                && ([.none, .progress, .browse, .search, .listening].contains(rendered.compact)) && taskID == nil
                && rendered.sourcePage == nil
                && toolSession.editor == nil,
            preparingExcerpt: sharingExcerpt, excerptPresented: excerptShare != nil,
            confirmationPresented: systemReadingRouter?.presentsConfirmation(active: !sheetPresented, editor: false) == true,
            choosingAnnotations: choosingAnnotations,
            readerAccessoryPresented: sheetPresented && nativeHost.phase == .confirmed
                && taskID == nil && rendered.sourcePage == nil
                && ([.none, .progress, .browse, .search].contains(rendered.compact)
                    || (rendered.compact == .listening && !rendered.expanded && listening?.running != true))
                && !rendered.expanded && !controlsVisible)
    }

    private var statisticsReadable: Bool {
        statisticsVisibility.isReadable(
            nativeTaskPresented: session.viewportAccess.hasBlockingPresentation(
                allowingReaderAccessory: statisticsVisibility.readerAccessoryPresented))
    }

    private func loadCoverInformation() async {
        guard let id = session.readingID else { return }
        guard let sha = session.book?.readingKey.formalSHA256 else { return }
        let request = UUID()
        coverRequest = request
        do {
            let next = try await session.service.details(bookID: id)
            guard !Task.isCancelled, coverRequest == request, session.readingID == id,
                session.book?.readingKey.formalSHA256 == sha
            else { return }
            coverInformation = .details(next)
        } catch { /* Keep the last successful value; failure is not a cover deletion. */  }
        listening?.updateCover(
            title: session.book?.title ?? route.title, sha: session.book?.readingKey.formalSHA256,
            author: coverInformation?.author, cover: coverInformation?.cover, service: session.service, renderCover: host.listeningCover)
    }

    private var bookDetailsTarget: ReaderDetailsTarget {
        if case let .source(file) = route {
            return ReaderDetailsTarget(
                target: session.readingID.map { .cached(bookId: $0) } ?? .file(fileId: file.id),
                title: file.title, fileID: file.id)
        }
        let target: BookTarget =
            switch route {
            case .book(let id): .cached(bookId: session.readingID ?? id.value)
            case .source(let file): .file(fileId: file.id)
            }
        return ReaderDetailsTarget(target: target, title: session.book?.title ?? route.title, fileID: nil)
    }

    private var desiredPresentation: ReaderPresentationTarget {
        guard !session.isLeaving, exitPhase == .reading, !navigationPresentation.isSuspended else { return .none }
        return render.target
    }
    private var sourceNavigation: ReaderSourceNavigation {
        host.source(openingRequest?.id ?? session.opening.request?.id)
    }
    private var sourceDepth: Int? { sourceNavigation.depth }
    private var sourceSelected: Bool { sourceNavigation.selected }
    private var sourceRoutePresent: Bool { sourceNavigation.containsReader }
    private var readerNativeReady: Bool {
        sourceRoutePresent && sourceSelected && sourceCurrent && session.opening.navigationSettled && render.sourcePage == nil
            && !navigationPresentation.isSuspended && !session.isLeaving
    }

    private var listeningBodyVisible: Bool {
        scenePhase == .active && sourceCurrent && sourceSelected && render.sourcePage == nil
            && !navigationPresentation.isSuspended && !session.isLeaving
    }

    private var toolSheetConfiguration: ReaderToolSheet.Configuration? {
        guard let token = nativeHost.token else { return nil }
        let snapshot = rendered
        let context = snapshot.context
        let scope = toolSession.nativeToolScope(for: context)
        let listeningTransition = toolSession.listeningPanelTransition(for: token)
        let keepsPlayback: Bool = if case .stopping = listeningTransition { true } else { false }
        let showsPlayback = keepsPlayback || listening?.active == true
        let locating = session.navigating && !session.isLeaving
        let presentsChapters = if case .library(.listing(.chapters)) = snapshot.visit?.route { true } else { false }
        let browsing = snapshot.compact == .browse || snapshot.showsBrowseHistory
        let compactChrome = snapshot.visit?.resume.destination.chrome == .visible || snapshot.controls
        let pairedSearch = snapshot.compact == .search && session.browseOrigin != nil
        let face = ReaderToolSheet.CompactFace(content: snapshot.compact, hasSearchPreview: pairedSearch)
        let showsFooterTools =
            session.book != nil
            && (compactChrome || snapshot.compact == .automatic || (snapshot.compact == .listening && !showsPlayback))
        let mode: ReaderToolDetents.Mode =
            switch snapshot.taskID {
            case "ai": .resizableTask
            case "annotationDetails": .annotation
            case .some: .task
            case nil:
                if browsing {
                    .browse(hasHistory: session.history.canShowList || snapshot.showsBrowseHistory)
                } else {
                    switch snapshot.compact {
                    case .search: .search
                    case .automatic: .expanded
                    case .listening:
                        if case .listeningSettings(_, .voices) = snapshot.visit?.route {
                            .listening(voices: true, hasTools: showsPlayback)
                        } else {
                            .listening(voices: false, hasTools: showsPlayback)
                        }
                    default: .compact
                    }
                }
            }
        let playback =
            snapshot.compact == .listening
            ? ReaderToolSheet.Listening(
                active: showsPlayback, standalone: showsPlayback && !showsFooterTools,
                transition: listeningTransition, completeStart: { toolSession.completeListeningStart($0) })
            : nil
        let standardTools =
            snapshot.compact.usesHorizontalTools && !toolSheetPresenter.usesTightLayout && !toolSheetPresenter.usesCoverQuickTools
        return .init(
            token: token, scope: scope, face: face, coverLimit: toolSheetPresenter.coverLimit, mode: mode,
            showsGrabber: !(mode == .compact && standardTools),
            expanded: snapshot.expanded || (mode == .resizableTask && snapshot.visit?.id == toolSession.largeAssistantVisit),
            showsTools: showsFooterTools, reduceMotion: reduceMotion,
            content: { keepsStartControls, withFooter in
                let tight = snapshot.compact.usesHorizontalTools && toolSheetPresenter.usesTightLayout
                // The footer supplies the common gap. Only standalone settings need extra space.
                let extraSettingsGap =
                    standardTools && snapshot.compact == .settings
                    ? LayoutTokens.content - LayoutTokens.compact : 0
                let content = VStack(spacing: 0) {
                    bottomDock(snapshot, listeningTransition: listeningTransition, keepsStartControls: keepsStartControls)
                        .transaction { $0.animation = nil }
                        .id(face)
                    if withFooter, session.incomplete {
                        importStatus.padding(.horizontal, 24).padding(.top, LayoutTokens.compact).padding(.bottom, 18)
                    }
                }
                .padding(.top, tight ? 12 : withFooter && !pairedSearch ? LayoutTokens.content : 14)
                .padding(.bottom, withFooter ? extraSettingsGap : pairedSearch ? 2 : 10)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                return AnyView(toolEnvironment(content))
            },
            footer: { withTools in
                let tight = snapshot.compact.usesHorizontalTools && toolSheetPresenter.usesTightLayout
                let gap: CGFloat = tight ? 4 : LayoutTokens.compact
                let footer = VStack(spacing: 0) {
                    if withTools, session.book != nil {
                        bottomControls(snapshot, tight: tight)
                            .padding(.top, pairedSearch ? 0 : gap)
                            .padding(.bottom, gap)
                    }
                }
                .frame(maxWidth: .infinity)
                .transaction { $0.animation = nil }
                return AnyView(toolEnvironment(footer))
            },
            details: { presentation in
                let content = toolDetails(
                    snapshot, presentation: presentation, locatingInChapters: locating && presentsChapters
                )
                .environment(\.readerNativeToolScope, scope)
                .environment(\.systemReadingRouter, systemReadingRouter)
                .background(ReaderModalChildProbe(host: nativeHost))
                .overlay {
                    if locating && !presentsChapters { LoadingActivity(size: 24, waitingLabel: "正在定位").allowsHitTesting(false) }
                }
                return AnyView(toolEnvironment(content))
            },
            listening: playback, background: theme.surface, scheme: theme.scheme == .dark ? .dark : .light,
            inputEnabled: nativeHost.input(for: render.context).enabled,
            allowsDismissal: snapshot.compact == .automatic || snapshot.compact == .listening || snapshot.taskID != nil
                || session.browseOrigin == nil,
            dismissing: nativeHost.dismissing, confirmed: { sendTool(.nativeConfirmed($0)) },
            selected: { selection in
                guard toolSession.acceptsNativeInput(token, generation: context.revision) else { return }
                if let visit = snapshot.visit, mode == .resizableTask {
                    toolSession.assistantResized(visit: visit.id, large: selection == .large)
                } else if let visit = snapshot.visit, mode == .task, selection == ReaderToolDetents.compact {
                    sendTool(.closeVisit(visit.id), from: context)
                } else if mode.hasToolsTier {
                    let tools = selection == ReaderToolDetents.tools
                    if tools || selection == ReaderToolDetents.compact {
                        if snapshot.expanded || showsFooterTools != tools {
                            sendTool(.selectCompactTier(tools), from: context)
                        }
                    } else if !snapshot.expanded {
                        sendTool(browsing ? .expandBrowseHistory : .expand, from: context)
                    }
                } else if snapshot.canExpand {
                    let expanded = selection != ReaderToolDetents.compact
                    if expanded != snapshot.expanded { sendTool(expanded ? .expand : .collapse, from: context) }
                }
            },
            voiceNavigationReturned: { sendTool(.showVoices(false), from: context) },
            compactHeightChanged: { height in
                if abs(dockHeight - height) > 1 { dockHeight = height }
            })
    }

    private func toolEnvironment<Content: View>(_ content: Content) -> some View {
        content.themeScope(theme).dynamicTypeSize(dynamicTypeSize)
            .environment(\.locale, locale)
            .environment(\.moonreadReduceMotion, reduceMotion)
    }

    @ViewBuilder private func toolDetails(
        _ snapshot: ReaderRenderSnapshot, presentation: ReaderToolSheet.Details, locatingInChapters: Bool
    ) -> some View {
        let context = snapshot.context
        if let taskID = snapshot.taskID {
            ReaderTaskContent(
                host: host, visit: snapshot.visit, session: session, tools: tools, toolSession: toolSession,
                locatingInChapters: locatingInChapters,
                aiConversationID: $aiConversationID, openingIsActive: { exitPhase == .reading && !session.isLeaving },
                closeTask: { if let visit = snapshot.visit { sendTool(.closeVisit(visit.id), from: context) } },
                measureAnnotations: presentation.measureAnnotations,
                navigate: { start, end, placement, history in
                    navigate(start, end: end, placement: placement, historyID: history, from: context)
                },
                edit: { if toolSession.accepts(context) { editFromLibrary($0) } }, editorClosed: readerEditorClosed
            )
            .environment(\.readerTaskReady, presentation.readyForInput)
            .id(taskID)
        } else if snapshot.compact == .listening, !snapshot.showsBrowseHistory, let player = listening {
            ReaderListeningDetails(
                player: player,
                controls: listeningContent(
                    player, snapshot: snapshot, expanded: true, keepsStartControls: presentation.keepsStartControls),
                voices: presentation.voices, readyForInput: presentation.readyForInput, theme: theme,
                close: { sendTool(.collapse, from: context) },
                goBackFromVoices: { sendTool(.showVoices(false), from: context) },
                choose: { sendTool(.chooseVoice($0), from: context) },
                preview: { sendTool(.previewVoice($0), from: context) }, measure: presentation.measureListening,
                voicePageVisible: presentation.voicePageVisible)
        } else {
            switch snapshot.visit?.route {
            case .automaticSettings(let auto):
                ScrollView { automaticContent(auto, snapshot: snapshot, expanded: true) }.scrollBounceBehavior(.basedOnSize)
            case .search:
                searchContent(snapshot, details: true, readyForInput: presentation.readyForInput)
            case .browseHistory:
                ReaderHistorySheet(
                    session: session, navigate: { navigate($0, historyID: $1, from: context) },
                    close: { sendTool(.collapse, from: context) })
            default:
                EmptyView()
            }
        }
    }

    private func toolSheetDismissed(_ token: ReaderHostToken, _ interactive: Bool) {
        if interactive { sendTool(.nativeClose(token)) }
        presentationDismissed(token)
    }

    private func presentationDismissed(_ token: ReaderHostToken?) {
        guard let token, nativeHost.token?.id == token.id else { return }
        sendTool(.nativeDismissed(token))
        if navigationPresentation.presentationDismissed(), exitPhase != .reading {
            finishReturning()
            return
        }
        guard exitPhase == .reading else {
            finishReturning()
            return
        }
        synchronizeNativePresentation(animatePage: true)
    }

    private func completeReturning() {
        guard exitPhase == .reading else { return }
        navigationPresentation.begin(hasPresentation: sheetPresented)
        exitPhase = .saving
        reviewExitIsNormal = session.error == nil && session.book != nil
        let saved = session.leave()
        host.unregister(session)
        Task {
            await saved.value
            exitPhase = .ready
            finishReturning()
        }
    }

    private func finishReturning() {
        guard exitPhase == .ready, !sheetPresented || (storageExit != nil && !sourceSelected) else { return }
        aiConversationID = nil
        exitPhase = .returned
        session.clearTransientState()
        if let id = openingRequest?.id {
            host.storageReader(id, nil) { false }
            if let storageExit {
                self.storageExit = nil
                let saved = session.error == nil
                let released = session.relinquishClosingBody()
                host.removeReader(id)
                Task {
                    if let released { for await _ in released {} }
                    storageExit.resume(returning: saved)
                }
            }
        }
        onExit(
            session.error, reviewExitIsNormal && StatisticsWriter.shared.error == nil ? session.activity.effectiveReadingMilliseconds : 0)
    }

    private func closeForStorage(_ id: UUID) async -> Bool {
        guard exitPhase == .reading, host.source(id).containsReader else { return false }
        return await withCheckedContinuation { continuation in
            storageExit = continuation
            completeReturning()
        }
    }

    private var undoCapsuleVisible: Bool {
        guard !session.isLeaving, !navigationPresentation.isSuspended, scenePhase == .active, session.editor == nil else { return false }
        guard sheetPresented, !nativeHost.dismissing else { return false }
        if taskID == "annotationDetails" { return true }
        return taskID == nil && !rendered.expanded && rendered.compact != .settings
    }

    func openBookDetails(from context: ReaderActionContext? = nil) {
        guard context.map(toolSession.accepts) != false else { return }
        session.activity.update(visibility: .init(body: false), preview: session.browseOrigin != nil)
        sendTool(.openDetails(bookDetailsTarget), from: context)
    }

    func openFullSettings(from context: ReaderActionContext) {
        if let window = session.window {
            var marks = session.annotations.map { ReadingPreviewSource.Mark(start: $0.startUtf8, end: $0.endUtf8) }
            if let focus = session.focusRange { marks.append(.init(start: focus.startUtf8, end: focus.endUtf8, search: true)) }
            settingsPreview = ReadingPreviewSource(window: window, anchor: session.anchor, title: session.book?.title ?? "", marks: marks)
        }
        sendTool(.open(.settings(.main)), from: context)
    }

    private func selectText(start: UInt64, end: UInt64, action: ReaderSelectionAction) {
        if action == .listenFromSelection {
            sendTool(.startListening(fromSelection: start))
            return
        }
        if action != .shareExcerpt { session.beganReadingInteraction() }
        guard action == .search || action == .copy || action == .shareExcerpt else {
            session.selectText(start: start, end: end, action: action)
            return
        }
        guard !session.isLeaving, let id = session.readingID else { return }
        if action == .shareExcerpt {
            guard !sharingExcerpt, excerptShare == nil else { return }
            sharingExcerpt = true
        }
        session.readSelection(
            start: start, end: end,
            finished: {
                if action == .shareExcerpt { sharingExcerpt = false }
            }
        ) { range in
            if action == .copy {
                UIPasteboard.general.string = range.text
                return
            }
            if action == .shareExcerpt {
                do {
                    let text = try await session.service.shareExcerpt(id, range: range)
                    guard !Task.isCancelled, !session.isLeaving, session.readingID == id else { return }
                    excerptShare = NoteSharePayload(text: text)
                } catch { session.error = ReaderMessages.error(error) }
                return
            }
            await tools.prepare(bookID: id, currentChapter: 0, library: false)
            guard !Task.isCancelled, !session.isLeaving, session.readingID == id else { return }
            tools.regex = false
            tools.query = range.text.trimmingCharacters(in: .whitespacesAndNewlines)
            sendTool(.openSearch)
            tools.startSearch()
        }
    }

    private func compactHeader(book: BookInfo) -> some View {
        ReaderCompactHeader(
            session: session, battery: battery, book: book, readerWidth: readerWidth,
            compactHeaderHeight: compactHeaderHeight, sharingExcerpt: sharingExcerpt,
            showControls: { sendTool(.showChrome) })
    }
    private var readerOwnsChrome: Bool {
        // Keep the outgoing reader in charge of the shared bar during interactive pop.
        navigationPresentation.revealsNavigation
            || (sourceSelected && sourceCurrent && render.sourcePage == nil && !session.isLeaving)
    }
    private var readerNavigationVisible: Bool {
        !session.isLeaving
            && (navigationPresentation.revealsNavigation
                || (!navigationPresentation.isSuspended && (render.controls || session.window == nil)))
    }

    private var readingSettings: Binding<ReaderSettings> {
        Binding(get: { session.settings ?? defaultReaderSettings() }, set: session.updateSettings)
    }

    private func bottomDock(
        _ snapshot: ReaderRenderSnapshot, listeningTransition: ReaderListeningPanelTransition?,
        keepsStartControls: Bool
    ) -> some View {
        let context = snapshot.context
        let keepsProgress =
            (snapshot.compact == .settings || snapshot.compact == .more)
            && toolSheetPresenter.usesCoverQuickTools && toolSession.canShowProgressInQuickTools
        return VStack(spacing: keepsProgress && toolSheetPresenter.usesTightLayout ? 4 : LayoutTokens.compact) {
            if host.showsSelectionTip, snapshot.controls {
                host.selectionTip().accessibilityIdentifier("readerSelectionTip")
            }
            switch snapshot.compact {
            case .listening:
                if let listening {
                    let frozen: ReaderListeningCompactState? =
                        if case .stopping(let playback, _) = listeningTransition {
                            playback
                        } else { nil }
                    if !keepsStartControls, frozen != nil || listening.active {
                        ReaderListeningCompact(
                            session: listening, frozen: frozen, expand: { sendTool(.expand, from: context) },
                            resume: { sendTool(.startListening(), from: context) },
                            pause: { sendTool(.pauseListening, from: context) }, stop: { sendTool(.stopListening, from: context) },
                            skip: { sendTool(.skipListening($0), from: context) }
                        ) {
                            listeningPositionActions(snapshot, transition: listeningTransition)
                        }
                    } else {
                        listeningContent(listening, snapshot: snapshot, expanded: false, keepsStartControls: keepsStartControls)
                    }
                }
            case .automatic:
                if let automatic { automaticContent(automatic, snapshot: snapshot, expanded: false) }
            case .settings:
                ReaderQuickSettings(
                    settings: readingSettings, showMore: { openFullSettings(from: context) },
                    paletteChoices: host.quickPaletteChoices(), keepsProgress: keepsProgress,
                    usesTightLayout: toolSheetPresenter.usesTightLayout)
            case .more:
                moreContent(snapshot, tight: toolSheetPresenter.usesTightLayout)
            case .search:
                searchContent(snapshot, details: false)
            case .browse:
                browsePanel(snapshot)
            case .progress, .none:
                EmptyView()
            }
            if snapshot.compact == .progress, snapshot.controls, !session.isLeaving, let message = session.continuationMessage {
                continuationContent(message, from: context)
                    .padding(.horizontal, LayoutTokens.page)
            } else if snapshot.compact == .progress || keepsProgress {
                ReaderProgressControls(session: session, usesTightLayout: toolSheetPresenter.usesTightLayout) { offset in
                    navigate(offset, from: context)
                }
            }
            if snapshot.compact != .settings, tools.deletedIDs != nil { undoCapsule }
        }
    }

    @ViewBuilder private func listeningPositionActions(_ snapshot: ReaderRenderSnapshot, transition: ReaderListeningPanelTransition?)
        -> some View
    {
        let frozen: (ReaderListeningCompactState, Bool)? =
            if case .stopping(let playback, let browsing) = transition {
                (playback, browsing)
            } else { nil }
        if frozen?.1 ?? session.showsReturnToListening {
            Button {
                sendTool(.returnToSpeech, from: snapshot.context)
            } label: {
                Label("回到朗读处", systemImage: "scope").foregroundStyle(Color(uiColor: theme.accent))
                    .frame(maxWidth: .infinity, minHeight: LayoutTokens.hit, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).font(.subheadline)
            .disabled(frozen == nil && (session.navigating || listening?.phase == .preparing))
            .accessibilityIdentifier("returnToSpeech")
        }
    }

    private func listeningContent(
        _ player: ListeningSession, snapshot: ReaderRenderSnapshot, expanded: Bool,
        keepsStartControls: Bool = false
    ) -> ReaderListeningContent {
        let context = snapshot.context
        return ReaderListeningContent(
            session: player, showsHeader: !expanded, navigatesToVoices: expanded,
            retainsStartControls: keepsStartControls,
            canStart: session.opening.phase == .reading && session.window != nil && !session.isLoading
                && !session.isLeaving && !session.navigating && session.error == nil,
            openVoices: {
                sendTool(.expand, from: context)
                sendTool(.showVoices(true))
            },
            close: { sendTool(expanded ? .collapse : .hideAccessory, from: context) },
            start: { sendTool(.startListening(), from: context) },
            pause: { sendTool(.pauseListening, from: context) }, stop: { sendTool(.stopListening, from: context) },
            updateRate: { sendTool(.rate($0), from: context) }, updateTimer: { sendTool(.timer($0), from: context) })
    }

    private func requestAutomaticStart() {
        sendTool(.startAutomatic)
        if nativeHost.token == nil { startAutomaticAfterDismissal() }
    }
    private func startAutomaticAfterDismissal() {
        guard automatic?.pendingStart != nil else { return }
        session.activity.update(visibility: statisticsVisibility, preview: session.browseOrigin != nil)
        sendTool(.startAutomaticAfterRelease(scenePhase == .active && readerNativeReady))
    }

    func changeEncoding(_ encoding: String?) { sendTool(.encode(encoding)) }

    private func synchronizeNativePresentation(animatePage: Bool = false) {
        let update = {
            let desired = desiredPresentation
            let opening = toolSession.opening
            let page = desired == .details || desired == .settings
            // Release the tool sheet before pushing on the source stack.
            let toolTarget: ReaderPresentationTarget = page || !readerNativeReady ? .none : desired
            let leaving = session.isLeaving || exitPhase != .reading || navigationPresentation.isSuspended
            nativeHost.update(
                toolTarget == .dock ? render : nil,
                cause: leaving ? .leaveReader : page ? .replaceContainer : .toolClosed, force: leaving)
            toolSheetPresenter.project(toolSheetConfiguration, dismissed: toolSheetDismissed)
            ReaderSceneDiagnostics.record(
                "presentation.project", enabled: session.launchEnvironment.readerEvents, opening: opening,
                fields: [
                    "sourceTab": sourceNavigation.tab, "sourceCurrent": sourceCurrent,
                    "sourceRouteCount": sourceNavigation.routeCount, "sourcePage": String(describing: render.sourcePage),
                    "navigationSettled": session.opening.navigationSettled, "location": String(describing: render.compact),
                    "desired": String(describing: desired), "toolRequested": String(describing: nativeHost.showing),
                    "toolPhase": nativeHost.phase.rawValue, "token": nativeHost.token?.id.uuidString ?? "none",
                ])
        }
        if animatePage, desiredPresentation == .settings || desiredPresentation == .details {
            withAnimation(reduceMotion ? nil : .default, update)
        } else {
            update()
        }
    }
    private func readerEditorClosed() { synchronizeNativePresentation() }

    func navigate(
        _ start: UInt64, end: UInt64? = nil, placement: ReadingTargetPlacement = .start,
        obstruction: CGFloat = 0, historyID: String? = nil, from context: ReaderActionContext
    ) {
        let target = ReaderReadingTarget(
            start: start, end: end, placement: placement,
            bottomObstruction: obstruction, historyID: historyID)
        sendTool(.navigate(.userJump(target)), from: context)
    }

    private func editFromLibrary(_ mark: ReaderMark) {
        guard !session.isLeaving else { return }
        session.openAnnotation(mark.id)
    }

}
