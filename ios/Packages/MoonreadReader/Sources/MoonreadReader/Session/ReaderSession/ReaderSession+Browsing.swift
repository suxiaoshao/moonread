import MoonreadDataTypes
import MoonreadData
import MoonreadCoreBindings
import SwiftUI
import UIKit

enum ReaderExecution {
    case manual
    case listening(ListeningSession)
    case automatic(ReaderAutoReading)
}

struct ReaderReadingTarget {
    let start: UInt64
    var end: UInt64?
    var placement: ReadingTargetPlacement = .context
    var bottomObstruction: CGFloat = 0
    var restoring: ReadingViewport?
    var historyID: String?
}

enum ReaderNavigationIntent {
    case userJump(ReaderReadingTarget)
    case returnToPreview(ReaderReadingTarget)
    case returnToSpeech(ListeningSession)
    case listeningFollow(ListeningSession)
    case speechExit(UInt64)
    case positionAdoption

    var blocksPositionInput: Bool {
        switch self {
        case .listeningFollow, .speechExit: false
        default: true
        }
    }
}

struct ReaderNavigationRequest {
    let generation: Int
    let opening: UUID?
    let intent: ReaderNavigationIntent
}

struct ReaderBrowseContext {
    let origin: UInt64
    let viewport: ReadingViewport?
    var target: UInt64
    var focus: TextRange?
    var history: ReadingHistory
}

enum ReaderBrowseState {
    case reading(ReadingHistory)
    case preview(ReaderBrowseContext)

    var preview: ReaderBrowseContext? {
        if case .preview(let context) = self { return context }
        return nil
    }
    var history: ReadingHistory {
        get {
            switch self {
            case .reading(let history): history
            case .preview(let context): context.history
            }
        }
        set {
            switch self {
            case .reading: self = .reading(newValue)
            case .preview(var context):
                context.history = newValue
                self = .preview(context)
            }
        }
    }
}

extension ReaderSession {
    func recordHistoryJump(from offset: UInt64?, title: String, to target: UInt64, targetTitle: String) {
        var previous = history
        let cursor = Int(previous.cursor)
        var departure = offset ?? target
        var departureTitle = offset == nil ? targetTitle : title
        if !historyFollowsPosition, previous.entries.indices.contains(cursor) {
            if offset == target { return }
            let selected = previous.entries[cursor]
            if let offset, !previous.entries.prefix(cursor + 1).contains(where: { $0.offsetUtf8 == offset }) {
                // Preserve a return point for this jump without replacing the previous landing.
                previous = visitReadingPosition(history: previous, fromUtf8: selected.offsetUtf8, fromTitle: selected.title,
                                                toUtf8: offset, toTitle: title)
            } else {
                departure = selected.offsetUtf8
                departureTitle = selected.title
            }
        }
        history = visitReadingPosition(history: previous, fromUtf8: departure, fromTitle: departureTitle,
                                       toUtf8: target, toTitle: targetTitle)
        historyFollowsPosition = true
    }

    func browse(to start: UInt64, end: UInt64? = nil, placement: ReadingTargetPlacement = .context,
                bottomObstruction: CGFloat = 0, restoring: ReadingViewport? = nil, historyID: String? = nil) {
        let target = ReaderReadingTarget(start: start, end: end, placement: placement,
            bottomObstruction: bottomObstruction, restoring: restoring, historyID: historyID)
        toolsSession.send(.navigate(.userJump(target)))
    }

    func executeBrowse(_ target: ReaderReadingTarget, intent: ReaderNavigationIntent) {
        guard !isLeaving, let id = readingID else { return }
        let start = target.start, end = target.end, placement = target.placement
        let restoring = target.restoring, historyID = target.historyID, bottomObstruction = target.bottomObstruction
        activity.breakVisit()
        let firstPreview = browseOrigin == nil
        let origin = browseOrigin ?? anchor
        let leaving = anchor
        let leavingTitle = chapter?.title ?? book?.title ?? ""
        let leavingWasCover = showingCover
        let originalViewport = browseOrigin == nil ? viewportAccess.capture() : browseViewport
        let visibleWindow = placement == .context && restoring == nil
            ? viewportAccess.controller?.visibleWindow(containing: start, end: end, bottomObstruction: bottomObstruction) : nil
        if firstPreview {
            browseState = .preview(.init(origin: origin, viewport: originalViewport, target: leaving,
                                         focus: nil, history: history))
            // The already-accepted formal saveTask keeps its captured point.
            // Do not cancel its debounce or create another origin timestamp.
            // Preview moves cannot replace it; Continue/exit await it in order.
        }
        let request = beginNavigation(intent)
        navigationTask = Task {
            defer { finishNavigation(request) }
            do {
                let frame = try await service.frame(id, offset: start)
                guard currentNavigation(request) else { return }
                let target = min(start, frame.snapshot.book.byteCount)
                let heading = frame.chapter
                if case .returnToPreview = intent {
                    if leaving != target { historyFollowsPosition = false }
                } else if let historyID {
                    let updated = historyFollowsPosition && !leavingWasCover
                        ? updateHistoryPosition(history: history, offsetUtf8: leaving, title: leavingTitle) : history
                    history = try selectReadingHistory(history: updated, id: historyID)
                    historyFollowsPosition = true
                } else if placement == .cover {
                    historyFollowsPosition = false
                } else if restoring == nil {
                    recordHistoryJump(from: leavingWasCover ? nil : leaving, title: leavingTitle, to: target,
                                      targetTitle: heading?.title ?? book?.title ?? "")
                }
                snapshot = frame.snapshot
                windowTask?.cancel(); windowTask = nil
                window = visibleWindow.flatMap { $0.sharesProjection(with: frame) ? $0 : nil } ?? ReadingWindow(frame: frame)
                displayAnchor = frame.projectionAnchor
                surface = placement == .cover || restoring?.isCover == true ? .cover : .body(SourceAnchor(target))
                browseState = .preview(.init(origin: origin, viewport: originalViewport, target: target,
                    focus: end.map { TextRange(startUtf8: start, endUtf8: $0, text: "") }, history: history))
                navigation = ReadingNavigation(placement: placement, bottomObstruction: bottomObstruction, restoring: restoring)
                navigationRevision += 1
                chapter = heading
                refreshAnnotations()
            } catch is CancellationError { }
            catch { if currentNavigation(request) { self.error = ReaderMessages.error(error) } }
        }
    }

    func returnFromBrowse() async {
        guard !isLeaving, let original = browseOrigin else { return }
        let target = ReaderReadingTarget(start: original, placement: .start, restoring: browseViewport)
        toolsSession.send(.navigate(.returnToPreview(target)))
        let revision = navigationGeneration
        await navigationTask?.value
        if !isLeaving, revision == navigationGeneration, !navigating, anchor == original { finishBrowse() }
    }

    func continueReading() async {
        guard !isLeaving, !navigating, let id = readingID else { return }
        let position = showingCover ? nil : anchor
        let request = beginNavigation(.positionAdoption)
        defer { finishNavigation(request) }
        do {
            guard try await adoptReadingPosition(position, bookID: id, request: request) else { return }
            finishBrowse(); navigation = nil
        } catch { if currentNavigation(request) { self.error = ReaderMessages.error(error) } }
    }

}
