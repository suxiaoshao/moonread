import UIKit

/// Keep VoiceOver on the current viewport. Focusing UITextView itself can
/// reveal its document origin, even when the cover's children are hidden.
@MainActor
final class ScrollReadingAccessibilityElement: UIAccessibilityElement {
    weak var text: ScrollReadingTextView?

    init(text: ScrollReadingTextView, surface: UIView) {
        self.text = text
        super.init(accessibilityContainer: surface)
        accessibilityIdentifier = "scrollReadingViewport"
        accessibilityTraits = .staticText
    }

    override var accessibilityLabel: String? {
        get { text?.accessibilityLabel }
        set {}
    }

    override var accessibilityFrame: CGRect {
        get {
            guard let text else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(text.bounds, in: text)
        }
        set {}
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { text?.accessibilityCustomActions }
        set {}
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        text?.accessibilityScroll(direction) ?? false
    }
}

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
    func updateScrollAccessibilityElement() {
        if let text = scrollText, voiceOverEnabled, !isCoverVisible, text.selectedRange.length == 0 {
            guard scrollAccessibilityElement?.text !== text else { return }
            let element = ScrollReadingAccessibilityElement(text: text, surface: readingSurface)
            scrollAccessibilityElement = element
            readingSurface.accessibilityElements = [element]
            text.isAccessibilityElement = false
        } else if let element = scrollAccessibilityElement {
            element.text?.isAccessibilityElement = true
            scrollAccessibilityElement = nil
            readingSurface.accessibilityElements = nil
        }
    }

    private var accessibleReadingBody: (any NSObjectProtocol)? {
        (scrollAccessibilityElement as (any NSObjectProtocol)?) ?? activeTextView
    }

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
            let item: UIAccessibilityCustomRotorItemResult? = predicate.currentItem
            let current = isCoverVisible ? nil : rotorPosition(from: item)
            guard let target = ReaderRotorStops.next(in: rotorStops[keyPath: stops], from: current, forward: forward),
                let element = accessibleReadingBody ?? item?.targetElement,
                navigateFromRotor(target)
            else { return nil }
            // The renderer moves the VoiceOver focus to the actual destination
            // after the existing asynchronous reading navigation has laid it out.
            return UIAccessibilityCustomRotorItemResult(targetElement: element, targetRange: nil)
        }
    }

    private func rotorPosition(from item: UIAccessibilityCustomRotorItemResult?) -> UInt64? {
        if let item, let text = item.targetElement as? ReadingTextView, visibleTextViews.contains(where: { $0 === text }) {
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
            guard let self, generation == reportGeneration, activeTextView?.window != nil, let element = accessibleReadingBody else {
                return
            }
            UIAccessibility.post(notification: .layoutChanged, argument: element)
        }
    }
}
