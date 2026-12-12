import AVFoundation
import Combine
import MediaPlayer
import MoonreadCoreBindings
import Synchronization
import UIKit

enum ListeningCommand: Sendable { case play, pause, stop, toggle }
enum ListeningAudioEvent: Sendable {
    case began(UUID), range(UUID, NSRange), finished(UUID), cancelled(UUID)
    case interrupted, routeLost, reset, unavailableVoice, command(ListeningCommand)
}
struct ListeningMetadata {
    let title: String
    let chapter: String
    let artwork: UIImage?
}
@MainActor protocol ListeningAudio: AnyObject {
    var event: ((ListeningAudioEvent) -> Void)? { get set }
    func activate() async throws
    func speak(id: UUID, text: String, voice: String, rate: Float)
    func discardUtterances()
    func silence()
    func publish(_ metadata: ListeningMetadata, playing: Bool)
    func finish()
}

/// AVAudioSession is shared by all reader openings and voice previews. Submit
/// both system calls from MainActor in intent order and execute them off it.
@MainActor final class ListeningAudioSessionQueue {
    static let shared = ListeningAudioSessionQueue(
        activate: {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        },
        deactivate: {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        })

    private let worker = DispatchQueue(label: "moonread.listening.audio-session", qos: .userInitiated)
    private let activateSystem: @Sendable () throws -> Void
    private let deactivateSystem: @Sendable () -> Void
    private var owner: (id: UUID, revoke: () -> Void)?

    init(activate: @escaping @Sendable () throws -> Void, deactivate: @escaping @Sendable () -> Void) {
        activateSystem = activate
        deactivateSystem = deactivate
    }

    func owns(_ id: UUID) -> Bool { owner?.id == id }
    func acceptsCommands(from id: UUID?) -> Bool { owner == nil || owner?.id == id }

    func activate(_ id: UUID, revoke: @escaping () -> Void = {}) async throws {
        let previous = owner
        owner = (id, revoke)
        previous?.revoke()
        guard owns(id) else { throw CancellationError() }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                worker.async { [activateSystem] in
                    continuation.resume(with: Result { try activateSystem() })
                }
            }
        } catch {
            if owns(id) { owner = nil }
            throw error
        }
        guard owns(id) else { throw CancellationError() }
    }

    func deactivate(_ id: UUID) {
        guard owns(id) else { return }
        owner = nil
        worker.async(execute: deactivateSystem)
    }
}

/// Apple SDK ownership only; queue generations and source coordinates belong to
/// ListeningSession. A cancelled native utterance cannot acquire a new ID.
@MainActor final class SystemListeningAudio: NSObject, ListeningAudio, AVSpeechSynthesizerDelegate {
    private static weak var mediaOwner: SystemListeningAudio?
    var event: ((ListeningAudioEvent) -> Void)?
    private var synthesizer = AVSpeechSynthesizer()
    private var items: [ObjectIdentifier: UUID] = [:]
    private var observers: Set<AnyCancellable> = []
    private var commands: [(MPRemoteCommand, Any)] = []
    private let notifications: NotificationCenter
    private let audioSession: ListeningAudioSessionQueue
    private nonisolated let activationID = Mutex<UUID?>(nil)
    private var active = false
    private var finished = false
    init(notifications: NotificationCenter = .default, audioSession: ListeningAudioSessionQueue = .shared) {
        self.notifications = notifications
        self.audioSession = audioSession
        super.init()
        configureSynthesizer()
        if #available(iOS 27, *) {
            observe(AVAudioSession.didBecomeInactiveNotification, kind: .inactive)
        } else {
            observe(AVAudioSession.interruptionNotification, kind: .interruption)
        }
        observe(AVAudioSession.routeChangeNotification, kind: .route)
        observe(AVAudioSession.mediaServicesWereResetNotification, kind: .reset)
    }
    private enum NotificationKind: Sendable { case inactive, interruption, route, reset }
    private func observe(_ name: Notification.Name, kind: NotificationKind) {
        notifications.publisher(for: name, object: AVAudioSession.sharedInstance())
            .sink(receiveValue: Self.receiver(owner: self, kind: kind)).store(in: &observers)
    }
    // The SDK can post from any queue. Decode Sendable facts before crossing to
    // MainActor; never enter an actor-inferred Notification/Combine closure first.
    private nonisolated static func receiver(owner: SystemListeningAudio, kind: NotificationKind) -> @Sendable (Notification) -> Void {
        { [weak owner] note in
            guard let owner else { return }
            let activation = owner.activationID.withLock { $0 }
            let event: ListeningAudioEvent
            switch kind {
            case .inactive:
                // A previous stop can report our own deactivation after the
                // next start was submitted. Only system interruptions pause it.
                if #available(iOS 27, *),
                    let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                    context.source == .app
                {
                    return
                }
                event = .interrupted
            case .interruption:
                guard (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else {
                    return
                }
                event = .interrupted
            case .route:
                guard
                    (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                        == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                else { return }
                event = .routeLost
            case .reset: event = .reset
            }
            Task { @MainActor [weak owner] in owner?.receivedNotification(event, activation: activation) }
        }
    }
    private func receivedNotification(_ value: ListeningAudioEvent, activation: UUID?) {
        guard !finished, activationID.withLock({ $0 }) == activation else { return }
        if let activation, !audioSession.owns(activation) { return }
        if case .reset = value {
            active = false
            items.removeAll()
            synthesizer = AVSpeechSynthesizer()
            configureSynthesizer()
        } else if activation == nil {
            return
        }
        event?(value)
    }
    private func configureSynthesizer() {
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
    }
    func activate() async throws {
        guard !finished else { throw CancellationError() }
        if active, let id = activationID.withLock({ $0 }), audioSession.owns(id) { return }
        let id = UUID()
        active = false
        activationID.withLock { $0 = id }
        do {
            try await audioSession.activate(id) { [weak self] in self?.activationReplaced(id) }
        } catch {
            activationID.withLock { if $0 == id { $0 = nil } }
            throw error
        }
        guard activationID.withLock({ $0 }) == id, audioSession.owns(id) else { throw CancellationError() }
        active = true
    }
    func speak(id: UUID, text: String, voice: String, rate: Float) {
        guard active, let activation = activationID.withLock({ $0 }), audioSession.owns(activation) else { return }
        guard let selected = AVSpeechSynthesisVoice(identifier: voice) else {
            event?(.unavailableVoice)
            return
        }
        let item = AVSpeechUtterance(string: text)
        item.voice = selected
        item.rate = rate
        #if DEBUG && targetEnvironment(simulator)
            // Exercise the real speech callbacks without audible UI tests.
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") { item.volume = 0 }
        #endif
        item.preUtteranceDelay = 0
        item.postUtteranceDelay = 0
        items[ObjectIdentifier(item)] = id
        synthesizer.speak(item)
    }
    func discardUtterances() {
        items.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
    }
    func silence() {
        discardUtterances()
        active = false
        let activation = activationID.withLock { current in
            let previous = current
            current = nil
            return previous
        }
        if let activation { audioSession.deactivate(activation) }
    }
    func publish(_ metadata: ListeningMetadata, playing: Bool) {
        guard !finished else { return }
        if Self.mediaOwner !== self {
            guard playing, active, let activation = activationID.withLock({ $0 }), audioSession.owns(activation) else { return }
            if let previous = Self.mediaOwner {
                previous.removeCommands()
            } else {
                UIApplication.shared.beginReceivingRemoteControlEvents()
            }
            Self.mediaOwner = self
            registerCommands()
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title, MPMediaItemPropertyArtist: metadata.chapter,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let image = metadata.artwork { info[MPMediaItemPropertyArtwork] = Self.artwork(image) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    // MediaPlayer calls both handlers from its own queues. Construct closures
    // outside actor isolation: artwork reads an immutable image; intents hop in.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
    private nonisolated static func remoteHandler(_ command: ListeningCommand, owner: SystemListeningAudio) -> (MPRemoteCommandEvent) ->
        MPRemoteCommandHandlerStatus
    {
        { [weak owner] _ in
            Task { @MainActor [weak owner] in
                guard let owner, Self.mediaOwner === owner,
                    owner.audioSession.acceptsCommands(from: owner.activationID.withLock({ $0 }))
                else { return }
                owner.event?(.command(command))
            }
            return .success
        }
    }
    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        for (command, intent) in [
            (center.playCommand, ListeningCommand.play), (center.pauseCommand, .pause), (center.stopCommand, .stop),
            (center.togglePlayPauseCommand, .toggle),
        ] {
            command.isEnabled = true
            let token = command.addTarget(handler: Self.remoteHandler(intent, owner: self))
            commands.append((command, token))
        }
        for command in [
            center.nextTrackCommand, center.previousTrackCommand, center.skipForwardCommand, center.skipBackwardCommand,
            center.changePlaybackPositionCommand,
        ] { command.isEnabled = false }
    }
    private func removeCommands() {
        for (command, token) in commands { command.removeTarget(token) }
        commands.removeAll()
    }
    func finish() {
        finished = true
        event = nil
        observers.removeAll()
        silence()
        releaseMedia()
    }
    private func activationReplaced(_ id: UUID) {
        guard activationID.withLock({ $0 }) == id else { return }
        silence()
        event?(.interrupted)
        releaseMedia()
    }
    private func releaseMedia() {
        guard Self.mediaOwner === self else { return }
        removeCommands()
        Self.mediaOwner = nil
        UIApplication.shared.endReceivingRemoteControlEvents()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    private nonisolated func send(_ utterance: AVSpeechUtterance, event: @escaping @MainActor (UUID) -> ListeningAudioEvent) {
        let object = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let id = items[object] else { return }
            let value = event(id)
            if case .finished = value { items[object] = nil }
            if case .cancelled = value { items[object] = nil }
            self.event?(value)
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        send(utterance) { .began($0) }
    }
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance
    ) { send(utterance) { .range($0, range) } }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        send(utterance) { .finished($0) }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        send(utterance) { .cancelled($0) }
    }
}
