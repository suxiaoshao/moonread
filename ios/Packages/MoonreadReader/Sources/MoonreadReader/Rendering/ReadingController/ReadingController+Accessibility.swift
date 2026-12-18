import UIKit

/// These are rendezvous points in the source, independent of the loaded text
/// window and of how many pages fit in the current reading surface.
struct ReaderRotorStops: Equatable {
    let chapters: [UInt64]
    let bookmarks: [UInt64]

    init(chapters: [UInt64] = [], bookmarks: [UInt64] = []) {
        self.chapters = Array(Set(chapters)).sorted()
        self.bookmarks = Array(Set(bookmarks)).sorted()
    }

    static func next(in stops: [UInt64], from current: UInt64?, forward: Bool) -> UInt64? {
        guard let current else { return forward ? stops.first : nil }
        var low = 0, high = stops.count
        while low < high {
            let middle = low + (high - low) / 2
            let point = stops[middle]
            if point < current || (forward && point == current) { low = middle + 1 } else { high = middle }
        }
        let index = forward ? low : low - 1
        return stops.indices.contains(index) ? stops[index] : nil
    }
}

extension ReadingController {
    func updateAccessibilityRotors(_ stops: ReaderRotorStops) {
        guard rotorStops != stops else { return }
        rotorStops = stops
        view.accessibilityCustomRotors = [
            stops.chapters.isEmpty ? nil : chapterRotor,
            stops.bookmarks.isEmpty ? nil : bookmarkRotor,
        ].compactMap { $0 }
    }

    func makeReaderRotor(name: String, stops: KeyPath<ReaderRotorStops, [UInt64]>) -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: name) { [weak self] predicate in
            guard let self, !isInteracting, !rebuilding, !needsRebuild, pendingNavigation == nil else { return nil }
            let forward = predicate.searchDirection == .next
            let current = isCoverVisible ? nil : rotorPosition(from: predicate.currentItem)
            guard let target = ReaderRotorStops.next(in: rotorStops[keyPath: stops], from: current, forward: forward),
                let element = activeTextView ?? (predicate.currentItem.targetElement as? UIView),
                navigateFromRotor(target)
            else { return nil }
            // The renderer moves the VoiceOver focus to the actual destination
            // after the existing asynchronous reading navigation has laid it out.
            return UIAccessibilityCustomRotorItemResult(targetElement: element, targetRange: nil)
        }
    }

    private func rotorPosition(from item: UIAccessibilityCustomRotorItemResult) -> UInt64? {
        if let text = item.targetElement as? ReadingTextView, visibleTextViews.contains(where: { $0 === text }) {
            if let range = item.targetRange,
                let point = text.readingText.coordinates.sourcePoint(text.offset(from: text.beginningOfDocument, to: range.start))
            {
                return text.readingText.sourceStart + UInt64(point)
            }
            if let leaf = currentLeaves.first(where: { $0.viewIfLoaded === text }), leaf !== anchorLeaf {
                return leaf.page.firstVisibleOffset
            }
        }
        return lastRotorPosition ?? captureViewport()?.offset ?? anchor
    }

    func refocusAccessibleBody() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let generation = reportGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == reportGeneration, let text = activeTextView, text.window != nil else { return }
            UIAccessibility.post(notification: .layoutChanged, argument: text)
        }
    }
}
