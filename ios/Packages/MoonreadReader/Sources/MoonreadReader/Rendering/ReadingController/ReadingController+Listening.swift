import MoonreadCoreBindings
import UIKit

extension ReadingController {
    func updateListeningGestures(_ step: ((ListeningSwipeAction) -> Void)?) {
        let changed = (stepListeningSentence == nil) != (step == nil)
        stepListeningSentence = step
        guard changed else { return }
        listeningSwipe.isEnabled = step != nil
        for text in visibleTextViews { configureAccessibility(text) }
    }

    @objc func swipedListeningSentence(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            stepListeningSentence?(.begin)
            stepListeningSentence?(.preview(listeningStep(pan)))
        case .changed: stepListeningSentence?(.preview(listeningStep(pan)))
        case .ended: stepListeningSentence?(.finish(listeningStep(pan)))
        case .cancelled, .failed: stepListeningSentence?(.cancel)
        default: break
        }
    }

    private func listeningStep(_ pan: UIPanGestureRecognizer) -> ListeningSentenceStep? {
        let offset = pan.translation(in: readingSurface)
        let distance = abs(offset.y)
        guard distance >= 24, distance > abs(offset.x) else { return nil }
        let count = 1 + Int(min((distance - 24) / listeningSwipeSensitivity.pointsPerSentence, 9))
        return ListeningSentenceStep(direction: offset.y < 0 ? .previous : .next, count: count)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === listeningSwipe else { return true }
        let velocity = listeningSwipe.velocity(in: readingSurface)
        return stepListeningSentence != nil && !isCoverVisible && selectionStart == nil
            && abs(velocity.y) > abs(velocity.x)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Let a vertical listening swipe claim the touch before ordinary scrolling.
        gestureRecognizer === listeningSwipe && otherGestureRecognizer === scrollText?.panGestureRecognizer
    }

    func updateListening(cursor: ListeningCursor?, following: Bool) {
        let changed = listeningCursor?.sentence != cursor?.sentence
        listeningCursor = cursor; listeningFollows = following
        if changed { for text in visibleTextViews { decorateListening(text) } }
        applyListeningFollow()
    }

    /// Pure display navigation: no user interaction, history, query or save.
    /// Keep a spoken unit still while it is visible, including the right leaf.
    func applyListeningFollow() {
        guard listeningFollows, let cursor = listeningCursor, !needsRebuild, !rebuilding,
              !isInteracting, viewIfLoaded?.window != nil else { return }
        let target = cursor.unit.startUtf8
        if let text = scrollText {
            guard let rect = targetRect(target, end: cursor.unit.endUtf8, in: text) else { return }
            let visible = contextViewport(in: text, bottomObstruction: 0)
            guard let y = ReadingNavigation(placement: .context).scrollTarget(lineY: rect.minY,
                textInset: text.textContainerInset.top, target: rect, visible: visible, keepVisible: true) else { return }
            let maximum = max(0, text.contentSize.height + text.contentInset.bottom - text.bounds.height)
            text.setContentOffset(CGPoint(x: 0, y: min(maximum, max(0, y))), animated: false)
            layoutAnchor = target
        } else {
            guard !pages.isEmpty, window.map({ target >= $0.start && target < $0.end }) == true,
                  !currentLeaves.contains(where: { target >= $0.page.start && target < $0.page.end }) else { return }
            anchor = target; layoutAnchor = target
            pendingNavigation = (ReadingNavigation(placement: .context), true)
            applyNavigation()
        }
    }

    func decorateListening(_ text: UITextView) {
        guard let layout = text.layoutManager as? ReadingLayoutManager else { return }
        let mapping = textCoordinates(text), base = textBase(text)
        let end = base + UInt64(mapping.byteCount)
        guard let sentence = listeningCursor?.sentence, text.selectedRange.length == 0,
              retainedSelection == nil, focusRange == nil, sentence.startUtf8 < end, sentence.endUtf8 > base,
              let range = mapping.displayRange(Int(max(base, sentence.startUtf8) - base)..<Int(min(end, sentence.endUtf8) - base)) else {
            layout.setListeningDecoration(nil); return
        }
        layout.setListeningDecoration(.init(range: range, color: theme.accent.withAlphaComponent(theme.style == .dark ? 0.18 : 0.14)))
    }
}
