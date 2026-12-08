import AVFoundation
import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftUI

struct ListeningContext {
    let bookID: String
    let readingKey: ReadingKey?
    let generation: UInt64
    let offset: UInt64
    let indent: ReadingIndent
    let title: String
    let chapter: String
}

enum ListeningAdmission: Equatable {
    enum Reason: String { case leaving, readingError, selection, voice, returning, locating, presentingTool, externalPresentation }
    case allowed
    case keepCurrentOnly(Reason)
    case blocked(Reason)
}

/// One reading opening owns one synthesizer. There is no independent listening
/// position: safe native ranges are committed through ReaderSession's existing position service/flush.
@MainActor @Observable final class ListeningSession {
    enum Phase { case idle, preparing, playing, paused }
    enum Following { case following, detached }

    @MainActor
    private final class SkipRequests {
        var directions: [ReadingDirection]
        private(set) var lastTap: ContinuousClock.Instant = .now

        init(_ direction: ReadingDirection) {
            directions = [direction]
        }

        func append(_ direction: ReadingDirection) {
            directions.append(direction)
            lastTap = .now
        }
    }

    private enum SkipState {
        case ready(boundary: ReadingDirection?)
        case resolving(requests: SkipRequests, task: Task<Void, Never>, previousBoundary: ReadingDirection?)

        var isResolving: Bool {
            if case .resolving = self { return true }
            return false
        }
    }

    static let timerOptions = [0, 15, 30, 60]
    private static let timerKey = "Moonread.listening.timerMinutes"
    private(set) var following = Following.following
    private(set) var phase = Phase.idle
    private(set) var notice: String?
    private(set) var title = ""
    private(set) var chapter = ""
    private(set) var currentChapter: ChapterInfo?
    private var previewID: UUID?
    private(set) var ownsPosition = false
    private(set) var cursor: ListeningCursor?
    private(set) var rate: Float
    private(set) var voiceID: String?
    private(set) var voiceLanguage: String?
    private(set) var timerMinutes = 0
    private(set) var timerDeadline: Date?
    var running: Bool { phase == .playing || phase == .preparing }
    var active: Bool { phase != .idle }
    var previewing: Bool { previewID != nil }
    var voice: AVSpeechSynthesisVoice? { voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) }
    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isPersonalVoice) }
    }
    private var permission: ListeningAdmission {
        return admission()
    }
    @ObservationIgnored private let readerEvents: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let context: () -> ListeningContext?
    @ObservationIgnored private let read: (ListeningContext, UInt64, ListeningStart) async throws -> ListeningRead
    @ObservationIgnored private let adjacent: (ListeningContext, ReadingDirection, SpeechSegment) async throws -> ListeningRead
    @ObservationIgnored private let position: (UInt64) -> Void
    @ObservationIgnored private let cursorChanged: () -> Void
    @ObservationIgnored private let ended: (UInt64, Bool) -> Void
    @ObservationIgnored private let flush: () -> Void
    @ObservationIgnored private let readabilityChanged: () -> Void
    @ObservationIgnored private let willStart: () -> Void
    @ObservationIgnored private let admission: () -> ListeningAdmission
    @ObservationIgnored private let command: ((ListeningSession, ListeningCommand) -> Void)?
    @ObservationIgnored private let voiceAvailable: (String) -> Bool
    @ObservationIgnored private let makeAudio: () -> any ListeningAudio
    @ObservationIgnored private var native: (any ListeningAudio)?
    @ObservationIgnored private var source: ListeningContext?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var queue: [SpeechSegment] = []
    private var currentSegment: SpeechSegment?
    private var skipState = SkipState.ready(boundary: nil)
    private(set) var safeOffset: UInt64?
    @ObservationIgnored private var publishedOffset: UInt64?
    @ObservationIgnored private var nextOffset: UInt64 = 0
    @ObservationIgnored private var endOfText = false
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lastCheckpoint: TimeInterval = 0
    @ObservationIgnored private var artwork: UIImage?
    @ObservationIgnored private var coverTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        context: @escaping () -> ListeningContext?,
        read: @escaping (ListeningContext, UInt64, ListeningStart) async throws -> ListeningRead,
        adjacent: @escaping (ListeningContext, ReadingDirection, SpeechSegment) async throws -> ListeningRead = { _, _, _ in
            ListeningRead(segment: nil, atEnd: true)
        },
        position: @escaping (UInt64) -> Void, flush: @escaping () -> Void,
        readabilityChanged: @escaping () -> Void, admission: @escaping () -> ListeningAdmission,
        willStart: @escaping () -> Void = {},
        command: ((ListeningSession, ListeningCommand) -> Void)? = nil,
        cursorChanged: @escaping () -> Void = {}, ended: @escaping (UInt64, Bool) -> Void = { _, _ in },
        voiceAvailable: @escaping (String) -> Bool = { id in ListeningSession.voices.contains { $0.identifier == id } },
        readerEvents: Bool = false, audio: @escaping () -> any ListeningAudio = { SystemListeningAudio() }
    ) {
        self.readerEvents = readerEvents
        self.defaults = defaults
        self.context = context
        self.read = read
        self.adjacent = adjacent
        self.position = position
        self.flush = flush
        self.readabilityChanged = readabilityChanged
        self.admission = admission
        self.command = command
        self.cursorChanged = cursorChanged
        self.ended = ended
        makeAudio = audio
        self.voiceAvailable = voiceAvailable
        self.willStart = willStart
        let storedTimer = defaults.integer(forKey: Self.timerKey)
        if Self.timerOptions.contains(storedTimer) { timerMinutes = storedTimer }
        let stored = defaults.object(forKey: "Moonread.listening.rate") as? NSNumber
        rate = min(
            AVSpeechUtteranceMaximumSpeechRate,
            max(AVSpeechUtteranceMinimumSpeechRate, stored?.floatValue ?? AVSpeechUtteranceDefaultSpeechRate))
        voiceID = defaults.string(forKey: "Moonread.listening.voice")
        voiceLanguage = defaults.string(forKey: "Moonread.listening.language")
        if voiceID == nil || !voiceAvailable(voiceID!) {
            let language = voiceLanguage ?? Locale.preferredLanguages.first ?? Locale.current.identifier
            let preferred = AVSpeechSynthesisVoice(language: language)
            let voices = Self.voices
            if let selected = preferred.flatMap({ preferred in voices.first { $0.identifier == preferred.identifier } })
                ?? voices.first(where: { $0.language.hasPrefix(String(language.prefix(2))) })
            {
                voiceID = selected.identifier
                voiceLanguage = selected.language
            }
        }
    }
    private var audio: any ListeningAudio {
        if let native { return native }
        let value = makeAudio()
        native = value
        value.event = { [weak self, weak value] event in
            guard let self, let value, native === value else { return }
            received(event)
        }
        return value
    }
    #if DEBUG
        /// Render the real compact controls and sentence overlay without a synthesizer,
        /// queue, audio event, media session, or position checkpoint.
        func showStoreShot(sentence: SourceSpan) {
            guard phase == .idle, let opening = context() else { return }
            source = opening
            title = opening.title
            chapter = opening.chapter
            following = .following
            ownsPosition = true
            cursor = ListeningCursor(sentence: sentence, unit: sentence)
            phase = .playing
            readabilityChanged()
        }
    #endif

    @discardableResult
    func start(
        fromSelection selection: UInt64? = nil, atAdoptedPosition adoptedPosition: UInt64? = nil, keepingDeadline deadline: Date? = nil
    ) -> Bool {
        guard !running || selection != nil else { return false }
        guard let voiceID, voiceAvailable(voiceID) else {
            notice = String(localized: "声音不可用，请重新选择系统声音。")
            return false
        }
        guard permission == .allowed else {
            notice = String(localized: "请先关闭当前操作再继续听书。")
            return false
        }
        if skipState.isResolving, selection == nil {
            phase = .preparing
            readabilityChanged()
            return true
        }
        willStart()
        guard let context = context() else {
            notice = String(localized: "这部分正文还未准备好")
            return false
        }
        let beginning = phase == .idle || !ownsPosition
        cancelQueue()
        native?.silence()
        source = context
        title = context.title
        if beginning { chapter = context.chapter }
        cursor = nil
        currentSegment = nil
        let offset = adoptedPosition ?? (beginning ? context.offset : (safeOffset ?? context.offset))
        safeOffset = offset
        publishedOffset = nil
        nextOffset = selection ?? offset
        endOfText = false
        if beginning || selection != nil { following = .following }
        ownsPosition = true
        notice = nil
        phase = .preparing
        previewID = nil
        if beginning { timerDeadline = deadline ?? (timerMinutes == 0 ? nil : Date().addingTimeInterval(Double(timerMinutes) * 60)) }
        readabilityChanged()
        beginTimer()
        let start: ListeningStart =
            if adoptedPosition != nil { .adoptedPosition } else if selection != nil { .sentence } else { beginning ? .paragraph : .exact }
        prepare(start: start)
        return true
    }
    private func prepare(start: ListeningStart = .exact) {
        guard preparation == nil, !skipState.isResolving, running, let source, !endOfText, queue.count < 2 else { return }
        let generation = generation
        preparation = Task { [weak self] in
            guard let self else { return }
            var start = start
            do {
                while running, queue.count < 2, !endOfText {
                    let result = try await read(source, nextOffset, start)
                    guard self.generation == generation, !Task.isCancelled, running else { return }
                    guard let segment = result.segment else {
                        endOfText = result.atEnd
                        if queue.isEmpty {
                            if endOfText {
                                end(message: String(localized: "已到书末"))
                            } else {
                                pause(message: String(localized: "这部分正文还未准备好"))
                            }
                        }
                        break
                    }
                    if let expected = source.readingKey, let actual = segment.readingKey, expected != actual {
                        end(message: String(localized: "正文已变化，请重新打开小说。"), savePosition: false)
                        return
                    }
                    guard segment.end > nextOffset || start != .exact else {
                        pause(message: String(localized: "这部分正文还未准备好"))
                        return
                    }
                    start = .exact
                    try await enqueue(segment, generation: generation)
                    guard self.generation == generation, !Task.isCancelled else { return }
                }
            } catch is CancellationError {
                if self.generation == generation { pause() }
            } catch { if self.generation == generation { pause(message: ReaderMessages.error(error)) } }
            if self.generation == generation { preparation = nil }
        }
    }
    private func enqueue(_ segment: SpeechSegment, generation: UInt64) async throws {
        guard self.generation == generation, !Task.isCancelled, running else { throw CancellationError() }
        let audio = self.audio
        if queue.isEmpty {
            try await audio.activate()
            guard self.generation == generation, !Task.isCancelled, native === audio, running else {
                throw CancellationError()
            }
            sourceChanged()
            guard self.generation == generation else { throw CancellationError() }
            if let timerDeadline, Date() >= timerDeadline {
                end(message: String(localized: "定时已结束"))
                throw CancellationError()
            }
            if case .blocked = permission {
                pause()
                throw CancellationError()
            }
            currentSegment = segment
            skipState = .ready(boundary: nil)
            phase = .playing
            readabilityChanged()
            publishMedia()
        }
        nextOffset = segment.end
        queue.append(segment)
        audio.speak(id: segment.id, text: segment.text.text, voice: voiceID!, rate: rate)
    }

    func canSkip(_ direction: ReadingDirection) -> Bool {
        guard active, ownsPosition, let currentSegment, permission == .allowed else { return false }
        switch skipState {
        case .resolving:
            return true
        case .ready(let boundary):
            guard boundary != direction else { return false }
            return direction == .backward ? !currentSegment.atBookStart && currentSegment.start > 0 : !currentSegment.atBookEnd
        }
    }

    func skip(_ direction: ReadingDirection) {
        guard canSkip(direction), let source, let segment = currentSegment else { return }
        let previousBoundary: ReadingDirection?
        switch skipState {
        case .resolving(let requests, _, _):
            requests.append(direction)
            return
        case .ready(let boundary):
            previousBoundary = boundary
        }

        cancelQueue()
        native?.discardUtterances()
        let requests = SkipRequests(direction)
        let generation = generation
        let task = Task { [weak self] in
            guard let self else { return }
            var target = segment
            var changed = false
            var unavailable = false
            var boundary: ReadingDirection?
            do {
                while true {
                    if requests.directions.isEmpty {
                        // A short quiet interval keeps a burst of taps from
                        // briefly speaking intermediate targets.
                        let skipQuietUntil = requests.lastTap.advanced(by: .milliseconds(160))
                        if skipQuietUntil > .now {
                            try await Task.sleep(until: skipQuietUntil, clock: .continuous)
                            guard self.generation == generation, !Task.isCancelled else { return }
                            continue
                        }
                        break
                    }
                    let direction = requests.directions.removeFirst()
                    let result = try await adjacent(source, direction, target)
                    guard self.generation == generation, !Task.isCancelled else { return }
                    if case .blocked = permission {
                        pause()
                        return
                    }
                    unavailable = result.segment == nil && !result.atEnd
                    boundary = result.atEnd ? direction : nil
                    guard let next = result.segment else { continue }
                    if let expected = source.readingKey, let actual = next.readingKey, expected != actual {
                        end(message: String(localized: "正文已变化，请重新打开小说。"), savePosition: false)
                        return
                    }
                    target = next
                    changed = true
                }
                if case .blocked = permission {
                    pause()
                    return
                }
                if let timerDeadline, Date() >= timerDeadline {
                    end(message: String(localized: "定时已结束"))
                    return
                }
                skipState = .ready(boundary: previousBoundary)
                notice = nil
                if changed { present(target) }
                if unavailable {
                    if running { pause(message: String(localized: "这部分正文还未准备好")) } else { notice = String(localized: "这部分正文还未准备好") }
                    return
                }
                if running {
                    if changed {
                        try await enqueue(target, generation: generation)
                        guard self.generation == generation, !Task.isCancelled else { return }
                    } else {
                        nextOffset = safeOffset ?? target.start
                    }
                    prepare()
                }
                skipState = .ready(boundary: boundary)
            } catch is CancellationError {
                if self.generation == generation { pause() }
            } catch {
                if self.generation == generation { pause(message: ReaderMessages.error(error)) }
            }
        }
        skipState = .resolving(requests: requests, task: task, previousBoundary: previousBoundary)
    }

    func pause(message: String? = nil, savePosition: Bool = true) {
        guard running || previewing || skipState.isResolving else {
            if let message { notice = message }
            return
        }
        if savePosition { checkpoint() }
        cancelQueue()
        native?.silence()
        previewID = nil
        if active { phase = .paused }
        if let message { notice = message }
        publishMedia()
        readabilityChanged()
        if savePosition { flush() }
    }
    func end(message: String? = nil, savePosition: Bool = true, returnToText: Bool = true) {
        guard active || previewing || native != nil || (!savePosition && ownsPosition) else { return }
        if savePosition {
            checkpoint()
        } else {
            ownsPosition = false
            safeOffset = nil
            publishedOffset = nil
        }
        cancelQueue()
        let endingAudio = native
        native = nil
        endingAudio?.event = nil
        endingAudio?.finish()
        phase = .idle
        cursor = nil
        currentSegment = nil
        skipState = .ready(boundary: nil)
        previewID = nil
        timerDeadline = nil
        timer?.cancel()
        timer = nil
        notice = message
        if savePosition, let safeOffset { ended(safeOffset, returnToText) }
        // The screen may still show an old page. Only explicit reader navigation
        // can hand the shared position back to that viewport, even after Stop.
        readabilityChanged()
        if savePosition { flush() }
    }
    func userNavigated() {
        if previewing { pause() }
        guard ownsPosition else { return }
        if active {
            following = .detached
        } else {
            ownsPosition = false
            safeOffset = nil
            publishedOffset = nil
        }
    }
    func returnToSpeech() {
        guard active, ownsPosition else { return }
        following = .following
        cursorChanged()
    }
    func sourceChanged() {
        guard active, let source else { return }
        guard let current = context(), current.bookID == source.bookID, current.generation == source.generation,
            source.readingKey == nil || current.readingKey == source.readingKey
        else {
            end(message: String(localized: "正文已变化，请重新打开小说。"), savePosition: false)
            return
        }
    }
    func setRate(_ value: Float) {
        let value = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, value))
        guard value != rate else { return }
        if let segment = queue.first { safeOffset = segment.start }
        pause(message: active ? String(localized: "已调整，将从当前片段继续。") : nil)
        rate = value
        defaults.set(value, forKey: "Moonread.listening.rate")
    }
    func selectVoice(_ voice: AVSpeechSynthesisVoice) {
        guard voice.identifier != voiceID else { return }
        if let segment = queue.first { safeOffset = segment.start }
        pause(message: active ? String(localized: "已调整，将从当前片段继续。") : nil)
        voiceID = voice.identifier
        voiceLanguage = voice.language
        defaults.set(voiceID, forKey: "Moonread.listening.voice")
        defaults.set(voiceLanguage, forKey: "Moonread.listening.language")
    }
    func setTimer(_ minutes: Int) {
        guard Self.timerOptions.contains(minutes) else { return }
        timerMinutes = minutes
        defaults.set(minutes, forKey: Self.timerKey)
        timerDeadline = active && minutes != 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
    }
    func preview(voiceID: String) {
        pause()
        let id = UUID(), generation = generation
        previewID = id
        preparation = Task { [weak self] in
            guard let self, self.generation == generation, previewID == id, !Task.isCancelled else { return }
            defer { if self.generation == generation { preparation = nil } }
            let audio = self.audio
            do {
                try await audio.activate()
                guard self.generation == generation, previewID == id, !Task.isCancelled, native === audio else { return }
                if let timerDeadline, Date() >= timerDeadline {
                    end(message: String(localized: "定时已结束"))
                    return
                }
                // Original UI copy, never novel text. Same synthesizer and rate.
                audio.speak(id: id, text: String(localized: "你好，欢迎使用月读。愿每一个故事，都陪你度过一段好时光。"), voice: voiceID, rate: rate)
            } catch {
                guard self.generation == generation, previewID == id else { return }
                previewID = nil
                if !(error is CancellationError) { notice = ReaderMessages.error(error) }
            }
        }
    }
    func stopPreview() { if previewing { pause() } }
    private func cancelQueue() {
        generation &+= 1
        preparation?.cancel()
        preparation = nil
        queue.removeAll()
        if case .resolving(_, let task, let previousBoundary) = skipState {
            task.cancel()
            skipState = .ready(boundary: previousBoundary)
        }
        endOfText = false
    }
    private func checkpoint() {
        guard ownsPosition, let safeOffset, publishedOffset != safeOffset else { return }
        publishedOffset = safeOffset
        position(safeOffset)
    }
    private func beginTimer() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                tick()
            }
        }
    }
    func tick(now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let timerDeadline, now >= timerDeadline {
            end(message: String(localized: "定时已结束"))
            return
        }
        sourceChanged()
        checkPresentation()
        if running, uptime - lastCheckpoint >= 5 {
            lastCheckpoint = uptime
            checkpoint()
        }
    }
    func checkPresentation() {
        if (running || skipState.isResolving), case .blocked(let reason) = permission {
            ReaderSceneDiagnostics.record("listening.pause", enabled: readerEvents, opening: nil, fields: ["reason": reason.rawValue])
            pause()
        }
    }
    func execute(_ command: ListeningCommand) {
        switch command {
        case .play: start()
        case .pause: pause()
        case .stop: end()
        case .toggle: if running { pause() } else { start() }
        }
    }
    private func publishMedia() {
        guard active else { return }
        native?.publish(ListeningMetadata(title: title, chapter: chapter, artwork: artwork), playing: phase == .playing)
    }
    private func present(_ segment: SpeechSegment) {
        currentSegment = segment
        safeOffset = segment.start
        currentChapter = segment.chapter
        if let chapter = segment.chapter { updateChapter(chapter.title) }
        let length = segment.text.text.first?.utf16.count ?? 0
        if let unit = segment.sourceRange(NSRange(location: 0, length: length)) {
            cursor = ListeningCursor(sentence: SourceSpan(startUtf8: segment.start, endUtf8: segment.end), unit: unit)
            cursorChanged()
        }
    }
    func updateChapter(_ value: String) {
        guard chapter != value else { return }
        chapter = value
        publishMedia()
    }
    func updateCover(
        title: String, sha: String?, author: String?, cover: BookCoverAsset?, service: any ReaderDataAccess,
        renderCover: @escaping (String, String?, String?, UIImage?) -> AnyView
    ) {
        self.title = title
        publishMedia()
        coverTask?.cancel()
        coverTask = Task { [weak self] in
            let image: UIImage?
            if let cover {
                do { image = try await service.coverImage(cover, pixels: 600, exactSize: false) } catch {
                    return
                }  // Keep successful artwork until a replacement is ready.
            } else {
                image = nil
            }
            guard !Task.isCancelled, let self else { return }
            // This is the same cover view/rule used by reader, library and widgets.
            let renderer = ImageRenderer(content: renderCover(title, sha, author, image).frame(width: 280, height: 392))
            renderer.scale = 2
            artwork = renderer.uiImage
            publishMedia()
        }
    }
    private func received(_ event: ListeningAudioEvent) {
        if let timerDeadline, Date() >= timerDeadline {
            end(message: String(localized: "定时已结束"))
            return
        }
        switch event {
        case .command(let command):
            guard active else { return }
            if let handle = self.command { handle(self, command) } else { execute(command) }
        case .unavailableVoice: pause(message: String(localized: "声音不可用，请重新选择系统声音。"))
        case .interrupted: pause(message: String(localized: "播放已中断，点继续恢复。"))
        case .routeLost: pause(message: String(localized: "音频设备已断开，点继续恢复。"))
        case .reset: pause(message: String(localized: "音频服务已重置，点继续重试。"))
        case .finished(let id) where id == previewID:
            previewID = nil
            native?.silence()
        case .cancelled(let id) where id == previewID:
            previewID = nil
        case .began(let id):
            guard running, let segment = queue.first, segment.id == id else { return }
            present(segment)
            skipState = .ready(boundary: nil)
        case .range(let id, let range):
            guard running, let segment = queue.first, segment.id == id, let unit = segment.sourceRange(range) else { return }
            cursor = ListeningCursor(sentence: SourceSpan(startUtf8: segment.start, endUtf8: segment.end), unit: unit)
            safeOffset = unit.startUtf8  // willSpeak is a conservative unit start, not heard coverage.
            cursorChanged()
        case .finished(let id):
            guard running, let segment = queue.first, segment.id == id else { return }
            if queue.count > 1 || !endOfText { safeOffset = segment.end }
            queue.removeFirst()
            if let next = queue.first {
                currentSegment = next
                skipState = .ready(boundary: nil)
            }
            if queue.isEmpty && endOfText { end(message: String(localized: "已到书末")) } else { prepare() }
        case .cancelled(let id):
            if running, queue.contains(where: { $0.id == id }) { pause(message: String(localized: "播放已中断，点继续恢复。")) }
        default: break
        }
    }
}
