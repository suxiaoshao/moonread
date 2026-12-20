import MoonreadDesign
import OSLog
import SwiftUI
import UIKit

/// The controller presented by UIKit owns the tool sheet and its compact layout.
struct ReaderToolSheet: UIViewRepresentable {
    let presenter: Presenter
    let configuration: Configuration?
    let dismissed: (ReaderHostToken, Bool) -> Void

    struct CompactFace: Hashable {
        let content: ReaderCompactContent
        let hasSearchPreview: Bool
    }

    struct Configuration {
        let token: ReaderHostToken
        let scope: ReaderNativeToolScope
        let face: CompactFace
        var compact: ReaderCompactContent { face.content }
        let coverLimit: () -> CGFloat?
        let mode: ReaderToolDetents.Mode
        let showsGrabber: Bool
        let expanded: Bool
        let showsTools: Bool
        let reduceMotion: Bool
        let content: (Bool, Bool) -> AnyView
        let footer: (Bool) -> AnyView
        let details: (Details) -> AnyView
        let listening: Listening?
        let background: UIColor
        let scheme: UIUserInterfaceStyle
        let inputEnabled: Bool
        let allowsDismissal: Bool
        let dismissing: Bool
        let confirmed: (ReaderHostToken) -> Void
        let selected: (UISheetPresentationController.Detent.Identifier) -> Void
        let voiceNavigationReturned: () -> Void
        let compactHeightChanged: (CGFloat) -> Void
    }

    struct Listening {
        let active: Bool
        let standalone: Bool
        let transition: ReaderListeningPanelTransition?
        let completeStart: (UUID) -> Void
    }

    struct Details {
        let readyForInput: Bool
        let voices: Bool
        let keepsStartControls: Bool
        let measureListening: (CGFloat) -> Void
        let voicePageVisible: (Bool) -> Void
        let measureAnnotations: (ReaderAnnotationPanelSize) -> Void
    }

    // Observe the reader window, not the sheet (which requests horizontal bars).
    // UIKit tracks reserved-region changes in layoutSubviews, including a fold
    // that leaves the sheet's own width and size class unchanged.
    private final class ReaderWindowProbe: UIView {
        weak var presenter: Presenter?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window else { return }
            let cover: Bool
            if #available(iOS 27.1, *) {
                cover = ReaderToolSheet.usesCoverQuickTools(in: window)
            } else {
                cover = false
            }
            let traits = window.traitCollection
            let shortPhone = traits.userInterfaceIdiom == .phone && traits.verticalSizeClass == .compact
            presenter?.setQuickTools(cover: cover, tight: shortPhone || (cover && window.bounds.width > window.bounds.height))
        }
    }

    @available(iOS 27.1, *)
    static func usesCoverQuickTools(in window: UIWindow) -> Bool {
        let traits = window.traitCollection
        return usesCoverQuickTools(
            in: window.bounds, idiom: traits.userInterfaceIdiom,
            verticalBar: traits.verticalBarEdge != .unspecified,
            divided: !window.reservedRegions(kind: .division).isEmpty,
            occlusions: window.reservedRegions(kind: .occlusion).map(\.frame))
    }

    // With a vertical bar the native back and details controls occupy two
    // rows. A camera above those controls shifts the whole stack down.
    static func coverHeightLimit(in bounds: CGRect, bar: CGRect, bottom: CGFloat, corners: [CGRect]) -> CGFloat {
        let start = corners.contains { $0.minY <= bounds.minY } ? bar.maxY : bar.minY
        let controlsBottom = start + 2 * bar.height
        let bottomInset = corners.filter { $0.maxY >= bounds.maxY }.reduce(bottom) { max($0, bounds.maxY - $1.minY) }
        return max(0, bounds.maxY - controlsBottom - bottomInset - 8)
    }

    // A horizontal sheet can reserve a bottom camera corner that the
    // source window reserves along its side. Use the actual detent remainder
    // once, rejecting stale values while UIKit is changing the root frame.
    static func footerInset(reserve: CGFloat, windowBottom: CGFloat, sheetBottom: CGFloat) -> CGFloat? {
        guard reserve >= -0.5, reserve <= max(windowBottom, sheetBottom) + 0.5 else { return nil }
        return max(0, reserve)
    }

    // The inner display can also show a vertical status cluster, even in a
    // compact window. Require a separate lens inside a corner reservation.
    static func usesCoverQuickTools(
        in bounds: CGRect, idiom: UIUserInterfaceIdiom, verticalBar: Bool, divided: Bool, occlusions: [CGRect]
    ) -> Bool {
        guard idiom == .phone, verticalBar, !divided else { return false }
        return occlusions.contains { corner in
            let horizontal = corner.minX <= bounds.minX || corner.maxX >= bounds.maxX
            let vertical = corner.minY <= bounds.minY || corner.maxY >= bounds.maxY
            guard horizontal && vertical else { return false }
            return occlusions.contains { lens in
                lens != corner && !lens.isEmpty && abs(lens.width - lens.height) < 1
                    && bounds.contains(lens) && corner.contains(lens)
                    && (lens.maxX < bounds.midX || lens.minX > bounds.midX)
                    && (lens.maxY < bounds.midY || lens.minY > bounds.midY)
            }
        }
    }

    func makeCoordinator() -> Presenter { presenter }

    func makeUIView(context: Context) -> UIView {
        let view = ReaderWindowProbe()
        view.presenter = presenter
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        presenter.bridgeView = view
        presenter.project(configuration, dismissed: dismissed)
    }

    static func dismantleUIView(_ view: UIView, coordinator: Presenter) {
        coordinator.detach(view)
    }

    @MainActor final class Presenter {
        fileprivate weak var bridgeView: UIView?
        private var configuration: Configuration?
        private var dismissed: ((ReaderHostToken, Bool) -> Void)?
        private weak var source: UIViewController?
        private var panel: Panel?
        private var waitingForPresentation = false

        private(set) var usesCoverQuickTools = false

        private(set) var usesTightLayout = false

        func coverLimit() -> CGFloat? {
            guard #available(iOS 27.1, *), usesCoverQuickTools, usesTightLayout, let window = bridgeView?.window,
                let bar = source?.navigationController?.navigationBar
            else { return nil }
            let frame = bar.convert(bar.bounds, to: window)
            guard frame.height > 0, frame.minY >= 0 else { return nil }
            return ReaderToolSheet.coverHeightLimit(
                in: window.bounds, bar: frame, bottom: window.safeAreaInsets.bottom,
                corners: window.reservedRegions(kind: .occlusion).map(\.frame))
        }

        fileprivate func setQuickTools(cover: Bool, tight: Bool) {
            guard cover != usesCoverQuickTools || tight != usesTightLayout else { return }
            usesTightLayout = tight
            usesCoverQuickTools = cover
            Task { @MainActor [weak self] in self?.synchronize() }
        }

        func setSource(_ source: UIViewController?) {
            self.source = source
            Task { @MainActor [weak self] in self?.synchronize() }
        }

        func project(_ configuration: Configuration?, dismissed: @escaping (ReaderHostToken, Bool) -> Void) {
            self.configuration = configuration
            self.dismissed = dismissed
            Task { @MainActor [weak self] in self?.synchronize() }
        }

        fileprivate func detach(_ view: UIView) {
            guard bridgeView === view else { return }
            bridgeView = nil
            configuration = nil
            if panel == nil { dismissed = nil }
            synchronize()
        }

        fileprivate func synchronize() {
            if let panel {
                guard !panel.isBeingPresented, !panel.isBeingDismissed else { return }
                if let configuration, configuration.token.id == panel.token.id {
                    panel.update(configuration)
                    if !configuration.dismissing { return }
                }
                panel.freezeInput()
                panel.dismiss(animated: true) { [weak self, weak panel] in
                    guard let panel else { return }
                    self?.release(panel, interactive: false)
                }
                return
            }
            #if DEBUG
                if configuration != nil, ProcessInfo.processInfo.arguments.contains("--reader-compact-sheet-trace") {
                    let logger = Logger(subsystem: "dev.moonread.Moonread", category: "compactPrototype")
                    let occupied = source?.presentedViewController.map { String(describing: type(of: $0)) } ?? "none"
                    logger.notice(
                        "mount source=\(self.source != nil) window=\(self.source?.viewIfLoaded?.window != nil) occupied=\(occupied, privacy: .public)"
                    )
                }
            #endif
            guard !waitingForPresentation, let configuration, !configuration.dismissing,
                let source, let window = source.viewIfLoaded?.window
            else { return }
            if let occupied = source.presentedViewController {
                // A navigation return and a modal dismissal can share the
                // same UIKit transition. Mount after that transition releases
                // the presenter instead of issuing a second modal request.
                if let transition = occupied.transitionCoordinator ?? source.transitionCoordinator,
                    transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.presentationFreed() })
                {
                    waitingForPresentation = true
                }
                return
            }
            let panel = Panel(configuration, initialWidth: window.bounds.width)
            // In compact height, a full-screen sheet hides the reader's tap-to-dismiss area.
            panel.sheetPresentationController?.prefersEdgeAttachedInCompactHeight = window.traitCollection.userInterfaceIdiom == .phone
            self.panel = panel
            panel.interactivelyDismissed = { [weak self, weak panel] in
                guard let panel else { return }
                self?.release(panel, interactive: true)
            }
            configuration.scope.attach(panel)
            source.present(panel, animated: true) { [weak self] in self?.synchronize() }
        }

        private func presentationFreed() {
            waitingForPresentation = false
            Task { @MainActor [weak self] in self?.synchronize() }
        }

        private func release(_ panel: Panel, interactive: Bool) {
            guard self.panel === panel else { return }
            self.panel = nil
            dismissed?(panel.token, interactive)
            if bridgeView == nil { dismissed = nil }
        }
    }

    private final class Panel: UIViewController, UISheetPresentationControllerDelegate {
        private static let listeningHandoff: CGFloat = 28
        #if DEBUG
            private static let traceGeometry = ProcessInfo.processInfo.arguments.contains("--reader-compact-sheet-trace")
            private static let logger = Logger(subsystem: "dev.moonread.Moonread", category: "compactPrototype")
        #endif
        private let viewport = UIScrollView()
        private weak var outgoingContent: UIView?
        private let detents = ReaderToolDetents()
        private let contentHost: UIHostingController<AnyView>
        private let footerHost: UIHostingController<AnyView>
        private let detailsHost = UIHostingController(rootView: AnyView(EmptyView()))
        private let initialWidth: CGFloat
        // Keep the system bar policy stable when the same sheet moves between tools and tasks.
        private let horizontalTools: Bool
        @available(iOS 27.1, *)
        override var preferredVerticalBarBehavior: UIVerticalBarBehavior {
            horizontalTools ? .disabled : .automatic
        }
        private var configuration: Configuration
        private var contentHeight: NSLayoutConstraint?
        private var footerHeight: NSLayoutConstraint?
        private var footerBottom: NSLayoutConstraint?
        private var measuredWidth: CGFloat?
        private var reportedCompactHeight: CGFloat?
        private var compactPageChanged = true
        private var appeared = false
        private var freezingInput = false
        private var isUpdatingDetents = false
        private var pendingAnnotationSize: ReaderAnnotationPanelSize?
        private var detailsVisible = false
        private var detailsReady = false
        private var retainedDetails = false
        private var voicePageVisible = false
        private var playbackRevealed: UUID?
        private var startHeight: CGFloat?
        private var displayLink: CADisplayLink?
        private var glass: UIVisualEffectView?
        var interactivelyDismissed: (() -> Void)?
        var token: ReaderHostToken { configuration.token }

        init(_ configuration: Configuration, initialWidth: CGFloat) {
            self.configuration = configuration
            self.initialWidth = initialWidth
            horizontalTools = configuration.compact.usesHorizontalTools
            contentHost = UIHostingController(rootView: configuration.content(false, configuration.showsTools))
            footerHost = UIHostingController(rootView: configuration.footer(configuration.showsTools))
            super.init(nibName: nil, bundle: nil)
            modalPresentationStyle = .formSheet
            loadViewIfNeeded()
            if let sheet = sheetPresentationController {
                sheet.prefersScrollingExpandsWhenScrolledToEdge = false
                sheet.delegate = self
            }
            updateLayout(at: initialWidth, animated: false)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.accessibilityIdentifier = "readerBottomPanel"
            viewport.contentInsetAdjustmentBehavior = .never
            viewport.showsVerticalScrollIndicator = false
            viewport.clipsToBounds = true
            viewport.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(viewport)

            let content = embed(contentHost, in: viewport, allowsSafeArea: false)
            let footer = embed(footerHost, in: view, allowsSafeArea: false)
            let details = embed(detailsHost, in: view, allowsSafeArea: true)
            let contentHeight = content.heightAnchor.constraint(equalToConstant: 0)
            let footerHeight = footer.heightAnchor.constraint(equalToConstant: 0)
            let viewportTop = viewport.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
            self.contentHeight = contentHeight
            self.footerHeight = footerHeight
            let footerBottom = footer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            self.footerBottom = footerBottom
            NSLayoutConstraint.activate([
                details.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                details.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                details.topAnchor.constraint(equalTo: view.topAnchor),
                details.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                footer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                footer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                footerBottom,
                footerHeight,
                viewportTop,
                viewport.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                viewport.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                viewport.bottomAnchor.constraint(equalTo: footer.topAnchor),
                content.leadingAnchor.constraint(equalTo: viewport.contentLayoutGuide.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: viewport.contentLayoutGuide.trailingAnchor),
                content.topAnchor.constraint(equalTo: viewport.contentLayoutGuide.topAnchor),
                content.bottomAnchor.constraint(equalTo: viewport.contentLayoutGuide.bottomAnchor),
                content.widthAnchor.constraint(equalTo: viewport.frameLayoutGuide.widthAnchor),
                contentHeight,
            ])
            applyAppearance()
            applyInput()
        }

        private func embed(_ host: UIHostingController<AnyView>, in container: UIView, allowsSafeArea: Bool) -> UIView {
            addChild(host)
            if !allowsSafeArea { host.safeAreaRegions = [] }
            host.view.backgroundColor = .clear
            host.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(host.view)
            host.didMove(toParent: self)
            return host.view
        }

        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            // UIKit supplies the actual floating or edge-attached width during its first layout.
            let width = view.safeAreaLayoutGuide.layoutFrame.width
            if !freezingInput, width > 0, measuredWidth != width {
                updateLayout(at: width, animated: appeared)
            }
            layoutFooterBottom()
        }

        private func layoutFooterBottom() {
            guard !freezingInput, let selection = sheetPresentationController?.selectedDetentIdentifier,
                let maximum = detents.maximumHeight, let window = view.window
            else { return }
            let requested: CGFloat
            switch selection {
            case ReaderToolDetents.compact: requested = detents.compactHeight
            case ReaderToolDetents.tools: requested = detents.toolsHeight
            default: return
            }
            // The detent is the height above the bottom reserve of the
            // actual presented root. UIKit may temporarily report a smaller
            // safe area while the form sheet is sliding into its window.
            guard
                let inset = ReaderToolSheet.footerInset(
                    reserve: view.bounds.height - min(requested, maximum),
                    windowBottom: window.safeAreaInsets.bottom, sheetBottom: view.safeAreaInsets.bottom)
            else { return }
            if footerBottom?.constant != -inset { footerBottom?.constant = -inset }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            #if DEBUG
                if Self.traceGeometry, let window = view.window {
                    let root = view.convert(view.bounds, to: window)
                    let footer = footerHost.view.frame
                    Self.logger.notice(
                        "layout root=\(root.minX) \(root.minY) \(root.width) \(root.height) safe=\(self.view.safeAreaInsets.bottom) windowSafe=\(window.safeAreaInsets.bottom) footer=\(footer.minY) \(footer.height) bounds=\(self.view.bounds.height) detent=\(self.detents.compactHeight)"
                    )
                }
            #endif
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if !appeared {
                appeared = true
                configuration.confirmed(token)
            }
            samplePresentation()
            updateSampling()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let transitionCoordinator, transitionCoordinator.isInteractive else { return }
            freezeInput()
            transitionCoordinator.notifyWhenInteractionChanges { [weak self] context in
                guard let self, context.isCancelled else { return }
                freezingInput = false
                applyInput()
                updateSampling()
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            displayLink?.invalidate()
            displayLink = nil
        }

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            configuration.inputEnabled && configuration.allowsDismissal && !freezingInput
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            interactivelyDismissed?()
        }

        func sheetPresentationControllerDidChangeSelectedDetentIdentifier(_ sheet: UISheetPresentationController) {
            guard !isUpdatingDetents, !freezingInput, configuration.inputEnabled, let selection = sheet.selectedDetentIdentifier else {
                return
            }
            configuration.selected(selection)
        }

        func freezeInput() {
            freezingInput = true
            applyInput()
            updateSampling()
        }

        func update(_ next: Configuration) {
            guard !freezingInput else { return }
            if configuration.face != next.face, appeared, !detailsVisible, !next.expanded, !next.dismissing,
                configuration.compact != .none, next.compact != .none
            {
                fadeCompactContent(reduced: next.reduceMotion)
            }
            if configuration.compact != next.compact {
                compactPageChanged = true
                retainedDetails = false
                detents.listeningHeight = 0
                voicePageVisible = false
                playbackRevealed = nil
                startHeight = nil
            }
            if next.expanded != configuration.expanded || next.mode != configuration.mode {
                detailsReady = false
            }
            if next.scope.origin != configuration.scope.origin { next.scope.attach(self) }
            configuration = next
            applyInput()
            if next.dismissing {
                if case .stopping = next.listening?.transition {
                    contentHost.rootView = next.content(false, next.showsTools)
                }
                return
            }
            updateLayout(at: measuredWidth ?? initialWidth, animated: appeared)
            updateSampling()
        }

        // Keep the old face at its original size. Only the new SwiftUI content
        // participates in measurement, input and accessibility during the resize.
        private func fadeCompactContent(reduced: Bool) {
            guard let content = contentHost.viewIfLoaded else { return }
            let timing = MotionTokens.accessoryFade(reduced: reduced)
            outgoingContent?.removeFromSuperview()
            if let old = content.snapshotView(afterScreenUpdates: false) {
                old.frame = content.frame
                old.alpha = CGFloat(content.layer.presentation()?.opacity ?? 1)
                old.isUserInteractionEnabled = false
                old.accessibilityElementsHidden = true
                viewport.addSubview(old)
                outgoingContent = old
                UIView.animate(withDuration: timing.fadeOut, delay: 0, options: reduced ? .curveLinear : .curveEaseInOut) {
                    old.alpha = 0
                } completion: { _ in
                    old.removeFromSuperview()
                }
            }
            // Start at transaction commit. An absolute beginTime would count
            // the incoming SwiftUI measurement against the fade-out interval.
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.duration = timing.delay + timing.fadeIn
            fade.values = reduced ? [0, 1] : [0, 0, 1]
            if !reduced {
                fade.keyTimes = [0, NSNumber(value: timing.delay / fade.duration), 1]
                fade.timingFunctions = [.init(name: .linear), .init(name: .easeInEaseOut)]
            }
            content.layer.add(fade, forKey: "readerContentFade")
        }

        private func applyAppearance() {
            if overrideUserInterfaceStyle != configuration.scheme { overrideUserInterfaceStyle = configuration.scheme }
            let showsGlass = configuration.listening?.standalone == true && !keepsStartControls && !detailsVisible
            if #available(iOS 26.0, *), showsGlass {
                if glass == nil {
                    let background = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
                    background.isUserInteractionEnabled = false
                    background.frame = view.bounds
                    background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    view.insertSubview(background, at: 0)
                    glass = background
                }
                if view.backgroundColor != .clear { view.backgroundColor = .clear }
            } else {
                glass?.removeFromSuperview()
                glass = nil
                if view.backgroundColor != configuration.background { view.backgroundColor = configuration.background }
            }
        }

        private func applyInput() {
            let enabled = configuration.inputEnabled && !freezingInput
            view.isUserInteractionEnabled = enabled
            view.accessibilityElementsHidden = !enabled
        }

        private var isTask: Bool {
            switch configuration.mode {
            case .task, .resizableTask, .annotation: true
            default: false
            }
        }

        private var usesListeningDetents: Bool {
            if case .listening = configuration.mode { return true }
            return false
        }

        private var start: (id: UUID, fromDetails: Bool)? {
            guard case .starting(let id, let fromDetails) = configuration.listening?.transition else { return nil }
            return (id, fromDetails)
        }

        private var keepsStartControls: Bool { start.map { $0.id != playbackRevealed } ?? false }

        private func updateLayout(at width: CGFloat, animated: Bool) {
            guard !isUpdatingDetents else { return }
            guard let sheet = sheetPresentationController else { return }
            let previous = detents.compactHeight
            let previousTools = detents.toolsHeight
            let previousMode = detents.mode
            isUpdatingDetents = true
            defer { isUpdatingDetents = false }
            if sheet.prefersGrabberVisible != configuration.showsGrabber {
                sheet.prefersGrabberVisible = configuration.showsGrabber
            }
            let switchingTools = compactPageChanged && configuration.compact.usesHorizontalTools
            measureCompact(width)
            configureFaces()
            let mode =
                voicePageVisible
                ? ReaderToolDetents.Mode.listening(voices: true, hasTools: configuration.mode.hasToolsTier) : configuration.mode
            let selection = detents.selection(
                for: mode, expanded: configuration.expanded || voicePageVisible, showsTools: configuration.showsTools)
            let changedHeights = detents.compactHeight != previous || detents.toolsHeight != previousTools
            guard mode != previousMode || changedHeights || (selection != nil && sheet.selectedDetentIdentifier != selection) else {
                return
            }
            let changes = {
                self.detents.apply(mode, selection: selection, to: sheet)
                if changedHeights { sheet.invalidateDetents() }
            }
            if animated && !configuration.reduceMotion {
                // Lay out incoming controls at their natural height before UIKit
                // animates the sheet. Otherwise the stepper and palette animate
                // from the previous panel's shorter layout.
                // Replacing the annotation detail's NavigationStack with the
                // editor retires its layout guides. Flush that change before
                // UIKit starts resizing the same sheet for the new route.
                let editingAnnotation = previousMode == .annotation && mode == .task
                if switchingTools || editingAnnotation || (mode == .resizableTask && mode != previousMode) { view.layoutIfNeeded() }
                sheet.animateChanges(changes)
            } else {
                UIView.performWithoutAnimation(changes)
            }
        }

        private func measureCompact(_ width: CGFloat) {
            let widthChanged = measuredWidth != width
            measuredWidth = width
            guard !isTask else { return }
            let keepsStart = keepsStartControls && start?.fromDetails != true
            let showsTools = configuration.showsTools || keepsStart
            contentHost.rootView = configuration.content(keepsStart, showsTools)
            footerHost.rootView = configuration.footer(showsTools)
            let size = CGSize(width: width, height: .greatestFiniteMagnitude)
            let top = ceil(contentHost.sizeThatFits(in: size).height)
            let footer = ceil(footerHost.sizeThatFits(in: size).height)
            contentHeight?.constant = top
            footerHeight?.constant = footer
            let limit = configuration.compact.usesHorizontalTools ? configuration.coverLimit() : nil
            let target = max(60, min(top + footer, limit ?? .infinity))
            if keepsStart {
                if startHeight == nil { startHeight = height(withTools: false, size: size) }
                detents.compactHeight = startHeight ?? target
                if configuration.mode.hasToolsTier {
                    detents.toolsHeight = height(withTools: true, size: size)
                }
            } else if configuration.mode.hasToolsTier {
                detents.compactHeight = showsTools ? height(withTools: false, size: size) : target
                detents.toolsHeight = showsTools ? target : height(withTools: true, size: size)
            } else if !configuration.expanded || widthChanged || compactPageChanged || start != nil {
                detents.compactHeight = target
            }
            compactPageChanged = false
            reportCompactHeight()
        }

        private func height(withTools: Bool, size: CGSize) -> CGFloat {
            let content = UIHostingController(rootView: configuration.content(false, withTools))
            let footer = UIHostingController(rootView: configuration.footer(withTools))
            return max(60, ceil(content.sizeThatFits(in: size).height) + ceil(footer.sizeThatFits(in: size).height))
        }

        private func reportCompactHeight() {
            let configuration = configuration
            let height = configuration.mode.hasToolsTier && configuration.showsTools ? detents.toolsHeight : detents.compactHeight
            Task { @MainActor [weak self] in
                guard let self, token == configuration.token, !freezingInput, reportedCompactHeight != height else { return }
                reportedCompactHeight = height
                configuration.compactHeightChanged(height)
            }
        }

        private func configureFaces() {
            // Only the selected route chooses a face. A floating sheet can
            // temporarily report zero bottom inset while restoring its tools
            // detent, even though the chosen detent isn't the details page.
            detailsVisible = isTask || configuration.expanded || keepingListeningSettings
            let visible = detailsVisible
            retainedDetails = retainedDetails || visible
            viewport.isHidden = visible
            footerHost.view.isHidden = visible
            detailsHost.view.isHidden = !visible
            detailsHost.view.accessibilityElementsHidden = !visible || !detailsReady
            applyAppearance()
            refreshDetails()
        }

        private var keepingListeningSettings: Bool {
            keepsStartControls && start?.fromDetails == true
        }

        private func refreshDetails() {
            guard retainedDetails else {
                detailsHost.rootView = AnyView(EmptyView())
                return
            }
            let token = token
            detailsHost.rootView = configuration.details(
                .init(
                    readyForInput: detailsReady && configuration.inputEnabled,
                    voices: configuration.mode.isVoices,
                    keepsStartControls: keepingListeningSettings,
                    measureListening: { [weak self] height in self?.measureListening(height, token: token) },
                    voicePageVisible: { [weak self] shown in self?.nativeVoicePage(shown, token: token) },
                    measureAnnotations: { [weak self] size in self?.measureAnnotation(size, token: token) }))
        }

        private func measureListening(_ height: CGFloat, token: ReaderHostToken) {
            guard self.token == token, usesListeningDetents, !freezingInput,
                abs(height - detents.listeningHeight) > 1
            else { return }
            detents.listeningHeight = ceil(height)
            resizeDetails()
        }

        private func measureAnnotation(_ size: ReaderAnnotationPanelSize, token: ReaderHostToken) {
            guard self.token == token, configuration.mode == .annotation, !freezingInput, size.content > 0, size.viewport > 0 else {
                return
            }
            // The native navigation stack can still be laying out its guides
            // inside this SwiftUI geometry callback. Apply only the latest
            // measurement after that pass, never resize the sheet recursively.
            pendingAnnotationSize = size
            Task { @MainActor [weak self] in
                guard let self, self.token == token, self.configuration.mode == .annotation,
                    !self.freezingInput, !self.configuration.dismissing, self.pendingAnnotationSize == size
                else { return }
                self.pendingAnnotationSize = nil
                // A custom sheet detent already receives bottom safe-area
                // space from UIKit. Only the intrinsic content and chrome
                // above that space belong in its height.
                guard let host = self.detailsHost.viewIfLoaded else { return }
                let height = size.fittingHeight(in: host.bounds.height, bottomInset: host.safeAreaInsets.bottom)
                if let current = self.detents.annotationHeight, abs(current - height) <= 1 { return }
                self.detents.annotationHeight = height
                self.resizeDetails()
            }
        }

        private func nativeVoicePage(_ shown: Bool, token: ReaderHostToken) {
            guard self.token.id == token.id, usesListeningDetents, voicePageVisible != shown else { return }
            voicePageVisible = shown
            if !shown {
                if configuration.mode.isVoices {
                    configuration.voiceNavigationReturned()
                } else {
                    updateLayout(at: measuredWidth ?? initialWidth, animated: appeared)
                }
            }
        }

        private func resizeDetails() {
            guard let sheet = sheetPresentationController, !isUpdatingDetents else { return }
            if configuration.reduceMotion {
                UIView.performWithoutAnimation { sheet.invalidateDetents() }
            } else {
                sheet.animateChanges { sheet.invalidateDetents() }
            }
            updateSampling()
        }

        private func updateSampling() {
            let needsSampling = !freezingInput && appeared && (start != nil || (detailsVisible && !detailsReady))
            if needsSampling, displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(samplePresentation))
                link.add(to: .main, forMode: .common)
                displayLink = link
            } else if !needsSampling {
                displayLink?.invalidate()
                displayLink = nil
            }
        }

        @objc private func samplePresentation() {
            guard !freezingInput, let window = view.window, let drawn = view.layer.presentation() else { return }
            let modelFrame = view.layer.convert(view.bounds, to: window.layer)
            let drawnFrame = drawn.convert(drawn.bounds, to: window.layer.presentation() ?? window.layer)
            guard modelFrame.width > 0, drawnFrame.width > 0 else { return }
            let settled = abs(modelFrame.minY - drawnFrame.minY) < 1 && abs(modelFrame.maxY - drawnFrame.maxY) < 1
            // UIKit's custom detent value excludes the sheet's bottom safe
            // area. The presented root itself extends through that area.
            let drawnHeight = (modelFrame.maxY - drawnFrame.minY) * view.bounds.width / modelFrame.width - view.safeAreaInsets.bottom
            if start != nil {
                sampleListening(height: drawnHeight, settled: settled)
            }
            let ready = settled && detailsVisible && (isTask || configuration.expanded) && !keepsStartControls
            if ready != detailsReady {
                detailsReady = ready
                detailsHost.view.accessibilityElementsHidden = !ready
                refreshDetails()
            }
            updateSampling()
        }

        private func sampleListening(height: CGFloat, settled: Bool) {
            guard let start, height <= detents.compactHeight + Self.listeningHandoff || settled else { return }
            if playbackRevealed != start.id {
                playbackRevealed = start.id
                updateLayout(at: measuredWidth ?? initialWidth, animated: false)
            }
            if settled {
                startHeight = nil
                configuration.listening?.completeStart(start.id)
            }
        }
    }
}
