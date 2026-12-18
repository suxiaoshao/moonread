import MoonreadCoreBindings
import SwiftUI
import UIKit

struct PageIndex: Equatable {
    let value: Int
    init(_ value: Int) { self.value = value }
}

enum RenderedPage: Equatable {
    case cover
    case body(PageIndex)

    var bodyIndex: Int? { if case .body(let index) = self { index.value } else { nil } }
}

extension ReadingController {
    func bodyPageRange(start: Int, endingBefore end: Int?) -> Range<Int> {
        start..<min(end ?? pages.count, start + max(1, leafFrames.count))
    }

    func makePage(at page: RenderedPage, endingBefore end: Int? = nil) -> UIViewController {
        guard case .body(let body) = page else { return makeCover() }
        let index = body.value
        guard leafFrames.count > 1 else { return makeLeaf(at: index) }
        let indices = bodyPageRange(start: index, endingBefore: end)
        let group = ReadingPageGroupController(
            leaves: indices.map(makeLeaf), frames: leafFrames,
            waitingForText: end == nil && indices.count < leafFrames.count && window?.isEndOfBook != true)
        group.view.backgroundColor = .clear
        for leaf in group.leaves { if let text = leaf.view as? UITextView { paintPaper(on: text) } }
        return group
    }

    func makeLeaf(at index: Int) -> PageController {
        let controller = PageController(page: pages[index], index: index, uiTesting: launchEnvironment.uiTesting)
        if let text = controller.view as? UITextView {
            (text as? ReadingTextView)?.annotationWitness = annotationWitness
            text.delegate = self
            configureAccessibility(text)
            decorate(text, base: controller.page.start)
        }
        return controller
    }

    var currentLeaves: [PageController] {
        (pageController?.viewControllers ?? []).flatMap(pageLeaves)
    }
    func pageLeaves(_ controller: UIViewController) -> [PageController] {
        if let group = controller as? ReadingPageGroupController { return group.leaves }
        if let leaf = (controller as? CurlFaceController)?.leaf ?? (controller as? PageController) { return [leaf] }
        return []
    }
    var anchorLeaf: PageController? {
        if let group = pageController?.viewControllers?.first as? ReadingPageGroupController { return group.anchorLeaf }
        return currentLeaves.first { $0 === activeCurlLeaf } ?? currentLeaves.first
    }
    func activateLeaf(_ text: UITextView, userInitiated: Bool = false) {
        guard let leaf = currentLeaves.first(where: { $0.viewIfLoaded === text }) else { return }
        let changedLeaf = leaf !== anchorLeaf
        (pageController?.viewControllers?.first as? ReadingPageGroupController)?.activate(text)
        if pageController?.transitionStyle == .pageCurl { activeCurlLeaf = leaf }
        // Opening a tool on the current page is not a new reading position.
        if userInitiated && changedLeaf { layoutAnchor = leaf.page.firstVisibleOffset }
    }
    func lastPageIndex(_ controller: UIViewController?) -> Int? {
        if let last = (controller as? ReadingPageGroupController)?.leaves.last { return sourceIndex(of: last.page) }
        if let face = controller as? CurlFaceController, let start = renderedPage(face)?.bodyIndex {
            return start + face.groupLength - 1
        }
        return renderedPage(controller)?.bodyIndex
    }

    private func sourceIndex(of page: TextPage) -> Int? {
        pages.firstIndex { $0.start == page.start && $0.end == page.end }
    }

    /// A single page is a one-leaf group. Check the whole group before updating
    /// any indices; an adjacent spread sharing just one leaf cannot be reused.
    func reuseCurrentPageGroup(containing index: Int, matching saved: Range<Int>? = nil) -> Bool {
        let leaves = currentLeaves
        guard let first = leaves.first, let start = saved?.lowerBound ?? sourceIndex(of: first.page),
            pages.indices.contains(start)
        else { return false }
        let range = saved ?? bodyPageRange(start: start, endingBefore: nil)
        guard range.contains(index), leaves.count == range.count,
            zip(leaves, range).allSatisfy({ $0.page.start == pages[$1].start && $0.page.end == pages[$1].end })
        else { return false }
        for (leaf, index) in zip(leaves, range) { leaf.update(page: pages[index], index: index) }
        return true
    }

    func makeCover() -> ReaderCoverController {
        let cover = ReaderCoverController(
            title: coverTitle ?? "", information: coverInformation, showDetails: showBookDetails, theme: theme, background: .clear,
            renderCover: renderCover)
        cover.view.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "显示阅读工具")) { [weak self] _ in
                self?.toggleControls?()
                return true
            },
            UIAccessibilityCustomAction(name: String(localized: "开始阅读")) { [weak self] _ in
                guard let self else { return false }
                if let text = scrollText {
                    readingBegan?()
                    text.setContentOffset(CGPoint(x: 0, y: self.scrollCoverHeight), animated: !reduceMotion)
                    reportCover(false)
                    report(text.readingText.firstVisibleOffset ?? anchor, settled: true)
                } else {
                    movePage(1)
                }
                return true
            },
        ]
        return cover
    }

    var scrollCoverHeight: CGFloat { hasCover ? readingSurface.bounds.height : 0 }

    func updateScrollCover(in text: UITextView) {
        (text as? ScrollReadingTextView)?.bodyStart = hasCover ? 2 : 0
        if hasCover {
            if scrollCover == nil {
                let cover = makeCover()
                addChild(cover)
                text.addSubview(cover.view)
                cover.didMove(toParent: self)
                scrollCover = cover
            }
            let height = readingSurface.bounds.height
            if text.textContainerInset != textInsets { text.textContainerInset = textInsets }
            scrollCover?.view.frame = CGRect(x: 0, y: 0, width: text.bounds.width, height: height)
            updateScrollCoverAccessibility(in: text)
        } else {
            removeScrollCover()
            if text.textContainerInset != textInsets { text.textContainerInset = textInsets }
        }
    }

    func updateScrollCoverAccessibility(in text: UITextView) {
        scrollCover?.view.accessibilityElementsHidden = !showsScrollCover(in: text)
    }

    func showsScrollCover(in text: UITextView) -> Bool {
        hasCover && text.contentOffset.y < scrollCoverHeight / 2
    }

    func removeScrollCover() {
        scrollCover?.willMove(toParent: nil)
        scrollCover?.view.removeFromSuperview()
        scrollCover?.removeFromParent()
        scrollCover = nil
    }

    func reportCover(_ visible: Bool) {
        if !visible { Task { @MainActor [weak self] in self?.awaitBodyDisplay() } }
        guard isCoverVisible != visible else { return }
        if visible { lastRotorPosition = nil }
        isCoverVisible = visible
        visibleTextViews.forEach(configureAccessibility)
        let generation = reportGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == reportGeneration else { return }
            coverChanged?(visible)
        }
    }

    func renderedPage(_ controller: UIViewController?) -> RenderedPage? {
        if controller is ReaderCoverController { return .cover }
        if let face = controller as? CurlFaceController { return curlPage(startingAt: face.groupStart) }
        let first = (controller as? ReadingPageGroupController)?.leaves.first ?? (controller as? PageController)
        return first.flatMap { sourceIndex(of: $0.page) }.map { .body(PageIndex($0)) }
    }

    private func curlPage(startingAt start: UInt64?) -> RenderedPage? {
        guard let start else { return .cover }
        return pages.firstIndex { $0.start == start }.map { .body(PageIndex($0)) }
    }

    private func reportPage(_ page: RenderedPage) {
        reportCover(page == .cover)
        if let index = page.bodyIndex, pages.indices.contains(index) {
            report(pages[index].firstVisibleOffset, settled: true)
            if (lastPageIndex(pageController?.viewControllers?.first) ?? index) >= pages.count - max(2, leafFrames.count * 2) {
                requestMore(.forward)
            }
            if index <= 1 { requestMore(.backward) }
        }
    }

    private func previousPage(from current: RenderedPage) -> RenderedPage? {
        guard let index = current.bodyIndex else { return nil }
        if index == 0 { return hasCover ? .cover : nil }
        return .body(PageIndex(max(0, index - leafFrames.count)))
    }

    private func nextPage(from current: RenderedPage, controller: UIViewController?) -> RenderedPage? {
        let index = if let last = lastPageIndex(controller) ?? current.bodyIndex { last + 1 } else { 0 }
        return pages.indices.contains(index) ? .body(PageIndex(index)) : nil
    }

    private func pagePresentation(at page: RenderedPage, endingBefore end: Int?, curlBack: RenderedPage? = nil) -> [UIViewController] {
        if pageController?.transitionStyle == .pageCurl {
            if leafFrames.count > 1 {
                return [makeCurlFace(at: page, side: .left, endingBefore: end), makeCurlFace(at: page, side: .right, endingBefore: end)]
            }
            let front = makeCurlFace(at: page, side: .whole, endingBefore: end)
            // UIKit's settled edge spine displays one face. An animated
            // transition supplies its back alongside the destination front.
            if let curlBack { return [front, makeCurlBack(at: curlBack)] }
            return [front]
        }
        return [makePage(at: page, endingBefore: end)]
    }

    func showPage(
        _ page: RenderedPage, endingBefore end: Int? = nil, direction: UIPageViewController.NavigationDirection = .forward
    ) {
        pageController?.setViewControllers(pagePresentation(at: page, endingBefore: end), direction: direction, animated: false)
        exposeSettledPage()
        updatePageTurnGestures()
    }

    func refreshVisiblePages(in paging: UIPageViewController) {
        guard let visible = paging.viewControllers?.filter({ !($0 is CurlBackController) }) else { return }
        paging.setViewControllers(visible, direction: .forward, animated: false)
    }

    private func exposeSettledPage() {
        let visible = pageController?.viewControllers ?? []
        for controller in pageController?.children ?? [] {
            guard
                controller is CurlFaceController || controller is ReadingPageGroupController
                    || controller is PageController || controller is ReaderCoverController
            else { continue }
            controller.viewIfLoaded?.accessibilityElementsHidden = !visible.contains { $0 === controller }
        }
        for controller in visible {
            guard !(controller is CurlBackController) else { continue }
            controller.view.accessibilityElementsHidden = false
            if let face = controller as? CurlFaceController {
                // The continuous cover is clipped across two faces at the spine.
                // Expose just one copy of its controls to assistive technology.
                face.cover?.view.accessibilityElementsHidden = face.side == .left
            }
        }
        visibleTextViews.forEach(configureAccessibility)
    }

    private func completePageTurn(to page: RenderedPage) {
        reportPage(page)
        exposeSettledPage()
        updateEdge(lastPageIndex(pageController?.viewControllers?.first) == pages.count - 1)
        if UIAccessibility.isVoiceOverRunning {
            let visible = pageController?.viewControllers ?? []
            let cover = visible.reversed().compactMap { ($0 as? ReaderCoverController) ?? ($0 as? CurlFaceController)?.cover }.first
            UIAccessibility.post(notification: .layoutChanged, argument: anchorLeaf?.view ?? cover?.view)
        }
    }

    func movePage(_ direction: Int) {
        guard !rebuilding, !pageTransitioning, !pageTurnBlocked, let paging = pageController,
            let current = renderedPage(paging.viewControllers?.first)
        else { return }
        let target = direction > 0 ? nextPage(from: current, controller: paging.viewControllers?.first) : previousPage(from: current)
        if launchEnvironment.readerEvents {
            ReaderSceneDiagnostics.record(
                "native.pageMove", enabled: true, opening: openingID,
                fields: [
                    "direction": direction, "current": current.bodyIndex ?? -1, "target": target?.bodyIndex ?? -1,
                    "anchor": anchor,
                ])
        }
        guard let target else {
            if direction > 0 { updateEdge(true) }
            requestMore(direction > 0 ? .forward : .backward)
            return
        }
        statisticsInteraction()
        readingBegan?()
        let navigation: UIPageViewController.NavigationDirection = direction > 0 ? .forward : .reverse
        let end = direction < 0 ? current.bodyIndex : nil
        if installedPageTurnEffect == .none {
            showPage(target, endingBefore: end, direction: navigation)
            completePageTurn(to: target)
            pagingInteractionEnded()
            return
        }
        pageTransitioning = true
        programmaticPageTransition = true
        let generation = reportGeneration
        let animated = effectivePageTurnEffect != .none
        let curlBack = animated ? (direction > 0 ? current : target) : nil
        let presentation = pagePresentation(at: target, endingBefore: end, curlBack: curlBack)
        presentation.forEach { $0.view.accessibilityElementsHidden = true }
        paging.setViewControllers(presentation, direction: navigation, animated: animated) {
            [weak self, weak paging] _ in
            guard let self, let paging, paging === pageController, generation == reportGeneration else { return }
            self.pageTransitioning = false
            self.programmaticPageTransition = false
            if renderedPage(paging.viewControllers?.first) == target { completePageTurn(to: target) } else { exposeSettledPage() }
            self.pagingInteractionEnded()
        }
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController)
        -> UIViewController?
    {
        if let back = viewController as? CurlBackController, let page = curlPage(startingAt: back.sourceStart) {
            return makeCurlFace(at: page, side: .whole)
        }
        guard let current = renderedPage(viewController) else { return nil }
        if let face = viewController as? CurlFaceController, face.side == .right {
            return makeCurlFace(at: current, side: .left, endingBefore: lastPageIndex(face).map { $0 + 1 })
        }
        guard let target = previousPage(from: current) else { return nil }
        if let face = viewController as? CurlFaceController {
            if face.side == .whole { return makeCurlBack(at: target) }
            return makeCurlFace(at: target, side: .right, endingBefore: current.bodyIndex)
        }
        let page = makePage(at: target, endingBefore: current.bodyIndex)
        page.view.accessibilityElementsHidden = true
        return page
    }
    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController)
        -> UIViewController?
    {
        if let back = viewController as? CurlBackController, let page = curlPage(startingAt: back.sourceStart),
            let next = nextPage(from: page, controller: nil)
        {
            return makeCurlFace(at: next, side: .whole)
        }
        guard let current = renderedPage(viewController) else { return nil }
        if let face = viewController as? CurlFaceController, face.side == .left {
            return makeCurlFace(at: current, side: .right, endingBefore: lastPageIndex(face).map { $0 + 1 })
        }
        guard let target = nextPage(from: current, controller: viewController) else { return nil }
        if let face = viewController as? CurlFaceController {
            if face.side == .whole { return makeCurlBack(at: current) }
            return makeCurlFace(at: target, side: .left)
        }
        let page = makePage(at: target)
        page.view.accessibilityElementsHidden = true
        return page
    }
    func pageViewController(
        _ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController], transitionCompleted completed: Bool
    ) {
        guard pageViewController === pageController, pageTransitioning, !programmaticPageTransition else { return }
        if launchEnvironment.readerEvents {
            ReaderSceneDiagnostics.record(
                "native.pagePanFinished", enabled: true, opening: openingID,
                fields: ["completed": completed, "current": renderedPage(pageViewController.viewControllers?.first)?.bodyIndex ?? -1])
        }
        pageTransitioning = false
        if completed, let current = renderedPage(pageViewController.viewControllers?.first) {
            completePageTurn(to: current)
        }
        pagingInteractionEnded()
    }
    func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        guard pageViewController === pageController else { return }
        if launchEnvironment.readerEvents {
            ReaderSceneDiagnostics.record(
                "native.pagePanStarted", enabled: true, opening: openingID,
                fields: ["target": renderedPage(pendingViewControllers.first)?.bodyIndex ?? -1])
        }
        pageTransitioning = true
        if !programmaticPageTransition {
            statisticsInteraction()
            readingBegan?()
        }
    }
}
