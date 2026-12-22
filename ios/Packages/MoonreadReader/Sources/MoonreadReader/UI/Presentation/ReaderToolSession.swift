import AVFoundation
import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI
import UIKit

enum ReaderListeningPanelTransition {
    case starting(id: UUID, fromDetails: Bool)
    case stopping(ReaderListeningCompactState, showsReturn: Bool)
}

@MainActor @Observable final class ReaderToolSession {
    enum Action {
        case showChrome, hideChrome, toggleChrome
        case quick(ReaderQuickTool)
        case open(ReaderToolRoute)
        case openMoreList(ReaderMoreList)
        case openDetails(ReaderDetailsTarget)
        case openSearch, openListening, openAutomatic
        case expand, collapse, selectCompactTier(Bool), expandBrowseHistory, endSearch, hideAccessory
        case closeVisit(UUID)
        case noteChanged(NoteEditorModel?)
        case showVoices(Bool)
        case startListening(fromSelection: UInt64? = nil)
        case pauseListening, stopListening
        case skipListening(ReadingDirection)
        case startAutomatic, pauseAutomatic, showAutomaticControls, endAutomatic
        case systemRequest, sourceChanged, backgrounded
        case encode(String?)
        case navigate(ReaderNavigationIntent)
        case returnToSpeech, returnToPreview, continueHere
        case manualInteraction, selectionChanged, ordinaryEdit
        case remote(ListeningSession, ListeningCommand)
        case startAutomaticAfterRelease(Bool)
        case rate(Float), timer(Int), chooseVoice(AVSpeechSynthesisVoice), previewVoice(AVSpeechSynthesisVoice)
        case finishedBrowse(ReaderActionContext)
        case nativeConfirmed(ReaderHostToken), nativeDismissed(ReaderHostToken), nativeClose(ReaderHostToken)
    }

    @ObservationIgnored weak var reader: ReaderSession?
    private(set) var tools: ReaderToolsModel
    private(set) var intent: ReaderSurfaceIntent = .reading(.hidden)
    private(set) var revision: UInt64 = 0
    private(set) var opening = UUID()
    private var valid = true
    private struct AssistantReturn {
        let passage: ReaderPassageContext
        let large: Bool
    }
    private var assistantReturn: AssistantReturn?
    @ObservationIgnored private(set) var largeAssistantVisit: UUID?

    func assistantResized(visit: UUID, large: Bool) {
        guard render.visit?.id == visit, render.taskID == "ai" else { return }
        largeAssistantVisit = large ? visit : nil
    }
    private var nativeListeningFacts = ReaderNativeListeningFacts.clear
    private var listeningPanel: (hostID: UUID, transition: ReaderListeningPanelTransition)?
    let host = ReaderPresentationHost()
    let libraryEditing = ReaderLibraryEditing()
    private(set) var settingsEditing = ReadingSettingsEditing()

    init(reader: ReaderSession?, service: any ReaderDataAccess) {
        self.reader = reader
        self.tools = ReaderToolsModel(service: service)
        libraryEditing.readerTools = self
        settingsEditing.readerTools = self
    }

    var render: ReaderRenderSnapshot {
        let visit: UUID? = if case .tool(let visit) = intent { visit.id } else { nil }
        return ReaderRenderSnapshot(
            intent: intent, context: .init(opening: opening, visit: visit, revision: revision),
            hasUndo: tools.deletedIDs != nil)
    }
    var editor: ReaderEditSession? { render.editor }
    var canShowProgressInQuickTools: Bool {
        guard case .quick = intent, case .accessory(.progress, _) = resolveResume(.reader(.visible)) else { return false }
        return reader?.continuationMessage == nil
    }
    var settingsPreviewPresented: Bool {
        switch render.visit?.route {
        case .settings(.preview), .settings(.palette(_, fromPreview: true)): true
        default: false
        }
    }
    var listeningVoicesPresented: Bool {
        if case .listeningSettings(_, .voices) = render.visit?.route { return true }
        return false
    }

    func beginOpening(_ id: UUID) {
        guard id != opening else { return }
        tools.leave()
        tools = ReaderToolsModel(service: tools.service)
        settingsEditing = ReadingSettingsEditing()
        settingsEditing.readerTools = self
        opening = id
        assistantReturn = nil
        valid = true
        nativeListeningFacts = .clear
        listeningPanel = nil
        publish(.reading(.hidden))
    }

    func invalidateOpening() {
        valid = false
        assistantReturn = nil
        tools.leave()
        publish(.reading(.hidden))
    }

    private func publish(_ next: ReaderSurfaceIntent) {
        intent = next
        revision &+= 1
        if case .starting = listeningPanel?.transition, render.compact != .listening {
            listeningPanel = nil
        }
    }

    func listeningPanelTransition(for token: ReaderHostToken?) -> ReaderListeningPanelTransition? {
        guard let listeningPanel, token?.id == listeningPanel.hostID else { return nil }
        return listeningPanel.transition
    }

    func completeListeningStart(_ id: UUID) {
        guard case .starting(let active, _) = listeningPanel?.transition, active == id else { return }
        listeningPanel = nil
    }

    func listeningEndedDuringBrowse() {
        guard render.compact == .browse, reader?.browseOrigin == nil else { return }
        publish(resolveResume(.reader(.hidden)))
    }

    func send(_ action: Action, from context: ReaderActionContext? = nil) {
        if case .nativeDismissed(let token) = action {
            if host.completed(token) {
                if token.id == listeningPanel?.hostID, case .starting = listeningPanel?.transition {
                    listeningPanel = nil
                }
                sampleNativePresentation()
            }
            return
        }
        guard valid, reader?.isLeaving != true, context.map(accepts) != false else { return }
        switch action {
        case .showChrome:
            showChrome()
        case .hideChrome:
            hideChrome()
        case .toggleChrome:
            // A second body tap must not revoke a sheet that UIKit is still
            // presenting, or reopen it before the dismissal callback.
            guard host.phase == .released || host.phase == .confirmed else { return }
            if render.controls { hideChrome() } else { showChrome() }
        case .quick(let tool):
            if case .quick(let current) = intent, current == tool {
                closeQuick(chrome: .visible)
            } else {
                guard editor == nil, reader?.noteEditorModel == nil else { return }
                switch tool {
                case .more: reader?.autoReading?.pause()
                case .settings: reader?.autoReading?.end()
                }
                publish(.quick(tool))
            }
        case .open(let route):
            if case .history = route {
                open(route, returnTo: .reader(render.controls ? .visible : .hidden))
            } else {
                open(route)
            }
        case .openMoreList(let list):
            guard case .quick(.more) = intent else { return }
            open(list.route, returnTo: .more)
        case .openDetails(let target):
            let resume: ReaderResume =
                switch intent {
                case .quick(let tool): .quick(tool)
                case .reading(let chrome), .accessory(_, let chrome): .reader(chrome)
                case .tool: .reader(.hidden)
                }
            open(.details(target, returningTo: resume))
        case .openSearch:
            open(.search(tools), returnTo: .reader(render.controls ? .visible : .hidden))
        case .openListening:
            guard let reader else { return }
            tools.stopSearch()
            if reader.browseOrigin != nil, reader.activeListening?.active == true {
                finishPositionAction(.returnToPreview)
                return
            }
            publish(.accessory(.listening(reader.selectListening()), .hidden))
        case .openAutomatic:
            guard let reader else { return }
            let automatic = reader.selectAutomaticReading()
            automatic.pause()
            tools.stopSearch()
            publish(.accessory(.automatic(automatic), .hidden))
        case .expand:
            expand()
        case .collapse:
            collapse()
        case .selectCompactTier(let tools):
            let chrome: ReaderChrome = tools ? .visible : .hidden
            if case .accessory(let accessory, _) = intent {
                publish(.accessory(accessory, chrome))
            } else {
                collapse(to: chrome)
            }
        case .expandBrowseHistory:
            guard case .accessory(.browse(let origin), _) = intent, reader?.history.canShowList == true else { return }
            replace(.browseHistory(origin), returnTo: .reader(.visible))
        case .closeVisit(let id):
            if let visit = render.visit, visit.id == id { finish(visit) }
        case .endSearch:
            guard render.compact == .search else { return }
            tools.stopSearch()
            publish(resolveResume(.reader(.hidden)))
        case .hideAccessory:
            hideAccessory()
        case .noteChanged(let note):
            updateNote(note)
        case .showVoices(let shown):
            guard var visit = render.visit, case .listeningSettings(let player, let page) = visit.route,
                (page == .voices) != shown
            else { return }
            if shown { player.pause() } else { player.stopPreview() }
            visit.route = .listeningSettings(player, shown ? .voices : .controls)
            publish(.tool(visit))
        case .startListening(let selection):
            guard let reader else { return }
            if selection != nil, reader.showingCover || reader.selectionStart != nil { return }
            guard let player = selection == nil ? reader.activeListening : reader.selectListening() else { return }
            sampleNativePresentation()
            let startsFromSettings = !player.active && render.compact == .listening
            if startsFromSettings, let token = host.token {
                listeningPanel = (token.id, .starting(id: UUID(), fromDetails: render.expanded))
            }
            let started = player.start(fromSelection: selection)
            if startsFromSettings, !player.active { listeningPanel = nil }
            if selection != nil {
                if started { reader.finishBrowse() }
                tools.stopSearch()
                publish(.accessory(.listening(player), .hidden))
            } else if player.active, render.expanded {
                collapse()
            }
        case .pauseListening:
            reader?.pauseListening()
        case .skipListening(let direction):
            sampleNativePresentation()
            reader?.activeListening?.skip(direction)
        case .stopListening:
            if render.compact == .listening, !render.expanded, let player = reader?.activeListening,
                player.active, let token = host.token
            {
                // Keep the immutable face available to the outgoing host,
                // including its final draw after SwiftUI clears the binding.
                listeningPanel = (
                    token.id, .stopping(ReaderListeningCompactState(player), showsReturn: reader?.showsReturnToListening == true)
                )
                hideAccessory()
                host.beginDismissal(.toolClosed)
            }
            reader?.stopListening()
            if render.compact == .listening { hideAccessory() }
        case .startAutomatic:
            guard let reader, reader.settings?.mode == .scroll, let automatic = reader.autoReading else { return }
            automatic.requestStart(opening: opening)
            hideAccessory()
        case .startAutomaticAfterRelease(let ready):
            guard host.token == nil, let reader, let automatic = reader.autoReading,
                let request = automatic.pendingStart, request.opening == opening
            else { return }
            guard ready, render.target == .none else {
                automatic.pause()
                return
            }
            reader.beganReadingInteraction()
            automatic.startAfterDismissal(
                opening: opening, speed: reader.settings?.autoReadingSpeed ?? autoReadingControl().defaultValue,
                requestID: request.id)
        case .pauseAutomatic:
            reader?.autoReading?.pause()
        case .showAutomaticControls:
            guard let automatic = reader?.autoReading else { return }
            if automatic.running || automatic.pendingStart != nil { automatic.pause() }
            publish(.accessory(.automatic(automatic), .hidden))
        case .endAutomatic:
            reader?.autoReading?.end()
            if render.compact == .automatic { hideAccessory() }
        case .systemRequest:
            reader?.autoReading?.pause()
            reader?.pauseListening()
            if render.visit == nil && render.compact == .progress { hideChrome() }
        case .sourceChanged:
            reader?.autoReading?.pause()
            reader?.pauseListening()
        case .backgrounded:
            reader?.autoReading?.pause()
        case .encode(let encoding):
            tools.stopSearch()
            publish(.reading(.hidden))
            reader?.restart(encoding: encoding ?? "auto")
        case .navigate(let intent):
            requestNavigation(intent)
        case .manualInteraction:
            guard let reader else { return }
            if let player = reader.activeListening {
                if player.ownsPosition && !player.active { reader.cancelNavigation() }
                player.userNavigated()
            }
        case .selectionChanged:
            reader?.pauseListening()
            reader?.autoReading?.end()
        case .ordinaryEdit:
            reader?.autoReading?.end()
        case .returnToSpeech, .returnToPreview, .continueHere:
            finishPositionAction(action)
        case .remote(let player, let command):
            guard player === reader?.activeListening, player.active else { return }
            if reader?.browseOrigin != nil {
                switch command {
                case .play, .toggle: return
                case .pause, .stop: break
                }
            }
            sampleNativePresentation()
            player.execute(command)
            if !player.active, render.compact == .listening { hideAccessory() }
        case .rate(let rate): reader?.activeListening?.setRate(rate)
        case .timer(let minutes): reader?.activeListening?.setTimer(minutes)
        case .chooseVoice(let voice): reader?.activeListening?.selectVoice(voice)
        case .previewVoice(let voice): reader?.activeListening?.preview(voiceID: voice.identifier)
        case .finishedBrowse(let source):
            guard source == render.context else { return }
            publish(resolveResume(.reader(render.compact == .search && render.controls ? .visible : .hidden)))
        case .nativeConfirmed(let token):
            host.confirmed(token)
            sampleNativePresentation()
        case .nativeClose(let token):
            guard host.acceptsInput(token, opening: opening, generation: revision) else { return }
            host.beginDismissal(.toolClosed)
            if let visit = render.visit {
                finish(visit)
            } else if case .quick = intent {
                closeQuick(chrome: .visible)
            } else {
                hideAccessory()
            }
        case .nativeDismissed: break
        }
    }

    var listeningAdmission: ListeningAdmission {
        guard valid, let reader, !reader.isLeaving else { return .blocked(.leaving) }
        if reader.error != nil { return .blocked(.readingError) }
        if reader.selectionStart != nil || reader.viewportAccess.controller?.selectedSourceRange() != nil {
            return .blocked(.selection)
        }
        if listeningVoicesPresented || reader.activeListening?.previewing == true { return .blocked(.voice) }
        if let work = reader.navigationWork {
            switch work.intent {
            case .returnToSpeech: return .keepCurrentOnly(.returning)
            case .userJump, .returnToPreview, .positionAdoption: return .keepCurrentOnly(.locating)
            case .listeningFollow, .speechExit: break
            }
        }
        switch nativeListeningFacts {
        case .clear: return .allowed
        case .mountingTool: return .keepCurrentOnly(.presentingTool)
        case .selection: return .blocked(.selection)
        case .voice: return .blocked(.voice)
        case .external: return .blocked(.externalPresentation)
        }
    }

    func automaticTouchBegan() -> Bool {
        guard let automatic = reader?.autoReading, automatic.running || automatic.pendingStart != nil else { return false }
        send(.pauseAutomatic)
        return true
    }

    func sampleNativePresentation() {
        guard valid, let reader else { return }
        let searchVisit = if let visit = render.visit, case .search = visit.route { visit.id } else { nil as UUID? }
        let next = reader.viewportAccess.nativeListeningFacts(
            registry: host.nativeLayers, opening: opening, requestingDock: host.phase == .requested, searchVisit: searchVisit)
        guard next != nativeListeningFacts else { return }
        nativeListeningFacts = next
        reader.activeListening?.checkPresentation()
    }

    func accepts(_ context: ReaderActionContext) -> Bool {
        valid && reader?.isLeaving != true && context == render.context
            && (host.token == nil || host.input(for: context).enabled)
    }

    func nativeToolScope(for context: ReaderActionContext) -> ReaderNativeToolScope {
        let origin: ReaderPresentationOrigin =
            listeningVoicesPresented && context == render.context
            ? .voiceTask(opening: context.opening) : .readerTool(opening: context.opening, visit: context.visit)
        return ReaderNativeToolScope(
            registry: host.nativeLayers, origin: origin,
            changed: { [weak self] in self?.sampleNativePresentation() })
    }

    private func prepareJump() {
        reader?.pauseListening()
        reader?.activeListening?.userNavigated()
        reader?.autoReading?.end()
    }

    // A chat action can outlive its originating sheet while the host revalidates the book.
    func previewReference(visit: UUID, sha: String, start: UInt64, end: UInt64?) -> Bool {
        let source = render
        guard accepts(source.context), source.visit?.id == visit, case .ai(let passage)? = source.visit?.route,
            passage.contentSHA == sha, let reader, !reader.navigating, let book = reader.book,
            reader.readingID != nil, book.readingKey.formalSHA256 == sha, start < book.byteCount,
            end.map({ $0 > start && $0 <= book.byteCount }) ?? true
        else { return false }
        let target = ReaderReadingTarget(start: start, end: end, placement: end == nil ? .start : .context)
        requestNavigation(.userJump(target), restoring: .init(passage: passage, large: largeAssistantVisit == visit))
        return true
    }

    private func requestNavigation(_ intent: ReaderNavigationIntent, restoring assistant: AssistantReturn? = nil) {
        guard let reader, !reader.navigating else { return }
        let source = render.context
        let previous = reader.navigationRevision
        switch intent {
        case .userJump(let target):
            prepareJump()
            reader.executeBrowse(target, intent: intent)
        case .returnToPreview(let target):
            reader.executeBrowse(target, intent: intent)
            return
        default: return
        }
        let request = reader.navigationGeneration
        let task = reader.navigationTask
        Task { [weak self, weak reader] in
            await task?.value
            guard let self, let reader, valid, render.context == source,
                reader.navigationGeneration == request, reader.navigationRevision > previous
            else { return }
            assistantReturn = assistant
            if render.showsBrowseHistory {
                collapse()
            } else if let visit = render.visit, visit.route.container == .task {
                finish(visit, returningToReader: true)
            } else if reader.activeListening?.active == true, let origin = reader.browseOrigin {
                if render.compact != .browse { publish(.accessory(.browse(origin), .hidden)) }
            } else if render.compact == .search {
                if render.expanded { collapse(to: .hidden) }
            } else if render.compact == .progress {
                publish(resolveResume(.reader(.hidden)))
            } else if case .quick = self.intent {
                closeQuick(chrome: .hidden)
            }
        }
    }

    private func finishPositionAction(_ action: Action) {
        guard let reader, !reader.navigating else { return }
        let source = render.context
        let wasBrowsing = reader.browseOrigin != nil
        let player = wasBrowsing && reader.activeListening?.active == true ? reader.activeListening : nil
        let deadline = player?.timerDeadline
        Task { [weak self, weak reader] in
            guard let self, let reader else { return }
            switch action {
            case .returnToSpeech:
                guard await reader.returnToListening() else { return }
            case .returnToPreview:
                if player != nil {
                    guard await reader.returnToListening() else { return }
                } else {
                    await reader.returnFromBrowse()
                }
            case .continueHere:
                guard await reader.continueReading() else { return }
                assistantReturn = nil
                if let player, render.context == source, reader.browseOrigin == nil, !reader.isLeaving {
                    sampleNativePresentation()
                    player.start(atAdoptedPosition: reader.showingCover ? 0 : reader.anchor, keepingDeadline: deadline)
                    publish(.accessory(.listening(player), .hidden))
                    return
                }
            default: return
            }
            if wasBrowsing, reader.browseOrigin == nil {
                defer { assistantReturn = nil }
                if case .returnToPreview = action, let context = assistantReturn,
                    render.context == source, valid, !reader.isLeaving, context.passage.contentSHA == reader.book?.readingKey.formalSHA256
                {
                    open(.ai(context.passage))
                    if context.large { largeAssistantVisit = render.visit?.id }
                } else {
                    send(.finishedBrowse(source))
                }
            }
        }
    }

    private func showChrome() {
        reader?.autoReading?.pause()
        switch intent {
        case .accessory(let accessory, _): publish(.accessory(accessory, .visible))
        case .reading: publish(resolveResume(.reader(.visible)))
        case .quick, .tool: break
        }
    }

    private func hideChrome() {
        switch intent {
        case .reading: publish(.reading(.hidden))
        case .accessory(let accessory, _):
            switch accessory {
            case .automatic, .progress: publish(resolveResume(.reader(.hidden)))
            default: publish(.accessory(accessory, .hidden))
            }
        case .quick: closeQuick(chrome: .hidden)
        case .tool: break
        }
    }

    private func closeQuick(chrome: ReaderChrome) {
        reader?.notesChanged()
        publish(resolveResume(.reader(chrome)))
    }

    private func hideAccessory() {
        if render.compact == .search { tools.stopSearch() }
        publish(.reading(.hidden))
    }

    private func open(_ route: ReaderToolRoute, returnTo resume: ReaderReturnContext = .reader(.hidden)) {
        guard editor == nil, reader?.noteEditorModel == nil else { return }
        switch route.automaticImpact {
        case .preserve: break
        case .end: reader?.autoReading?.end()
        }
        switch route {
        case .library(let visit): tools.select(visit.tab)
        case .search(let search): search.beginSearchSession()
        default: break
        }
        replace(route, returnTo: resume)
    }

    private func replace(_ route: ReaderToolRoute, returnTo resume: ReaderReturnContext = .reader(.hidden)) {
        guard editor == nil, reader?.noteEditorModel == nil else { return }
        publish(.tool(ReaderToolVisit(route: route, resume: resume)))
    }

    private func expand() {
        guard case .accessory(let accessory, let chrome) = intent else { return }
        let route: ReaderToolRoute
        switch accessory {
        case .search(let search): route = .search(search)
        case .automatic(let auto): route = .automaticSettings(auto)
        case .listening(let player): route = .listeningSettings(player, .controls)
        default: return
        }
        replace(route, returnTo: .reader(chrome))
    }

    private func collapse(to chrome: ReaderChrome? = nil) {
        guard let visit = render.visit else { return }
        let accessory: ReaderAccessory
        switch visit.route {
        case .search(let search): accessory = .search(search)
        case .listeningSettings(let player, _):
            player.stopPreview()
            accessory = .listening(player)
        case .automaticSettings(let auto): accessory = .automatic(auto)
        case .browseHistory(let origin): accessory = .browse(origin)
        default: return
        }
        publish(.accessory(accessory, chrome ?? visit.resume.destination.chrome))
    }

    private func finish(_ visit: ReaderToolVisit, returningToReader: Bool = false) {
        switch visit.route {
        case .library(.note(let tab, _)):
            reader?.editor = nil
            var parent = visit
            parent.route = .library(.listing(tab))
            publish(.tool(parent))
            return
        case .library(.editing(_, let editor)):
            finishEditing(editor.id)
            return
        case .settings(.palette(let editor, _)):
            finishEditing(editor.id)
            return
        case .search:
            tools.stopSearch()
        case .note, .annotations:
            reader?.editor = nil
        case .listeningSettings:
            collapse()
            return
        case .automaticSettings:
            hideAccessory()
            return
        default: break
        }
        reader?.notesChanged()
        let resume: ReaderResume =
            if returningToReader {
                .reader(.hidden)
            } else if case .details(_, let source) = visit.route {
                source
            } else {
                visit.resume.destination
            }
        publish(resolveResume(resume))
    }

    private func resolveResume(_ resume: ReaderResume) -> ReaderSurfaceIntent {
        guard valid, reader?.isLeaving != true else { return .reading(.hidden) }
        if let player = reader?.activeListening, player.active {
            if let origin = reader?.browseOrigin { return .accessory(.browse(origin), resume.chrome) }
            return .accessory(.listening(player), resume.chrome)
        }
        if case .quick(let tool) = resume { return .quick(tool) }
        if tools.searchActive { return .accessory(.search(tools), resume.chrome) }
        if let origin = reader?.browseOrigin { return .accessory(.browse(origin), resume.chrome) }
        if resume.chrome == .visible { return .accessory(.progress, .visible) }
        return .reading(.hidden)
    }

    private func updateNote(_ note: NoteEditorModel?) {
        if let note {
            if var visit = render.visit {
                switch visit.route {
                case .library(let library): visit.route = .library(.note(library.tab, note))
                case .annotations(let ids, _): visit.route = .annotations(ids, editing: note)
                default: visit = .init(route: .note(note))
                }
                publish(.tool(visit))
            } else {
                publish(.tool(.init(route: .note(note))))
            }
        } else if var visit = render.visit {
            switch visit.route {
            case .annotations(let ids, .some):
                visit.route = .annotations(ids)
                reader?.notesChanged()
                publish(.tool(visit))
            case .note, .library(.note): finish(visit)
            default: break
            }
        }
    }

    func setSettingsPreview(_ shown: Bool) {
        guard var visit = render.visit, case .settings(let page) = visit.route else { return }
        switch (shown, page) {
        case (true, .main): visit.route = .settings(.preview)
        case (false, .preview): visit.route = .settings(.main)
        default: return
        }
        publish(.tool(visit))
    }

    func acceptsNativeInput(_ token: ReaderHostToken?, generation: UInt64) -> Bool {
        guard let token, generation == revision else { return false }
        return host.acceptsInput(token, opening: opening, generation: generation)
    }

    func beginEditing(_ payload: ReaderEditSession.Payload, presenter: ReaderEditPresenter) {
        guard valid, editor == nil else { return }
        let value = ReaderEditSession(payload: payload, presenter: presenter)
        if presenter == .readerTask {
            publish(.tool(.init(route: .chapter(value))))
            return
        }
        guard var visit = render.visit else { return }
        switch (presenter, visit.route) {
        case (.settings, .settings), (.preview, .settings):
            visit.route = .settings(.palette(value, fromPreview: presenter == .preview))
        case (.library, .library(let parent)):
            visit.route = .library(.editing(parent.tab, value))
        default: return
        }
        publish(.tool(visit))
    }

    func finishEditing(_ id: UUID) {
        guard var visit = render.visit, let editor = visit.route.editor, editor.id == id else { return }
        if case .rebuild(let model) = editor.payload { model.cancel() }
        switch visit.route {
        case .settings(.palette(_, let fromPreview)): visit.route = .settings(fromPreview ? .preview : .main)
        case .library(.editing(let tab, _)): visit.route = .library(.listing(tab))
        case .chapter:
            publish(resolveResume(visit.resume.destination))
            return
        default: return
        }
        publish(.tool(visit))
    }

    var savingDraft: Bool {
        guard let editor else { return false }
        switch editor.payload {
        case .palette(let draft): return draft.saving
        case .chapter(let draft): return draft.saving
        case .rebuild(let model): return model.applying
        }
    }
    var hasEditableDraft: Bool {
        guard let editor else { return false }
        switch editor.payload {
        case .palette, .chapter: return true
        case .rebuild: return false
        }
    }
    var hasUnsavedChanges: Bool {
        guard let editor else { return false }
        switch editor.payload {
        case .palette(let draft): return draft.hasUnsavedChanges
        case .chapter(let draft): return draft.hasUnsavedChanges
        case .rebuild: return false
        }
    }
}

public enum ReaderEditPresenter { case settings, preview, library, readerTask }

/// One draft identity, retained until its native editing context finishes.
@MainActor final class ReaderEditSession: Identifiable {
    enum Payload {
        case palette(PaletteDraft), chapter(ChapterEditDraft), rebuild(ChapterRebuildModel)
    }
    let id = UUID()
    let payload: Payload
    let presenter: ReaderEditPresenter
    init(payload: Payload, presenter: ReaderEditPresenter) {
        self.payload = payload
        self.presenter = presenter
    }
}

struct ReaderUndoAction: View {
    let session: ReaderSession
    let tools: ReaderToolsModel
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "trash").accessibilityHidden(true)
                Text(tools.removedBookmarks ? "已移除" : "已删除")
            }.foregroundStyle(Color(uiColor: theme.secondary))
            Spacer(minLength: 12)
            Button {
                Task {
                    await tools.undoDelete()
                    session.notesChanged()
                }
            } label: {
                Text("撤销").frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit)
                    .contentShape(.rect)
            }.accessibilityIdentifier("undoDeletedAnnotation")
        }
        .font(.subheadline).padding(.horizontal, LayoutTokens.page).padding(.vertical, 4)
    }
}
