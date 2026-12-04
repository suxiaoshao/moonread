import AVFoundation
import MoonreadCoreBindings
import MoonreadDataTypes
import Synchronization
import UIKit
import XCTest

@testable import MoonreadData
@testable import MoonreadReader

@MainActor final class ListeningTests: ReaderRenderingFixture {
    func testBoundedSpeechUsesSharedProjectionAndOriginalUTF8Coordinates() throws {
        let raw = "　　原创甲😀，original text。\n\n\t原创乙。\n"
        let firstEnd = UInt64("　　原创甲😀，original text。\n".utf8.count)
        let secondStart = firstEnd + 1, end = UInt64(raw.utf8.count)
        let window = ReadingWindow.preview(
            chunks: [.init(index: 0, startUtf8: 100, endUtf8: 100 + end, text: raw)],
            paragraphs: [
                .init(startUtf8: 100, endUtf8: 100 + firstEnd, kind: .body, continuation: false, indented: true),
                .init(startUtf8: 100 + firstEnd, endUtf8: 100 + secondStart, kind: .blank, continuation: false, indented: false),
                .init(startUtf8: 100 + secondStart, endUtf8: 100 + end, kind: .body, continuation: false, indented: true),
            ], trailing: .end)
        let projection = ReadingText(window, indent: .smart)
        var cursor: UInt64 = 100, spoken = ""
        var segments = 0
        while let segment = ListeningTextProvider.segment(
            in: window, at: cursor, paragraphStart: false, indent: .smart, identity: .pending(bookId: "synthetic"))
        {
            XCTAssertGreaterThan(segment.end, cursor)
            let map = segment.text.coordinates
            for index in 0..<map.length {
                if let point = segment.sourcePoint(NSRange(location: index, length: 1)) {
                    XCTAssertGreaterThanOrEqual(point, segment.text.sourceStart)
                    XCTAssertLessThan(point, segment.end)
                }
            }
            spoken += segment.text.text
            cursor = segment.end
            segments += 1
            XCTAssertLessThan(segments, 10)
        }
        XCTAssertEqual(
            spoken.trimmingCharacters(in: .whitespacesAndNewlines), projection.text.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertFalse(spoken.contains("　"))
        XCTAssertFalse(spoken.contains("\t"))
        XCTAssertEqual(ListeningTextProvider.segment(in: window, at: 109, paragraphStart: true, indent: .smart, identity: nil)?.start, 106)
        let long = String(repeating: "甲😀", count: 700)
        let large = ReadingWindow.preview(
            chunks: [.init(index: 0, startUtf8: 0, endUtf8: UInt64(long.utf8.count), text: long)], trailing: .end)
        let a = try XCTUnwrap(ListeningTextProvider.segment(in: large, at: 0, paragraphStart: true, indent: .smart, identity: nil))
        let b = try XCTUnwrap(ListeningTextProvider.segment(in: large, at: a.end, paragraphStart: false, indent: .smart, identity: nil))
        XCTAssertLessThanOrEqual(a.text.text.utf16.count, 500)
        XCTAssertEqual(a.end, b.text.sourceStart)
        XCTAssertEqual(a.text.text + b.text.text, String(long.prefix((a.text.text + b.text.text).count)))
        XCTAssertNil(a.sourcePoint(NSRange(location: 5000, length: 1)))
        let emoji = SpeechSegment(text: ReadingText(text: "甲😀 A", sourceStart: 100), readingKey: nil)
        XCTAssertEqual(emoji.sourceRange(NSRange(location: 1, length: 2)), SourceSpan(startUtf8: 103, endUtf8: 107))
        XCTAssertNil(emoji.sourceRange(NSRange(location: NSNotFound, length: 1)))
        XCTAssertNil(emoji.sourceRange(NSRange(location: 0, length: Int.max)))
        XCTAssertTrue(ListeningVoicesView.matches("中文", name: "Synthetic", language: "zh-CN"))
        XCTAssertTrue(ListeningVoicesView.matches("粤语", name: "Synthetic", language: "yue-HK"))
        XCTAssertTrue(ListeningVoicesView.matches("粵語", name: "Synthetic", language: "yue-HK"))
        XCTAssertTrue(ListeningVoicesView.matches("English", name: "Synthetic", language: "en-US"))
        XCTAssertTrue(ListeningVoicesView.matches("美国", name: "Synthetic", language: "en-US"))
        XCTAssertTrue(ListeningVoicesView.matches("Synthetic", name: "Synthetic", language: "fr-FR"))
        XCTAssertFalse(ListeningVoicesView.matches("中文", name: "Synthetic", language: "fr-FR"))
    }

    func testQueueIsBoundedManualBrowsingDetachesAndReturnDoesNotReplay() async throws {
        let suite = "ListeningTest.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let audio = FakeListeningAudio()
        var offset: UInt64 = 0, writes: [UInt64] = [], reads = 0, blocked = false, starts = 0
        let prepared = expectation(description: "current and next queued")
        prepared.expectedFulfillmentCount = 2
        audio.enqueued = { prepared.fulfill() }
        let session = ListeningSession(
            defaults: defaults,
            context: {
                ListeningContext(
                    bookID: "fixture", readingKey: .pending(bookId: "identity"), generation: 1, offset: offset, indent: .smart,
                    title: "Synthetic", chapter: "One")
            },
            read: { context, offset, _ in
                reads += 1
                return ListeningRead(
                    segment: SpeechSegment(text: ReadingText(text: "原创😀。", sourceStart: offset), readingKey: context.readingKey),
                    atEnd: false)
            },
            position: {
                offset = $0
                writes.append($0)
            }, flush: {}, readabilityChanged: {}, admission: { blocked ? .blocked(.externalPresentation) : .allowed },
            willStart: { starts += 1 }, voiceAvailable: { _ in true }, audio: { audio })
        session.start()
        await fulfillment(of: [prepared], timeout: 2)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(audio.items.count, 2)
        let first = try XCTUnwrap(audio.items.first)
        audio.event?(.began(first.id))
        audio.event?(.range(first.id, NSRange(location: 2, length: 2)))
        session.userNavigated()
        XCTAssertTrue(session.running)
        XCTAssertEqual(session.following, .detached)
        let queued = audio.items.map(\.id), readsBeforeReturn = reads
        session.tick(uptime: 100)
        XCTAssertEqual(session.safeOffset, 6)
        session.returnToSpeech()
        XCTAssertEqual(session.following, .following)
        XCTAssertEqual(audio.items.map(\.id), queued)
        XCTAssertEqual(reads, readsBeforeReturn)
        blocked = true
        session.checkPresentation()
        blocked = false
        XCTAssertEqual(offset, 6, "UTF16 callback maps to original UTF8, not a UTF16 offset")
        XCTAssertEqual(session.phase, .paused)
        XCTAssertTrue(session.ownsPosition, "The still-old screen cannot reclaim the audio location")
        session.userNavigated()
        XCTAssertTrue(session.ownsPosition, "Paused browsing keeps the audio anchor")
        session.end()
        session.userNavigated()
        offset = 80
        let count = writes.count
        audio.event?(.finished(first.id))
        audio.event?(.range(first.id, NSRange(location: 0, length: 1)))
        XCTAssertEqual(writes.count, count)
        XCTAssertEqual(offset, 80)
        XCTAssertFalse(session.ownsPosition)
        // Listening alone may outlive its own dismissing accessory. A native
        // task above that accessory, or a task without it, still pauses audio.
        let viewport = ReadingViewportAccess(), controller = ReadingController()
        let root = ListeningTestModal()
        root.addChild(controller)
        let accessory = ListeningTestModal()
        viewport.controller = controller
        root.modal = accessory
        XCTAssertTrue(viewport.hasBlockingPresentation(allowingReaderAccessory: false, allowAccessoryTransitions: true))
        XCTAssertTrue(viewport.hasBlockingPresentation(allowingReaderAccessory: true))
        XCTAssertFalse(viewport.hasBlockingPresentation(allowingReaderAccessory: true, allowAccessoryTransitions: true))
        accessory.modal = UIViewController()
        XCTAssertTrue(viewport.hasBlockingPresentation(allowingReaderAccessory: true, allowAccessoryTransitions: true))
        blocked = true
        session.start()
        XCTAssertFalse(session.running)
        XCTAssertEqual(starts, 1)
        blocked = false
        session.start()
        XCTAssertEqual(starts, 2, "Remote play uses the same mutual-exclusion hook as App play")
        session.end()
        XCTAssertTrue(audio.finished)
    }

    func testSentenceSkipAccumulatesDuringResolutionAndKeepsAudioSession() async throws {
        let suite = "ListeningSkip.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let audio = FakeListeningAudio()
        let labels = ["甲。", "乙。", "丙。", "丁。", "戊。"]
        let step = UInt64(labels[0].utf8.count)
        func unit(_ index: Int) -> ListeningRead {
            guard labels.indices.contains(index) else { return ListeningRead(segment: nil, atEnd: true) }
            return ListeningRead(
                segment: SpeechSegment(
                    text: ReadingText(text: labels[index], sourceStart: UInt64(index) * step),
                    readingKey: nil, atBookStart: index == 0, atBookEnd: index == labels.count - 1), atEnd: false)
        }
        var directions: [ReadingDirection] = []
        let entered = expectation(description: "held skip started")
        let returned = expectation(description: "held skip returned after cancellation")
        let gate = SourceReadinessGate(entered: entered)
        var holdSkip = false
        func expectQueue(_ description: String) -> XCTestExpectation {
            let ready = expectation(description: description)
            audio.enqueued = { [weak audio] in if audio?.items.count == 2 { ready.fulfill() } }
            return ready
        }
        let session = ListeningSession(
            defaults: defaults,
            context: {
                ListeningContext(bookID: "fixture", readingKey: nil, generation: 1, offset: 0, indent: .original, title: "", chapter: "")
            }, read: { _, offset, _ in unit(Int(offset / step)) },
            adjacent: { _, direction, segment in
                directions.append(direction)
                if holdSkip {
                    await gate.wait()
                    returned.fulfill()
                }
                return unit(Int(segment.start / step) + (direction == .forward ? 1 : -1))
            }, position: { _ in }, flush: {}, readabilityChanged: {}, admission: { .allowed }, voiceAvailable: { _ in true },
            audio: { audio })
        session.setTimer(15)
        let initial = expectQueue("initial speech queue")
        session.start()
        await fulfillment(of: [initial], timeout: 2)
        let old = try XCTUnwrap(audio.items.first)
        let deadline = session.timerDeadline
        audio.event?(.began(old.id))
        XCTAssertFalse(session.canSkip(.backward))
        session.userNavigated()
        let skipped = expectQueue("settled skip queue")
        session.skip(.forward)
        session.skip(.forward)
        session.skip(.forward)
        session.skip(.backward)
        await fulfillment(of: [skipped], timeout: 2)
        XCTAssertEqual(audio.items.first?.text, labels[2])
        XCTAssertEqual(directions, [.forward, .forward, .forward, .backward])
        XCTAssertEqual(Array(audio.spoken.dropFirst(2)).first, labels[2])
        XCTAssertEqual(audio.deactivations, 0)
        XCTAssertEqual(session.safeOffset, 2 * step)
        XCTAssertEqual(session.following, .detached)
        XCTAssertEqual(session.timerDeadline, deadline)
        audio.event?(.range(old.id, NSRange(location: 0, length: 1)))
        XCTAssertEqual(session.safeOffset, 2 * step)

        session.pause()
        session.skip(.backward)
        await awaitState { session.safeOffset == step }
        XCTAssertEqual(session.phase, .paused)
        XCTAssertTrue(audio.items.isEmpty)

        let resumed = expectQueue("resumed speech queue")
        session.start()
        await fulfillment(of: [resumed], timeout: 2)
        holdSkip = true
        session.skip(.forward)
        await fulfillment(of: [entered], timeout: 2)
        audio.event?(.interrupted)
        await gate.release()
        await fulfillment(of: [returned], timeout: 2)
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.safeOffset, step)
        XCTAssertTrue(audio.items.isEmpty)
        session.end()
    }

    func testInterruptionsTimerAndSourceChangeRequireExplicitContinuation() async throws {
        let suite = "ListeningTest.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        let audio = FakeListeningAudio()
        var sha = "one", requests = 0, writes = 0, flushes = 0
        let ready = expectation(description: "queued")
        audio.enqueued = { if audio.items.count == 1 { ready.fulfill() } }
        let session = ListeningSession(
            defaults: defaults,
            context: {
                ListeningContext(
                    bookID: "fixture", readingKey: .pending(bookId: sha), generation: 1, offset: 0, indent: .smart, title: "Synthetic",
                    chapter: "One")
            },
            read: { context, offset, _ in
                requests += 1
                return ListeningRead(
                    segment: SpeechSegment(text: ReadingText(text: "原创。", sourceStart: offset), readingKey: context.readingKey),
                    atEnd: false)
            }, position: { _ in writes += 1 }, flush: { flushes += 1 }, readabilityChanged: {}, admission: { .allowed },
            voiceAvailable: { _ in true }, audio: { audio })
        session.setTimer(15)
        session.start()
        await fulfillment(of: [ready], timeout: 2)
        audio.event?(.interrupted)
        XCTAssertEqual(session.phase, .paused)
        let count = requests
        session.tick()
        XCTAssertEqual(requests, count, "An ended interruption never restarts speech")
        let deadline = try XCTUnwrap(session.timerDeadline)
        session.tick(now: deadline)
        XCTAssertEqual(session.phase, .idle, "The deadline still expires while paused")
        XCTAssertTrue(audio.finished)
        // A new source cannot receive callbacks from the former opening.
        audio.enqueued = nil
        session.start()
        let priorWrites = writes, priorFlushes = flushes
        sha = "two"
        session.sourceChanged()
        XCTAssertEqual(writes, priorWrites, "Old source coordinates cannot be written to a new identity")
        XCTAssertEqual(flushes, priorFlushes)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertNotNil(session.notice)
        session.end()
        let notifications = NotificationCenter()
        let system = SystemListeningAudio(notifications: notifications)
        let reset = expectation(description: "background notification safely crosses to MainActor")
        system.event = { event in
            if case .reset = event {
                MainActor.preconditionIsolated()
                reset.fulfill()
            }
        }
        await Task.detached {
            notifications.post(name: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance())
        }.value
        await fulfillment(of: [reset], timeout: 2)
        system.finish()
    }

    func testAudioSessionActivationWaitsForPriorDeactivation() async throws {
        let operations = Mutex<[String]>([])
        let deactivating = expectation(description: "system deactivation started")
        let submitted = expectation(description: "new activation requested")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let audioSession = ListeningAudioSessionQueue(
            activate: {
                XCTAssertFalse(Thread.isMainThread)
                operations.withLock { $0.append("activate") }
            },
            deactivate: {
                XCTAssertFalse(Thread.isMainThread)
                operations.withLock { $0.append("deactivate begin") }
                deactivating.fulfill()
                _ = release.wait(timeout: .now() + 3)
                operations.withLock { $0.append("deactivate end") }
            })
        let old = UUID(), current = UUID()
        try await audioSession.activate(old)
        audioSession.deactivate(old)
        await fulfillment(of: [deactivating], timeout: 2)
        let activation = Task {
            submitted.fulfill()
            try await audioSession.activate(current)
        }
        await fulfillment(of: [submitted], timeout: 2)
        XCTAssertTrue(audioSession.owns(current))
        XCTAssertFalse(audioSession.acceptsCommands(from: old))
        audioSession.deactivate(old)
        XCTAssertTrue(audioSession.owns(current))
        XCTAssertEqual(operations.withLock { $0 }, ["activate", "deactivate begin"])
        release.signal()
        try await activation.value
        XCTAssertEqual(operations.withLock { $0 }, ["activate", "deactivate begin", "deactivate end", "activate"])
    }

    func testStopWhileActivatingDropsOldSpeechAndRemoteCommandsAfterReopen() async throws {
        let old = FakeListeningAudio(), current = FakeListeningAudio()
        let entered = expectation(description: "old activation began")
        let returned = expectation(description: "old activation returned")
        let gate = SourceReadinessGate(entered: entered)
        old.activation = {
            await gate.wait()
            returned.fulfill()
        }
        let currentSpeaking = expectation(description: "new opening speaking")
        current.enqueued = { [weak current] in if current?.items.count == 1 { currentSpeaking.fulfill() } }
        var audio: FakeListeningAudio = old
        let session = try syntheticActivationSession { audio }
        session.start()
        await fulfillment(of: [entered], timeout: 2)
        let staleEvent = try XCTUnwrap(old.event)
        XCTAssertEqual(session.phase, .preparing)
        session.end()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(old.finished)
        XCTAssertNil(old.event)
        staleEvent(.command(.play))
        XCTAssertEqual(session.phase, .idle)

        audio = current
        session.start()
        await fulfillment(of: [currentSpeaking], timeout: 2)
        staleEvent(.command(.stop))
        staleEvent(.reset)
        await gate.release()
        await fulfillment(of: [returned], timeout: 2)
        await Task.yield()
        XCTAssertTrue(old.spoken.isEmpty)
        XCTAssertEqual(session.phase, .playing)
        XCTAssertFalse(current.finished)
        session.end()
    }

    func testPreviewReplacesPendingResumeAndLatePreviewCannotStopReading() async throws {
        let audio = FakeListeningAudio()
        let session = try syntheticActivationSession { audio }
        let firstEntered = expectation(description: "first activation began")
        let firstReturned = expectation(description: "first activation returned")
        let first = SourceReadinessGate(entered: firstEntered)
        audio.activation = {
            await first.wait()
            firstReturned.fulfill()
        }
        session.start()
        await fulfillment(of: [firstEntered], timeout: 2)
        session.pause()
        XCTAssertEqual(session.phase, .paused)

        let resumedEntered = expectation(description: "resumed activation began")
        let resumedReturned = expectation(description: "resumed activation returned")
        let resumed = SourceReadinessGate(entered: resumedEntered)
        audio.activation = {
            await resumed.wait()
            resumedReturned.fulfill()
        }
        session.start()
        await fulfillment(of: [resumedEntered], timeout: 2)
        let previewSpeaking = expectation(description: "only preview spoke")
        audio.activation = nil
        audio.enqueued = { previewSpeaking.fulfill() }
        session.preview(voiceID: "synthetic-preview")
        await fulfillment(of: [previewSpeaking], timeout: 2)
        let preview = try XCTUnwrap(audio.items.first)
        await first.release()
        await resumed.release()
        await fulfillment(of: [firstReturned, resumedReturned], timeout: 2)
        await Task.yield()
        XCTAssertEqual(audio.spoken, [preview.text])
        XCTAssertTrue(session.previewing)
        XCTAssertEqual(session.phase, .paused)

        let reading = expectation(description: "book resumes after preview")
        audio.enqueued = { [weak audio] in if audio?.items.count == 1 { reading.fulfill() } }
        session.start()
        await fulfillment(of: [reading], timeout: 2)
        audio.event?(.finished(preview.id))
        XCTAssertEqual(session.phase, .playing)
        XCTAssertFalse(session.previewing)
        XCTAssertFalse(audio.items.isEmpty)
        session.end()
    }

    private func syntheticActivationSession(audio: @escaping () -> any ListeningAudio) throws -> ListeningSession {
        let suite = "ListeningActivation.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set("synthetic", forKey: "Moonread.listening.voice")
        return ListeningSession(
            defaults: defaults,
            context: {
                ListeningContext(
                    bookID: "fixture", readingKey: nil, generation: 1, offset: 0, indent: .original,
                    title: "Synthetic", chapter: "")
            },
            read: { _, offset, _ in
                ListeningRead(segment: SpeechSegment(text: ReadingText(text: "原创。", sourceStart: offset), readingKey: nil), atEnd: false)
            }, position: { _ in }, flush: {}, readabilityChanged: {}, admission: { .allowed }, voiceAvailable: { _ in true }, audio: audio)
    }
}
