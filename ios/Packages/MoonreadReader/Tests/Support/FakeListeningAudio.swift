import UIKit

@testable import MoonreadReader

@MainActor final class FakeListeningAudio: ListeningAudio {
    struct Item {
        let id: UUID
        let text: String
    }
    var event: ((ListeningAudioEvent) -> Void)?
    var activation: (() async throws -> Void)?
    var items: [Item] = []
    var enqueued: (() -> Void)?
    var finished = false
    var deactivations = 0
    var spoken: [String] = []
    func activate() async throws {
        finished = false
        try await activation?()
    }
    func speak(id: UUID, text: String, voice: String, rate: Float) {
        items.append(Item(id: id, text: text))
        spoken.append(text)
        enqueued?()
    }
    func discardUtterances() { items.removeAll() }
    func silence() {
        discardUtterances()
        deactivations += 1
    }
    func publish(_ metadata: ListeningMetadata, playing: Bool) {}
    func finish() {
        silence()
        finished = true
    }
}
