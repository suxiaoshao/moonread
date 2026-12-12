import MoonreadCoreBindings
import MoonreadDesign
import UIKit

/// A UIKit curl face can occupy the whole book or one side of the spine.
/// Its logical group stays the same regardless of which face UIKit requests.
@MainActor
final class CurlFaceController: UIViewController {
    enum Side { case whole, left, right }

    let side: Side
    let groupStart: UInt64?
    let groupLength: Int
    let leaf: PageController?
    let cover: ReaderCoverController?
    private let contentFrame: CGRect
    private let paperFrame: CGRect

    init(
        side: Side, groupStart: UInt64?, groupLength: Int, leaf: PageController?, cover: ReaderCoverController?,
        contentFrame: CGRect, paperFrame: CGRect
    ) {
        self.side = side
        self.groupStart = groupStart
        self.groupLength = groupLength
        self.leaf = leaf
        self.cover = cover
        self.contentFrame = contentFrame
        self.paperFrame = paperFrame
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let paper = ReadingPaperView()
        paper.drawingBounds = paperFrame
        paper.clipsToBounds = true
        paper.accessibilityElementsHidden = true
        view = paper
        if let content = (leaf as UIViewController?) ?? cover {
            addChild(content)
            paper.addSubview(content.view)
            content.view.frame = contentFrame
            content.didMove(toParent: self)
        }
    }
}

/// A single-page curl uses a separate, noninteractive back for each sheet.
@MainActor
final class CurlBackController: UIViewController {
    let sourceStart: UInt64?
    private let textPage: TextPage?
    private let contentFrame: CGRect
    private let paperFrame: CGRect

    init(page: TextPage?, contentFrame: CGRect, paperFrame: CGRect) {
        sourceStart = page?.start
        textPage = page
        self.contentFrame = contentFrame
        self.paperFrame = paperFrame
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let paper = ReadingPaperView()
        paper.drawingBounds = paperFrame
        paper.clipsToBounds = true
        paper.accessibilityElementsHidden = true
        paper.isUserInteractionEnabled = false
        view = paper
        if let textPage {
            let ghost = textPage.makeTextView(frame: contentFrame)
            ghost.center.x = 2 * paperFrame.midX - ghost.center.x
            ghost.transform = CGAffineTransform(scaleX: -1, y: 1)
            ghost.alpha = 0.16
            paper.addSubview(ghost)
        }
    }
}

extension ReadingController {
    var effectivePageTurnEffect: PageTurnEffect {
        reduceMotion || UIAccessibility.isReduceMotionEnabled ? .none : settings?.pageTurnEffect ?? .slide
    }

    var nativePagePans: [UIGestureRecognizer] {
        guard let pageController else { return [] }
        if pageController.transitionStyle == .pageCurl {
            return pageController.gestureRecognizers.filter { !($0 is UITapGestureRecognizer) }
        }
        return pageController.view.subviews.compactMap { ($0 as? UIScrollView)?.panGestureRecognizer }
    }

    var pageTurnBlocked: Bool {
        pageEditMenuVisible || annotationChooser != nil || backNavigation.isReturning
            || visibleTextViews.contains { $0.selectedRange.length > 0 }
    }

    func updatePageTurnGestures() {
        guard !pageTransitioning else { return }
        let allowed = settings?.mode == .pages && !pageTurnBlocked
        unanimatedPagePan.isEnabled = allowed && installedPageTurnEffect == .none
        let allowsNativePan = allowed && installedPageTurnEffect != .none
        nativePagePans.forEach { $0.isEnabled = allowsNativePan }
        if pageController?.transitionStyle == .pageCurl {
            // The reader owns taps for its annotation and tool hit regions.
            pageController?.gestureRecognizers.filter { $0 is UITapGestureRecognizer }.forEach { $0.isEnabled = false }
        }
    }

    func detachPager() {
        guard let paging = pageController else { return }
        pageController = nil
        pageEditMenuVisible = false
        unanimatedPagePan.isEnabled = false
        unanimatedTurnDirection = nil
        activeCurlLeaf = nil
        paging.delegate = nil
        paging.dataSource = nil
        paging.willMove(toParent: nil)
        paging.view.removeFromSuperview()
        paging.removeFromParent()
    }

    func installPager(for page: RenderedPage, endingBefore end: Int? = nil) {
        installedPageTurnEffect = effectivePageTurnEffect
        let curls = installedPageTurnEffect == .curl
        let spine: UIPageViewController.SpineLocation = leafFrames.count > 1 ? .mid : .min
        let paging = UIPageViewController(
            transitionStyle: curls ? .pageCurl : .scroll, navigationOrientation: .horizontal,
            options: curls ? [.spineLocation: spine.rawValue] : nil)
        if curls { paging.isDoubleSided = true }
        paging.view.backgroundColor = .clear
        paging.dataSource = self
        paging.delegate = self
        addChild(paging)
        paging.view.frame = curls ? curlPagerFrame : readingSurface.bounds
        paging.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        readingSurface.addSubview(paging.view)
        paging.didMove(toParent: self)
        pageController = paging
        showPage(page, endingBefore: end)
        if launchEnvironment.readerEvents {
            ReaderSceneDiagnostics.record(
                "native.pagePagerInstalled", enabled: true, opening: openingID,
                fields: [
                    "effect": String(describing: installedPageTurnEffect), "leaves": leafFrames.count,
                    "pans": nativePagePans.map { String(describing: type(of: $0)) }, "anchor": anchor,
                ])
        }
    }

    func synchronizePageTurnEffect() {
        guard let paging = pageController, !isInteracting, !pageTurnBlocked else { return }
        let effect = effectivePageTurnEffect
        guard effect != installedPageTurnEffect else { return }
        if effect != .curl && installedPageTurnEffect != .curl {
            installedPageTurnEffect = effect
            updatePageTurnGestures()
            return
        }
        guard let first = paging.viewControllers?.first, let current = renderedPage(first) else { return }
        let end = lastPageIndex(first).map { $0 + 1 }
        let active = anchorLeaf?.page.start
        detachPager()
        installPager(for: current, endingBefore: end)
        if let active, let leaf = currentLeaves.first(where: { $0.page.start == active }), let text = leaf.view as? UITextView {
            activateLeaf(text)
        }
    }

    @objc func handleUnanimatedPagePan(_ pan: UIPanGestureRecognizer) {
        if launchEnvironment.readerEvents && (pan.state == .began || pan.state == .ended) {
            ReaderSceneDiagnostics.record(
                "native.unanimatedPagePan", enabled: true, opening: openingID,
                fields: ["state": pan.state.rawValue, "movement": pan.translation(in: readingSurface).x])
        }
        switch pan.state {
        case .began:
            pageTransitioning = true
            unanimatedTurnDirection = pan.velocity(in: readingSurface).x < 0 ? .forward : .backward
        case .ended, .cancelled, .failed:
            guard let direction = unanimatedTurnDirection else { return }
            unanimatedTurnDirection = nil
            pageTransitioning = false
            let movement = pan.translation(in: readingSurface).x
            let distance = direction == .forward ? -movement : movement
            if pan.state == .ended && distance > readingSurface.bounds.width * 0.17 {
                movePage(direction == .forward ? 1 : -1)
            }
            if !pageTransitioning { pagingInteractionEnded() }
        default:
            break
        }
    }

    func pagingInteractionEnded() {
        applyPendingWindow()
        view.setNeedsLayout()
        updatePageTurnGestures()
    }

    private var curlPaperFrame: CGRect {
        let canvas = (view as? ReadingPaperView)?.drawingBounds ?? view.bounds
        guard !canvas.isEmpty else { return readingSurface.bounds }
        return canvas.offsetBy(dx: -readingSurface.frame.minX, dy: -readingSurface.frame.minY)
    }

    var curlPagerFrame: CGRect {
        let bounds = curlPaperFrame
        guard leafFrames.count > 1 else { return bounds }
        let spine = (leafFrames[0].maxX + leafFrames[1].minX) / 2
        let halfWidth = max(spine - bounds.minX, bounds.maxX - spine)
        return CGRect(x: spine - halfWidth, y: bounds.minY, width: halfWidth * 2, height: bounds.height)
    }

    func makeCurlBack(at page: RenderedPage) -> CurlBackController {
        let paper = curlPaperFrame
        let back = CurlBackController(
            page: page.bodyIndex.map { pages[$0] },
            contentFrame: leafFrames[0].offsetBy(dx: -paper.minX, dy: -paper.minY),
            paperFrame: CGRect(origin: .zero, size: paper.size))
        (back.view as? ReadingPaperView)?.update(theme.paperInput())
        return back
    }

    func makeCurlFace(at page: RenderedPage, side: CurlFaceController.Side, endingBefore end: Int? = nil) -> CurlFaceController {
        let pager = curlPagerFrame
        let faceX = side == .right ? pager.midX : pager.minX
        let indices = page.bodyIndex.map { bodyPageRange(start: $0, endingBefore: end) }
        let index = indices.map { $0.lowerBound + (side == .right ? 1 : 0) }
        let leaf = index.flatMap { index in indices?.contains(index) == true ? makeLeaf(at: index) : nil }
        let faceFrame = page == .cover ? readingSurface.bounds : leafFrames[side == .right ? 1 : 0]
        let face = CurlFaceController(
            side: side, groupStart: indices.map { pages[$0.lowerBound].start }, groupLength: indices?.count ?? 0,
            leaf: leaf, cover: page == .cover ? makeCover() : nil,
            contentFrame: faceFrame.offsetBy(dx: -faceX, dy: -pager.minY),
            paperFrame: curlPaperFrame.offsetBy(dx: -faceX, dy: -pager.minY))
        (face.view as? ReadingPaperView)?.update(theme.paperInput())
        if side == .right, leaf == nil, page != .cover, end == nil, window?.isEndOfBook != true {
            let activity = UIActivityIndicatorView(style: .medium)
            activity.accessibilityLabel = String(localized: "正在准备正文")
            activity.center = CGPoint(x: faceFrame.midX - faceX, y: faceFrame.midY - pager.minY)
            face.view.addSubview(activity)
            activity.startAnimating()
        }
        return face
    }
}
