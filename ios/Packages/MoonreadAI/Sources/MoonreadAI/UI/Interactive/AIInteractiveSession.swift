import Foundation
import Observation

/// Only this presentation owns inputs and local state. No edits enter model history or the book.
@MainActor @Observable
final class AIInteractiveSession {
    private(set) var element: AIWidgetNode?
    @ObservationIgnored private var trace: AIResponseTrace?
    @ObservationIgnored private var showedGraph = false
    #if DEBUG
        @ObservationIgnored private var ready = false
        @ObservationIgnored private var interacted = false

        func controlAppeared() {
            guard !ready, error.isEmpty else { return }
            ready = true
            trace?.mark("firstActionable", count: accepted.utf8.count)
        }
    #endif

    func graphAppeared() {
        guard !showedGraph else { return }
        showedGraph = true
        trace?.mark("graphAppeared", count: accepted.utf8.count)
    }

    private(set) var error = ""
    private(set) var editError = ""
    var drafts: [String: String] = [:]
    var expanded: [String: String] = [:]
    var excerpt: AIInteractiveBlock.Excerpt?
    private(set) var activated = false
    private(set) var evaluating = false
    @ObservationIgnored private var state: Any = NSNull()
    @ObservationIgnored private var accepted = ""
    @ObservationIgnored private var preview = false
    @ObservationIgnored private var received = ""
    @ObservationIgnored private var final = false
    @ObservationIgnored private var budget: (any AIInteractiveEvaluator)?
    @ObservationIgnored private var pending = [Work]()
    private enum Work {
        case project(String, final: Bool)
        case interaction(String, Any, coalesce: Bool)
    }

    deinit { budget?.cancel() }

    func receive(_ block: AIInteractiveBlock, open: Bool = false) {
        if block.interrupted {
            stop()
            return
        }
        guard open || block.live || activated else { return }
        guard error.isEmpty, !final else { return }
        guard block.source.utf8.starts(with: received.utf8) else {
            stop()
            return
        }
        if budget == nil { budget = AIInteractiveHost.make?() }
        guard budget != nil else {
            stop()
            return
        }
        if !activated && !open { trace = block.trace }
        activated = true
        let previous = received
        received = block.source
        final = block.complete
        if final || (received.utf8.dropFirst(previous.utf8.count).contains(62) && received.contains("<VStack>")) {
            enqueue(.project(received, final: final))
        }
    }

    private func stop() {
        budget?.cancel()
        budget = nil
        pending.removeAll()
        evaluating = false
        error = String(localized: "交互回答未完成，可查看文字回答。")
    }

    func move(_ key: String, _ number: Double) {
        guard let control = element?.control(key) else { return }
        enqueue(.interaction(key, number, coalesce: control.tag == "Slider"))
    }
    func press(_ key: String, _ string: String) {
        guard let control = element?.control(key) else { return }
        let value: Any = ["Entry", "Flashcard", "Drawing"].contains(control.tag) ? string as Any : NSNull()
        enqueue(.interaction(key, value, coalesce: false))
    }
    private func enqueue(_ work: Work) {
        switch (pending.last, work) {
        case (.project(_, false), .project): pending.removeLast()
        case let (.interaction(k, _, true), .interaction(j, _, true)) where k == j: pending.removeLast()
        default: break
        }
        if case .interaction = work, pending.count >= 16 {
            editError = String(localized: "操作过快，请稍后再试。")
            return
        }
        pending.append(work)
        drain()
    }
    private func drain() {
        guard !evaluating, !pending.isEmpty, let token = budget else { return }
        let work = pending.removeFirst()
        var request = ["state": state]
        let source: String
        let partial: Bool
        switch work {
        case .project(let text, let final):
            source = text
            partial = !final
        case .interaction(let key, let value, _):
            source = accepted
            partial = preview
            request["event"] = ["id": key, "value": value]
        }
        guard let bytes = try? JSONSerialization.data(withJSONObject: request) else {
            stop()
            return
        }
        let json = String(decoding: bytes, as: UTF8.self)
        evaluating = true
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { try token.run(source, json, partial) }.result
            guard let self, self.budget === token else { return }
            do {
                let data = try outcome.get()
                guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let view = obj["view"] as? [String: Any], let next = obj["state"]
                else { throw AIWidgetIssue.invalid }
                let root = try AIWidgetNode(view)
                self.state = next
                if self.element == nil { self.trace?.mark("firstRoot", count: source.utf8.count) }
                self.element = root
                self.accepted = source
                self.preview = partial
                if case .interaction(let id, let input, _) = work {
                    #if DEBUG
                        if !self.interacted {
                            self.interacted = true
                            self.trace?.mark("firstInteraction", count: source.utf8.count)
                        }
                    #endif
                    self.editError = ""
                    if let str = input as? String, self.drafts[id] == str { self.drafts[id] = "" }
                }
            } catch {
                if case .interaction = work {
                    self.editError = String(localized: "这次操作未生效，已保留原状态。")
                } else if !partial {
                    self.stop()
                    self.error = String(localized: "交互内容无法安全显示，可查看文字回答。")
                }
            }
            self.evaluating = false
            self.drain()
        }
    }
}
