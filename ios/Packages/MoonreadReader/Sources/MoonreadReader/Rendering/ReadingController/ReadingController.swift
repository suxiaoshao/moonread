import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI
import UIKit

/// TextKit 1 is explicit here: the same native glyph layout drives text selection,
/// visible-line anchors and fixed-height page containers. Rust bounds retained
/// payload independently of confirmed blank gaps; layout never scales with the book.
@MainActor
final class ReadingController: UIViewController, UITextViewDelegate, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
    UIGestureRecognizerDelegate
{
    var openingID: UUID?
    var requestWindow: (ReadingDirection, SourceSpan) -> Bool = { _, _ in false }
    var requestedFrontiers = ReadingFrontierAdmissions()
    private var diagnosedOpening: UUID?
    #if READER_OPEN_DIAGNOSTICS
        private var displayProbe: ReaderDisplayProbe?
    #endif
    var listeningCursor: ListeningCursor?
    var listeningFollows = false
    var autoReading: ReaderAutoReading?
    var pausedAutomaticTouch = false
    var automaticTouchBegan: () -> Bool = { false }
    var automaticBodyTap: (Bool) -> Bool = { _ in false }
    var showAutomaticControls: () -> Void = {}
    var endAutomaticReading: () -> Void = {}
    var readingSelectionChanged: (Bool) -> Void = { _ in }
    var bodyDisplayed: () -> Void = {}
    private var bodyDisplayLink: CADisplayLink?
    private var displayedOpening: UUID?
    var statisticsInteraction: () -> Void = {}
    var statisticsPresentationChanged: () -> Void = {}
    var annotationsTapped: ([String]) -> Void = { _ in }
    var annotationChooserChanged: (Bool) -> Void = { _ in }
    var annotationChooser: UIAlertController?
    var annotationChooserDelegate: AnnotationChooserDelegate?

    func statisticsRange() -> (UInt64, UInt64)? {
        guard !isCoverVisible, !rebuilding, !needsRebuild, !pageTransitioning,
            viewIfLoaded?.window != nil
        else { return nil }
        let ranges = visibleTextViews.compactMap { text -> (UInt64, UInt64)? in
            guard let body = text as? ReadingTextView, !text.text.isEmpty else { return nil }
            let rect = text.bounds.offsetBy(dx: -text.textContainerInset.left, dy: -text.textContainerInset.top)
            let glyphs = text.layoutManager.glyphRange(forBoundingRect: rect, in: text.textContainer)
            let chars = text.layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let clipped = NSIntersectionRange(chars, body.readingText.selectableRange)
            guard clipped.length > 0, let envelope = textCoordinates(text).sourceRange(clipped), !envelope.isEmpty else { return nil }
            let base = textBase(text)
            return (base + UInt64(envelope.lowerBound), base + UInt64(envelope.upperBound))
        }
        guard let start = ranges.map({ $0.0 }).min(), let end = ranges.map({ $0.1 }).max() else { return nil }
        return (start, end)
    }
    func selectedSourceRange() -> (UInt64, UInt64)? {
        if let retainedSelection { return retainedSelection }
        guard let text = activeTextView else { return nil }
        let range = text.selectedRange
        guard range.length > 0, NSMaxRange(range) <= text.textStorage.length else { return nil }
        let mapping = textCoordinates(text)
        let base = textBase(text)
        guard let envelope = mapping.sourceRange(range) else { return nil }
        return (
            min(selectionStart ?? (base + UInt64(envelope.lowerBound)), base + UInt64(envelope.lowerBound)),
            max(selectionStart ?? (base + UInt64(envelope.upperBound)), base + UInt64(envelope.upperBound))
        )
    }
    let backNavigation = ReaderBackNavigation()
    var launchEnvironment: LaunchEnvironment = .production
    let deviceControls = ReaderDeviceControls()
    var allowsChapterEditing = true
    var allowsSelection = true {
        didSet { if allowsSelection != oldValue { visibleTextViews.forEach { $0.isSelectable = allowsSelection && !isCoverVisible } } }
    }
    var allowsBackGesture = false
    let readingSurface = UIView()
    private(set) var scrollFade: ReadingScrollFade?
    let bottomFade = CAGradientLayer()
    var stableInsets = UIEdgeInsets.zero
    private(set) var pageDefaults = ReadingPageMargins.unobstructed
    private var insetSize = CGSize.zero
    /// Only an inline first-use guide reserves space. Sheets still keep the full reader viewport.
    var guideHeight: CGFloat = 0 {
        didSet { if guideHeight != oldValue { view.setNeedsLayout() } }
    }
    var headerPositionChanged: (ReadingHeaderPlacement) -> Void = { _ in }
    private var reportedHeader = ReadingHeaderPlacement()
    var layoutStatus: ReadingLayoutStatus?
    private var waitingForNativeLayout = false
    private var layoutEpoch: UInt64 = 0
    var contentGeometry: ReadingContentGeometry? {
        didSet {
            if contentGeometry != oldValue {
                autoReading?.pause()
                viewIfLoaded?.setNeedsLayout()
            }
        }
    }
    var controlsVisible = false {
        didSet { if controlsVisible != oldValue { viewIfLoaded?.setNeedsLayout() } }
    }
    var toggleControls: (() -> Void)?
    var readingBegan: (() -> Void)?
    var window: ReadingWindow? {
        didSet {
            if window?.paragraphs != oldValue?.paragraphs {
                hasHeading = window?.paragraphs.contains { $0.kind == .heading || $0.kind == .volume } == true
            }
        }
    }
    private var hasHeading = false
    var didSelectText: () -> Void = {}
    var annotationWitness: String?
    var renderCover: ReaderCoverRenderer?
    var settings: ReaderSettings?
    var anchor: UInt64 = 0
    var layoutAnchor: UInt64?
    private var hadWideLayout = false
    private var dark = false
    var theme = ThemeSurface.initial
    let ink = ReadingInk()
    // Keep the same dynamic provider when projecting a new window. Creating
    // another UIColor closure makes otherwise identical attributed runs differ.
    private(set) lazy var bodyInk = ink.dynamic
    var reduceMotion = false
    var typeSize: DynamicTypeSize = .large
    var changed: ((UInt64, Bool) -> Void)?
    var scrollText: ScrollReadingTextView?
    var pageController: UIPageViewController?
    var installedPageTurnEffect = PageTurnEffect.slide
    weak var activeCurlLeaf: PageController?
    var pageEditMenuVisible = false
    var unanimatedTurnDirection: ReadingDirection?
    lazy var unanimatedPagePan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleUnanimatedPagePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.isEnabled = false
        return pan
    }()
    var pages: [TextPage] = []
    var leafFrames: [CGRect] = []
    var pageSize: CGSize { leafFrames.first?.size ?? readingSurface.bounds.size }
    var retainedSelection: (UInt64, UInt64)?
    private var selectionWasFirstResponder = false
    private var readingRegion: CGRect?
    var renderedSize: CGSize = .zero
    var rebuilding = false
    var needsRebuild = true
    var reportGeneration = 0
    var pageTransitioning = false
    var programmaticPageTransition = false
    var curlTapGeneration: Int?
    private var compactHeaderHeight: CGFloat = 0
    var preservePageBoundaries = false
    var pendingWindow: ReadingWindow?
    private var navigationRevision = 0
    var pendingNavigation: (request: ReadingNavigation, keepVisible: Bool)?
    var edgeChanged: ((Bool) -> Void)?
    var reportedEdge = false
    var annotations: [ReaderMark] = []
    var bookmarkPositions: [UInt64] = []
    var rotorStops = ReaderRotorStops()
    var voiceOverEnabled = false
    var scrollAccessibilityElement: ScrollReadingAccessibilityElement?
    var lastRotorPosition: UInt64?
    var navigateFromRotor: (UInt64) -> Bool = { _ in false }
    var keyboardNavigationEnabled = false
    var openKeyboardTool: (ReaderKeyboardTool) -> Void = { _ in }
    private lazy var readingKeyCommands = Self.makeReaderKeyCommands()
    lazy var chapterRotor = makeReaderRotor(name: String(localized: "章节"), stops: \.chapters)
    lazy var bookmarkRotor = makeReaderRotor(
        name: String(localized: "reader.rotor.bookmarks", defaultValue: "书签"), stops: \.bookmarks)
    var focusRange: TextRange?
    var selectionStart: UInt64?
    var selection: ((UInt64, UInt64, ReaderSelectionAction) -> Void)?
    var coverTitle: String?
    var coverInformation: ReaderCoverInformation?
    var showBookDetails: () -> Void = {}
    var isCoverVisible = false
    var coverChanged: ((Bool) -> Void)?
    var scrollCover: ReaderCoverController?
    var hasCover: Bool { coverTitle != nil && window?.isStartOfBook == true }

    override func loadView() {
        view = ReadingPaperView()
        view.contentMode = .redraw
        view.backgroundColor = theme.paper
        view.addSubview(readingSurface)
        readingSurface.addGestureRecognizer(unanimatedPagePan)
        let observer = ReaderTouchObserver()
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.began = { [weak self] in
            guard let self else { return }
            pausedAutomaticTouch = automaticTouchBegan()
        }
        readingSurface.addGestureRecognizer(observer)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(tappedBody(_:)))
        singleTap.cancelsTouchesInView = false
        singleTap.delaysTouchesBegan = false
        singleTap.delaysTouchesEnded = false
        singleTap.delegate = self
        readingSurface.addGestureRecognizer(singleTap)
        singleTap.require(toFail: unanimatedPagePan)
        backNavigation.canBegin = { [weak self] in
            guard let self, allowsBackGesture,
                selectionStart == nil, !pageEditMenuVisible, !rebuilding, !pageTransitioning
            else { return false }
            guard let text = activeTextView else { return isCoverVisible }
            // A new touch can interrupt scrolling and begin a native back gesture.
            // Gesture arbitration handles the text view pan; inertia is not a lock.
            return text.selectedRange.length == 0
        }
        backNavigation.readingPans = { [weak self] in
            guard let self else { return [] }
            if let scrollText { return [scrollText.panGestureRecognizer] }
            if installedPageTurnEffect == .none { return [unanimatedPagePan] }
            return nativePagePans
        }
        backNavigation.allowsContentGesture = { [weak self] in self?.settings?.mode == .scroll }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        backNavigation.install(on: self)
        deviceControls.start(in: view.window?.windowScene)
        statisticsPresentationChanged()
        awaitBodyDisplay()
        claimReaderKeyboardFocus()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        bodyDisplayLink?.invalidate()
        bodyDisplayLink = nil
        statisticsPresentationChanged()
        autoReading?.pause()
        backNavigation.uninstall()
        deviceControls.stop()
        if isFirstResponder { resignFirstResponder() }
    }

    override var canBecomeFirstResponder: Bool { keyboardNavigationEnabled }

    override var keyCommands: [UIKeyCommand]? {
        guard canUseReaderKeyCommands else { return super.keyCommands }
        return (super.keyCommands ?? []) + readingKeyCommands
    }

    private var fontLayoutVersion = -1

    func configure(
        window: ReadingWindow, settings: ReaderSettings, anchor: UInt64,
        dark: Bool, typeSize: DynamicTypeSize, theme: ThemeSurface? = nil, reduceMotion: Bool = false,
        navigationRevision: Int = 0, navigation: ReadingNavigation? = nil,
        annotations: [ReaderMark] = [], bookmarkPositions: [UInt64] = [], focusRange: TextRange? = nil,
        selectionStart: UInt64? = nil, selection: @escaping (UInt64, UInt64, ReaderSelectionAction) -> Void = { _, _, _ in },
        edgeChanged: @escaping (Bool) -> Void = { _ in },
        coverTitle: String? = nil, coverInformation: ReaderCoverInformation? = nil, showBookDetails: @escaping () -> Void = {},
        showingCover: Bool = false, coverChanged: @escaping (Bool) -> Void = { _ in },
        compactHeaderHeight: CGFloat,
        controlsVisible: Bool, toggleControls: @escaping () -> Void,
        readingBegan: @escaping () -> Void, changed: @escaping (UInt64, Bool) -> Void
    ) {
        let contentsChanged = self.window != window
        if contentsChanged { requestedFrontiers.reset() }
        let oldWindow = self.window
        let navigating = self.navigationRevision != navigationRevision
        let layoutChanged =
            fontLayoutVersion != ReadingTypography.layoutVersion || !settings.hasSameLayout(as: self.settings, defaults: pageDefaults)
            || self.typeSize != typeSize
            || (settings.mode == .scroll && self.window?.chunks == window.chunks && self.window?.paragraphs != window.paragraphs)
            || self.compactHeaderHeight != compactHeaderHeight
        if navigating || layoutChanged { autoReading?.pause() }
        if settings.mode != .scroll { autoReading?.end() }
        if navigating {
            lastRotorPosition = nil
            layoutAnchor = anchor
            retainedSelection = nil
            reportGeneration += 1  // Ignore movement callbacks queued before the jump.
            pageTransitioning = false
            programmaticPageTransition = false
            pendingNavigation = (navigation ?? ReadingNavigation(), !contentsChanged && !layoutChanged && !needsRebuild)
        }
        let nextTheme =
            theme
            ?? ThemeSurface(
                plan: try! resolveThemes(value: defaultThemeSnapshot(), system: dark ? .dark : .light, highContrast: false).reader)
        let appearanceChanged = self.theme.plan != nextTheme.plan
        self.theme = nextTheme
        self.reduceMotion = reduceMotion
        ink.set(nextTheme.ink)
        overrideUserInterfaceStyle = nextTheme.style
        view.backgroundColor = nextTheme.paper
        if layoutChanged { preservePageBoundaries = false } else if contentsChanged { preservePageBoundaries = true }
        self.settings = settings
        if settings.mode == .pages, effectivePageTurnEffect != installedPageTurnEffect { view.setNeedsLayout() }
        fontLayoutVersion = ReadingTypography.layoutVersion
        updatePaperSurface()
        self.anchor = anchor
        self.dark = dark
        self.typeSize = typeSize
        self.changed = changed
        self.controlsVisible = controlsVisible
        self.toggleControls = toggleControls
        self.readingBegan = readingBegan
        self.compactHeaderHeight = compactHeaderHeight
        self.navigationRevision = navigationRevision
        self.edgeChanged = edgeChanged
        self.coverTitle = coverTitle
        self.coverInformation = coverInformation
        self.showBookDetails = showBookDetails
        self.coverChanged = coverChanged
        if !isInteracting { isCoverVisible = showingCover }
        scrollCover?.update(
            title: coverTitle ?? "", information: coverInformation, showDetails: showBookDetails, theme: nextTheme, background: .clear,
            renderCover: renderCover)
        for controller in pageController?.children ?? [] {
            guard let cover = (controller as? ReaderCoverController) ?? (controller as? CurlFaceController)?.cover else { continue }
            cover.update(
                title: coverTitle ?? "", information: coverInformation, showDetails: showBookDetails, theme: nextTheme, background: .clear,
                renderCover: renderCover)
        }
        // Note text and drafts do not change the visible highlight ranges.
        let sameRanges =
            self.annotations.count == annotations.count
            && zip(self.annotations, annotations).allSatisfy {
                $0.startUtf8 == $1.startUtf8 && $0.endUtf8 == $1.endUtf8
            }
        let decorationsChanged = !sameRanges || self.focusRange != focusRange || self.bookmarkPositions != bookmarkPositions
        self.annotations = annotations
        self.focusRange = focusRange
        self.bookmarkPositions = bookmarkPositions
        self.selectionStart = selectionStart
        self.selection = selection
        if contentsChanged && !layoutChanged && !navigating && isInteracting {
            pendingWindow = window
            if let previous = oldWindow, let text = scrollText, text.selectedRange.length == 0, window.end > previous.end {
                // Even an append can make UITextView reveal its selection.
                // Keep the document fixed until native handle dragging ends.
                let merged = previous.chunks + window.chunks.filter { $0.startUtf8 >= previous.end }
                if Set(merged.map(\.index)).count <= 256 && merged.reduce(0, { $0 + $1.text.utf8.count }) <= 65536 {
                    let paragraphs = previous.paragraphs.filter { $0.startUtf8 < window.start } + window.paragraphs
                    if let combined = window.extendingScroll(previous, chunks: merged, paragraphs: paragraphs) {
                        appendScrollContents(combined)
                    }
                }
            }
        } else {
            pendingWindow = nil
            self.window = window
            if contentsChanged && !layoutChanged, let oldWindow, !needsRebuild {
                if navigating {
                    replaceNavigationContents()
                } else if scrollText != nil, window.start == oldWindow.start, window.end > oldWindow.end {
                    self.window = oldWindow
                    if !appendScrollContents(window) {
                        self.window = window
                        replaceContents(from: oldWindow)
                    }
                } else {
                    replaceContents(from: oldWindow)
                }
            }
        }
        if layoutChanged || (contentsChanged && oldWindow == nil) {
            needsRebuild = true
            view.setNeedsLayout()
        }
        if navigating { view.setNeedsLayout() }
        visibleTextViews.forEach(configureAccessibility)
        if settings.mode == .pages { updatePageTurnGestures() }
        updateBottomFade()
        if decorationsChanged || appearanceChanged { decorateVisibleText() }
        if appearanceChanged {
            // Dynamic foreground paint affects drawing, never text storage or
            // pagination. Selection, line geometry and position stay intact.
            for text in visibleTextViews {
                text.layoutManager.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: text.textStorage.length))
            }
        }
    }

    private var titleOverlap: CGFloat = 0
    private var navigationCorner: CGRect?

    // Only mask the text. The paper texture spans the navigation area too.
    private func updateReadingMask(_ fade: ReadingScrollFade?, avoidsTitle: Bool, barOnLeft: Bool?) {
        let bounds = readingSurface.bounds
        var overlap: CGFloat = 0
        var corner: CGRect?
        if avoidsTitle, controlsVisible, let bar = navigationController?.navigationBar {
            let frame = view.convert(bar.bounds, from: bar)
            if frame.width > frame.height, frame.intersects(readingSurface.frame) {
                overlap = max(0, frame.maxY - readingSurface.frame.minY)
                if #available(iOS 27.1, *), let barOnLeft {
                    let status = view.reservedRegions(kind: .occlusion).filter(\.isActive).map(\.frame)
                    corner = ReadingContainerRegions.navigationCorner(
                        in: view.bounds, bar: frame, onLeft: barOnLeft, occlusions: status
                    ).intersection(readingSurface.frame).offsetBy(dx: -readingSurface.frame.minX, dy: -readingSurface.frame.minY)
                }
            }
        }
        guard
            scrollFade != fade || titleOverlap != overlap || navigationCorner != corner
                || (readingSurface.layer.mask != nil && readingSurface.layer.mask?.frame != bounds)
        else { return }
        scrollFade = fade
        titleOverlap = overlap
        navigationCorner = corner
        if overlap > 0, !bounds.isEmpty {
            let mask = CAGradientLayer()
            mask.frame = bounds
            mask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
            mask.startPoint = CGPoint(x: 0.5, y: overlap / bounds.height)
            mask.endPoint = CGPoint(x: 0.5, y: (overlap + LayoutTokens.content) / bounds.height)
            if let corner, !corner.isEmpty {
                let cutout = CALayer()
                cutout.frame = bounds
                cutout.contents = ReadingContainerRegions.navigationMask(size: bounds.size, corner: corner)
                mask.mask = cutout
            }
            readingSurface.layer.mask = mask
            return
        }
        guard let fade, !bounds.isEmpty else {
            readingSurface.layer.mask = nil
            return
        }
        let mask = CALayer()
        mask.frame = bounds
        mask.contents = fade.maskImage(size: bounds.size)
        readingSurface.layer.mask = mask
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePaperSurface()
        guard let window = view.window, view.bounds.width > 60, view.bounds.height > 60 else { return }
        if autoReading?.running == true, insetSize != window.bounds.size { autoReading?.pause() }
        let viewport: CGRect
        var contentInsets: UIEdgeInsets
        view.clipsToBounds = contentGeometry != nil
        if let geometry = contentGeometry {
            if let transition = transitionCoordinator, transition.isAnimated, !transition.isCancelled, transition.percentComplete < 1 {
                if !waitingForNativeLayout {
                    waitingForNativeLayout = true
                    transition.animate(alongsideTransition: nil) { [weak self] _ in
                        self?.waitingForNativeLayout = false
                        self?.view.setNeedsLayout()
                    }
                }
                return
            }
            // On-screen membership is a native readiness fact, not a source of
            // viewport height or a compensation for the parent's navigation.
            let visibleCanvas = view.convert(window.bounds, from: window)
            guard visibleCanvas.insetBy(dx: -1, dy: -1).contains(view.bounds) else {
                recordLayout("layout.awaitingOnscreenCanvas")
                return
            }
            guard abs(view.bounds.width - geometry.size.width) < 1,
                abs(view.bounds.height - geometry.size.height) < 1
            else {
                recordLayout("layout.awaitingLocalCanvas")
                return
            }
        }
        // ReaderScreen fills this scene at every width. Sheet/background motion
        // and navigation visibility do not change the reading canvas. Actual
        // scene resizing still changes these bounds and restores the text anchor.
        viewport = CGRect(origin: .zero, size: window.bounds.size)
        let insets = window.safeAreaInsets
        let isPad = window.traitCollection.userInterfaceIdiom == .pad
        let expandedPhone: Bool
        var divisions: [CGRect] = []
        var occlusions: [CGRect] = []
        var barOnLeft: Bool?
        if #available(iOS 27.1, *) {
            let traits = window.traitCollection
            expandedPhone = ReadingContainerRegions.isExpandedPhone(window, wide: contentGeometry != nil)
            if expandedPhone && traits.verticalBarEdge != .unspecified {
                barOnLeft = (traits.verticalBarEdge == .leading) == (view.effectiveUserInterfaceLayoutDirection == .leftToRight)
            }
        } else {
            expandedPhone = false
        }
        if #available(iOS 27.1, *), contentGeometry != nil || expandedPhone {
            divisions = view.reservedRegions(kind: .division).filter(\.isActive).map(\.frame)
            occlusions = view.reservedRegions(kind: .occlusion).filter(\.isActive).map(\.frame)
        }
        let windowedPad =
            isPad
            && window.windowScene.map { scene in
                viewport.width < scene.screen.bounds.width || viewport.height < scene.screen.bounds.height
            } == true
        if insetSize != viewport.size {
            insetSize = viewport.size
            stableInsets = insets
        }
        // On a full-screen iPad the status bar can outlast the tools when
        // dismissing the percentage editor. Keep the unobstructed extent
        // for this window size even after controlsVisible becomes false.
        if isPad && !windowedPad {
            stableInsets.top = min(stableInsets.top, insets.top)
        } else if settings?.mode == .pages && !expandedPhone && !windowedPad {
            // A transient status row must not move a settled page. Accept a
            // late positive safe inset, but keep the smaller protected extent
            // if the island expands. Never infer a cutout from device size.
            if !controlsVisible {
                if insets.bottom == 0 && stableInsets.bottom == 0 {
                    stableInsets.top = min(stableInsets.top, insets.top)
                } else if insets.top > 0 {
                    stableInsets.top = ReadingPageMargins.stableTop(stableInsets.top, sampling: insets.top)
                }
            }
        } else if !expandedPhone && (contentGeometry == nil || !controlsVisible) {
            stableInsets.top = max(stableInsets.top, insets.top)
        }
        if settings?.mode != .pages || expandedPhone || windowedPad || !controlsVisible {
            stableInsets.bottom = max(stableInsets.bottom, insets.bottom)
        }
        // Entering the horizontal reader from a vertical navigation bar can
        // release a side inset without resizing the scene. Do not latch it.
        let hasVerticalBarEdge: Bool
        if #available(iOS 27.1, *), contentGeometry == nil {
            hasVerticalBarEdge = window.traitCollection.verticalBarEdge != .unspecified
        } else {
            hasVerticalBarEdge = false
        }
        if expandedPhone {
            // UIKit can add a status inset one layout pass before reporting
            // its matching corner. Keep the unobstructed extent for this size.
            stableInsets.left = min(stableInsets.left, insets.left)
            stableInsets.right = min(stableInsets.right, insets.right)
            stableInsets.top = min(stableInsets.top, insets.top)
            for corner in occlusions where ReadingContainerRegions.isStatusCorner(corner, in: viewport) {
                if corner.minX <= viewport.minX, corner.width >= insets.left { stableInsets.left = 0 }
                if corner.maxX >= viewport.maxX, corner.width >= insets.right { stableInsets.right = 0 }
                if corner.height >= insets.top { stableInsets.top = 0 }
            }
            occlusions.removeAll { ReadingContainerRegions.isStatusCorner($0, in: viewport) }
            stableInsets.top = max(stableInsets.top, LayoutTokens.page)
        } else {
            stableInsets.left = hasVerticalBarEdge ? insets.left : max(stableInsets.left, insets.left)
            stableInsets.right = hasVerticalBarEdge ? insets.right : max(stableInsets.right, insets.right)
        }
        if windowedPad {
            // In a floating scene the traffic lights can sit below the
            // status row even while UIKit reports a zero top safe inset.
            stableInsets.top = max(stableInsets.top, LayoutTokens.hit + compactHeaderHeight)
        }
        contentInsets = stableInsets
        if settings?.mode == .scroll {
            if viewport.height > viewport.width { contentInsets.top = max(contentInsets.top, LayoutTokens.page) }
            contentInsets.bottom = 0
        } else if settings?.mode == .pages {
            // The page margin is measured from the window or fold, including
            // the space normally reserved for the home indicator.
            contentInsets.bottom = 0
        }
        if guideHeight > 0 { contentInsets.bottom = max(contentInsets.bottom, guideHeight + insets.bottom) }

        if contentGeometry != nil || expandedPhone { hadWideLayout = true }
        let safeArea = viewport.inset(by: contentInsets)
        let showsInfo = settings?.showReadingInfo != false
        let infoHeight = showsInfo ? compactHeaderHeight : 0
        var surface = safeArea.inset(by: UIEdgeInsets(top: infoHeight, left: 0, bottom: 0, right: 0))
        var header: CGRect?
        var nextFade: ReadingScrollFade?
        // A horizontal toolbar can still leave a camera reservation in the window.
        if #available(iOS 27.1, *), contentGeometry == nil, !expandedPhone, viewport.height > viewport.width,
            window.reservedRegions(kind: .division).isEmpty,
            let corner = ReadingContainerRegions.topCorner(
                in: viewport, safeArea: safeArea,
                occlusions: window.reservedRegions(kind: .occlusion).map(\.frame), headerHeight: compactHeaderHeight,
                scrolling: settings?.mode == .scroll)
        {
            surface = corner.body
            header = corner.header
            nextFade = corner.fade
        }
        if !showsInfo, settings?.mode == .scroll, nextFade == nil, !expandedPhone,
            !isPad, viewport.height > viewport.width, contentGeometry == nil,
            let fade = ReadingScrollFade.aboveText(safeTop: min(surface.minY, insets.top))
        {
            surface.origin.y -= fade.height
            surface.size.height += fade.height
            nextFade = fade
        }
        if settings?.mode == .pages {
            // Keep the header's original position and horizontal clearance.
            // A hidden header releases the entire top, except window controls.
            let start = showsInfo ? header?.maxY ?? surface.minY : windowedPad ? safeArea.minY : viewport.minY
            surface.size.height = surface.maxY - start
            surface.origin.y = start
        }
        let defaults = settings?.mode == .pages ? ReadingPageMargins(window: window, stableInsets: stableInsets) : .unobstructed
        let minimumHeight =
            settings.map { settings in
                let insets = ReadingTypography.insets(settings, width: surface.width, defaults: defaults)
                let margins = settings.mode == .pages ? insets.top + insets.bottom : 20
                return ReadingTypography.font(settings, heading: settings.mode == .pages && hasHeading).lineHeight + margins
            } ?? 0
        if contentGeometry != nil {
            guard ReadingContainerRegions.valid(surface, inside: view.bounds, minimumHeight: minimumHeight) else {
                recordLayout("layout.rejected", proposed: surface)
                return
            }
        }
        let blocked = divisions + occlusions
        let regions = ReadingContainerRegions.available(surface, blocked: blocked)
        guard !regions.isEmpty else {
            recordLayout("layout.rejectedRegion", proposed: surface)
            return
        }
        var nextSurface = surface
        var nextFrames = [CGRect(origin: .zero, size: surface.size)]
        if contentGeometry != nil, ReadingContainerRegions.permitsSpread(in: surface.size), settings?.mode == .pages,
            let settings
        {
            let minimum = ReadingTypography.minimumColumnWidth(settings)
            let candidates: [CGRect]
            if regions.count == 1, regions[0] == surface {
                let width = (surface.width - 24) / 2
                candidates = [
                    CGRect(x: surface.minX, y: surface.minY, width: width, height: surface.height),
                    CGRect(x: surface.minX + width + 24, y: surface.minY, width: width, height: surface.height),
                ]
            } else {
                candidates = regions.sorted { $0.minX < $1.minX }
            }
            if candidates.count == 2, abs(candidates[0].minY - candidates[1].minY) < 1,
                candidates[0].maxX <= candidates[1].minX
            {
                let size = CGSize(
                    width: min(candidates[0].width, candidates[1].width), height: min(candidates[0].height, candidates[1].height))
                let insets = ReadingTypography.insets(settings, width: size.width)
                if size.width - insets.left - insets.right >= minimum {
                    nextFrames = candidates.map {
                        CGRect(
                            x: $0.midX - size.width / 2 - surface.minX,
                            y: $0.midY - size.height / 2 - surface.minY, width: size.width, height: size.height)
                    }
                }
            }
        }
        if nextFrames.count == 1 {
            guard
                let region = ReadingContainerRegions.preferred(
                    regions, previous: readingRegion, horizontalDivision: divisions.first { $0.width > $0.height },
                    minimumHeight: minimumHeight)
            else { return }
            nextSurface = region
            if region.minY > surface.minY {
                nextSurface.origin.y += infoHeight
                nextSurface.size.height = max(1, nextSurface.height - infoHeight)
            }
            nextFrames = [CGRect(origin: .zero, size: nextSurface.size)]
        }
        if contentGeometry != nil {
            guard ReadingContainerRegions.valid(nextSurface, inside: view.bounds, minimumHeight: minimumHeight),
                nextFrames.allSatisfy({
                    ReadingContainerRegions.valid(
                        $0, inside: CGRect(origin: .zero, size: nextSurface.size), minimumHeight: minimumHeight)
                })
            else {
                recordLayout("layout.rejectedRegion", proposed: nextSurface)
                return
            }
        }
        let marginsChanged = settings?.mode == .pages && pageDefaults != defaults
        let geometryChanged = renderedSize != nextSurface.size || leafFrames != nextFrames || marginsChanged
        // A system rotation can interrupt UIKit's curl before its completion
        // callback. Rebuild at the last committed location in that case.
        let savedViewport = pageTransitioning && geometryChanged ? nil : captureViewport()
        let savedSelection = selectedSourceRange()
        let selectionFocused = activeTextView?.isFirstResponder == true
        readingRegion = nextSurface
        // Reuse the region already chosen for text. A spread shares one canvas;
        // a single folded region gets its full native area, including its header.
        let paperCanvas =
            nextFrames.count > 1 || regions == [surface]
            ? view.bounds
            : ReadingContainerRegions.available(view.bounds, blocked: blocked).first {
                $0.contains(CGPoint(x: nextSurface.midX, y: nextSurface.midY))
            } ?? view.bounds
        (view as? ReadingPaperView)?.drawingBounds = paperCanvas
        let pageLayoutChanged = leafFrames != nextFrames || marginsChanged
        pageDefaults = defaults
        if pageTransitioning && pendingNavigation == nil && needsRebuild && !geometryChanged {
            return
        }
        readingSurface.frame = nextSurface
        let fadeHeightChanged = scrollFade?.firstLineInset != nextFade?.firstLineInset
        // A hidden header leaves the first line beneath the navigation title.
        // Mask only the actual toolbar overlap while tools are visible.
        var avoidsTitle =
            !showsInfo || isPad || expandedPhone || contentGeometry != nil || window.traitCollection.verticalSizeClass == .compact
        if #available(iOS 27.1, *), !expandedPhone, hasVerticalBarEdge, viewport.width > viewport.height {
            avoidsTitle = ReaderToolSheet.usesCoverQuickTools(in: window)
        }
        updateReadingMask(nextFade, avoidsTitle: avoidsTitle, barOnLeft: barOnLeft)
        leafFrames = nextFrames
        if contentGeometry != nil || isPad || expandedPhone {
            header = CGRect(
                x: nextSurface.minX, y: max(0, nextSurface.minY - compactHeaderHeight),
                width: nextSurface.width, height: compactHeaderHeight)
        }
        let placement = ReadingHeaderPlacement(frame: showsInfo ? header : nil, keepsStatusBar: windowedPad)
        if reportedHeader != placement {
            reportedHeader = placement
            Task { @MainActor [weak self] in
                guard let self, self.reportedHeader == placement else { return }
                self.headerPositionChanged(placement)
            }
        }
        updatePaperBackdrop()
        updateBottomFade()
        let committedLayoutChanged = needsRebuild || renderedSize != readingSurface.bounds.size || pageLayoutChanged || fadeHeightChanged
        if committedLayoutChanged {
            autoReading?.pause()
            layoutEpoch &+= 1
            if pendingNavigation == nil, let savedViewport {
                anchor = hadWideLayout && savedViewport.pages.isEmpty ? (layoutAnchor ?? savedViewport.offset) : savedViewport.offset
                isCoverVisible = savedViewport.isCover
            }
            retainedSelection = savedSelection
            selectionWasFirstResponder = selectionFocused
            if renderedSize != readingSurface.bounds.size || pageLayoutChanged { preservePageBoundaries = false }
            renderedSize = readingSurface.bounds.size
            rebuild()
            // A restored paragraph can be inside a page whose first offset is zero.
            // Reflow must keep that precise source offset until the reader moves.
            if layoutAnchor == nil, anchorLeaf != nil { layoutAnchor = anchor }
            pendingNavigation?.keepVisible = false
        }
        applyNavigation()
        synchronizePageTurnEffect()
        applyListeningFollow()
        if contentGeometry != nil, layoutStatus?.hasValidLayout != true {
            let status = layoutStatus
            Task { @MainActor in status?.committed() }
        }
        awaitBodyDisplay()
        recordLayout("layout.committed", proposed: nextSurface)
        if let id = openingID, diagnosedOpening != id, !needsRebuild {
            diagnosedOpening = id
            ReaderOpenDiagnostics.mark(id, "layoutCompleted")
            ReaderOpenDiagnostics.mark(id, isCoverVisible ? "coverLayout" : "bodyLayout")
            #if READER_OPEN_DIAGNOSTICS
                displayProbe = ReaderDisplayProbe(
                    view: view, id: id, cover: isCoverVisible, glyphsVisible: { [weak self] in self?.diagnosticGlyphsVisible() ?? false }
                ) { [weak self] in self?.displayProbe = nil }
            #endif
        }
    }

    func awaitBodyDisplay() {
        guard let openingID, displayedOpening != openingID, bodyDisplayLink == nil,
            statisticsRange() != nil
        else { return }
        let link = CADisplayLink(target: self, selector: #selector(didDisplayBody))
        bodyDisplayLink = link
        link.add(to: .main, forMode: .common)
    }
    @objc private func didDisplayBody() {
        bodyDisplayLink?.invalidate()
        bodyDisplayLink = nil
        guard UIApplication.shared.applicationState == .active, let openingID,
            displayedOpening != openingID, viewIfLoaded?.window != nil, view.alpha >= 0.99,
            statisticsRange() != nil
        else { return }
        displayedOpening = openingID
        bodyDisplayed()
    }

    private func recordLayout(_ event: String, proposed: CGRect? = nil) {
        #if DEBUG
            guard launchEnvironment.readerEvents else { return }
            var bars: [[String: String]] = []
            for (name, bar) in [
                ("navigation", navigationController?.navigationBar as UIView?), ("toolbar", navigationController?.toolbar as UIView?),
            ] {
                if let bar {
                    let rect = view.convert(bar.bounds, from: bar)
                    let intersection = view.bounds.intersection(rect)
                    bars.append([
                        "name": name, "frame": String(describing: rect), "intersection": String(describing: intersection),
                        "axis": intersection.isNull ? "none" : (intersection.height > intersection.width ? "vertical" : "horizontal"),
                    ])
                }
            }
            var reserved: [String] = []
            var windowOcclusions: [String] = []
            if #available(iOS 27.1, *) {
                reserved = [UIView.ReservedRegion.Kind.division, .occlusion].flatMap { kind in
                    view.reservedRegions(kind: kind).filter(\.isActive).map { String(describing: $0.frame) }
                }
                windowOcclusions = view.window?.reservedRegions(kind: .occlusion).map { String(describing: $0.frame) } ?? []
            }
            ReaderSceneDiagnostics.record(
                event, enabled: launchEnvironment.readerEvents, opening: openingID,
                fields: [
                    "canvas": String(describing: view.bounds), "safeRegion": String(describing: view.safeAreaLayoutGuide.layoutFrame),
                    "window": String(describing: view.window?.bounds),
                    "windowInsets": String(describing: view.window?.safeAreaInsets), "windowOcclusions": windowOcclusions,
                    "stableInsets": String(describing: stableInsets), "localHeader": String(describing: reportedHeader.frame),
                    "titleOverlap": titleOverlap, "navigationCorner": String(describing: navigationCorner), "controls": controlsVisible,
                    "windowInCanvas": String(describing: view.window.map { view.convert($0.bounds, from: $0) }),
                    "geometry": String(describing: contentGeometry), "bars": bars, "guideHeight": guideHeight,
                    "reserved": reserved, "proposed": String(describing: proposed), "surface": String(describing: readingSurface.frame),
                    "leaves": leafFrames.map { String(describing: $0) }, "cover": isCoverVisible,
                    "anchor": anchor, "epoch": layoutEpoch, "typography": String(describing: settings),
                ])
        #endif
    }

    func restoreNativeSelection() {
        guard let retainedSelection else { return }
        let preferred =
            currentLeaves.first { leaf in
                layoutAnchor.map { $0 >= leaf.page.start && $0 < leaf.page.end } ?? false
            }?.view as? UITextView
        let texts = preferred.map { [$0] + visibleTextViews.filter { $0 !== preferred } } ?? visibleTextViews
        for text in texts {
            let base = textBase(text), mapping = textCoordinates(text)
            let start = max(base, retainedSelection.0), end = min(base + UInt64(mapping.byteCount), retainedSelection.1)
            guard start < end, let range = mapping.displayRange(Int(start - base)..<Int(end - base)) else { continue }
            activateLeaf(text)
            text.selectedRange = range
            if selectionWasFirstResponder { text.becomeFirstResponder() }
            break  // Native handles belong to just one leaf; logical range is full.
        }
    }

    #if READER_OPEN_DIAGNOSTICS
        private func diagnosticGlyphsVisible() -> Bool {
            guard let text = activeTextView, let window = text.window else { return false }
            let visible = text.convert(window.bounds, from: window).intersection(text.bounds)
                .offsetBy(dx: -text.textContainerInset.left, dy: -text.textContainerInset.top)
            guard !visible.isEmpty else { return false }
            let glyphs = text.layoutManager.glyphRange(forBoundingRect: visible, in: text.textContainer)
            guard glyphs.length > 0 else { return false }
            let chars = text.layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard chars.length > 0, NSMaxRange(chars) <= text.textStorage.length else { return false }
            return !(text.textStorage.string as NSString).substring(with: chars).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    #endif

    var activeTextView: UITextView? {
        scrollText ?? anchorLeaf?.view as? UITextView
    }

}
