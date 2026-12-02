import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import SwiftUI
import UIKit

extension ReaderSession {
    var continuationMessage: String? {
        guard let location = continuation?.location else { return nil }
        let percentage = location.percentage.formatted(.number.precision(.fractionLength(0)))
        if let chapter = location.chapter { return String(localized: "已同步到\(chapter.title)（约 \(percentage)%）") }
        return String(localized: "已同步到约 \(percentage)%")
    }
    func collapseContinuation() {
        guard continuation != nil, !continuationCollapsed else { return }
        continuationCollapsed = true
        continuationTimer?.cancel()
        continuationTimer = nil
    }
    func stayAtLocalPosition() {
        continuationSuppressed = true
        clearContinuation()
    }
    func invalidateSyncedContinuation() {
        continuationRefresh = UUID()
        continuationSuppressed = true
        clearContinuation()
    }
    func clearContinuation() {
        continuation = nil
        continuationCollapsed = false
        continuationTimer?.cancel()
        continuationTimer = nil
    }
    func resetContinuation() {
        continuationRefresh = UUID()
        clearContinuation()
        continuationSuppressed = false
        seenContinuationTokens.removeAll()
        firstContinuationReady = false
    }
    private var continuationReferenceOffset: UInt64 { listeningPosition ?? browseOrigin ?? anchor }

    func expireSyncedContinuation(at position: UInt64) {
        guard let candidate = continuation,
            !ReaderOpeningRead.isContinuationAhead(candidate.location.offsetUtf8, of: position)
        else { return }
        clearContinuation()
    }

    func applySyncedContinuation(_ result: ReadingResumeContext) {
        switch result {
        case .none:
            // A local save can replace the winner before the reader reaches
            // the previously offered position.
            break
        case .quarantined(let reason):
            clearContinuation()
            presentCompatibilityNotice(ReaderMessages.error(UserSyncCompatibilityError(reason: reason)))
        case .candidate(_, let candidate):
            presentContinuation(candidate)
        }
    }

    func presentContinuation(_ candidate: ReadingContinuationCandidate) {
        guard !continuationSuppressed, !isLeaving, candidate.contentSHA == book?.readingKey.formalSHA256,
            ReaderOpeningRead.isContinuationAhead(candidate.location.offsetUtf8, of: continuationReferenceOffset),
            seenContinuationTokens.insert(candidate.token).inserted
        else { return }
        clearContinuation()
        continuation = candidate
        continuationTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard self?.continuation?.token == candidate.token, !UIAccessibility.isVoiceOverRunning else { return }
            self?.collapseContinuation()
        }
        if UIAccessibility.isVoiceOverRunning, let message = continuationMessage {
            let queued = NSAttributedString(string: message, attributes: [.accessibilitySpeechQueueAnnouncement: true])
            UIAccessibility.post(notification: .announcement, argument: queued)
        }
    }
    func refreshSyncedContinuation() async {
        guard !isLeaving, !continuationSuppressed, let id = readingID, window != nil,
            snapshot?.preparation.isComplete == true
        else { return }
        firstContinuationReady = true
        let attempt = opening.request?.id, refresh = UUID()
        continuationRefresh = refresh
        do {
            let context = try await readContinuation(id, continuationReferenceOffset)
            guard current(id, attempt: attempt), refresh == continuationRefresh else { return }
            applySyncedContinuation(context)
        } catch is CancellationError {} catch {
            guard current(id, attempt: attempt), refresh == continuationRefresh else { return }
            reportAutomaticReadingError(error)
        }
    }
    @discardableResult
    func acceptSyncedContinuation() async -> Bool {
        guard !isLeaving, !navigating, let id = readingID else { return false }
        expireSyncedContinuation(at: continuationReferenceOffset)
        guard let candidate = continuation else { return false }
        let attempt = opening.request?.id
        let request = beginNavigation(.positionAdoption)
        activity.breakVisit()
        defer { finishNavigation(request) }
        do {
            let frame = try await service.frame(id, offset: candidate.location.offsetUtf8)
            guard currentNavigation(request), current(id, attempt: attempt), continuation?.token == candidate.token,
                frame.snapshot.book.readingKey.formalSHA256 == candidate.contentSHA
            else { return false }
            let target = frame.projectionAnchor ?? candidate.location.offsetUtf8
            let departure = visibleHistoryPosition
            let toolContext = toolsSession.render.context
            let wasListening = listeningOwnsPosition || activeListening?.active == true
            guard
                try await adoptReadingPosition(
                    target, bookID: id, request: request,
                    expectedConfiguration: candidate.configuration, whileCurrent: { continuation?.token == candidate.token })
            else { return false }
            snapshot = frame.snapshot
            window = ReadingWindow(frame: frame)
            displayAnchor = target
            surface = .body(SourceAnchor(target))
            navigation = ReadingNavigation(placement: .start)
            navigationRevision += 1
            history = updateReadingHistory(
                history: history,
                event: .jump(
                    departure: departure,
                    target: .init(offsetUtf8: target, title: candidate.location.chapter?.title ?? book?.title ?? "")))
            finishBrowse()
            refreshChapter(at: target, bookID: id)
            refreshAnnotations()
            clearContinuation()
            if wasListening, toolsSession.render.compact == .listening { toolsSession.send(.finishedBrowse(toolContext)) }
            return true
        } catch {
            if currentNavigation(request), !(error is CancellationError) { self.error = ReaderMessages.error(error) }
            return false
        }
    }

    /// Own the async selection read for copy, search and AI alike. The original
    /// envelope survives page/window changes; no last-page excerpt is cached.
}
