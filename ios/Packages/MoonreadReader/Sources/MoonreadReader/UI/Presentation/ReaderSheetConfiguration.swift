import MoonreadDesign
import SwiftUI
import UIKit

private let listeningHandoffDeadband: CGFloat = 4

final class ReaderSheetReference {
    weak var controller: ReaderSheetConfiguration.Controller?
}

/// The existing SwiftUI sheet keeps its native presentation/dismissal. This is
/// its only detent owner: ordinary tools change a stable resolver, never a set
/// of value-identified heights. No timer or SwiftUI completion acknowledges a
/// native animation.
/// https://developer.apple.com/documentation/uikit/uisheetpresentationcontroller/invalidatedetents()
struct ReaderSheetConfiguration: UIViewControllerRepresentable {
    let reference: ReaderSheetReference
    var height: CGFloat
    var canExpand: Bool
    var listeningPage: ReaderListeningVisit?
    var holdsVoiceHeight: Bool
    var listeningHeight: CGFloat
    var currentListeningTransition: () -> ReaderListeningPanelTransition?
    var listeningStartChanged: (UUID, Bool, Bool) -> Void
    var listeningVisibilityChanged: (Bool) -> Void
    var dismissing: Bool
    var expanded: Bool
    var taskID: String?
    var footer: Footer?
    var scope: ReaderNativeToolScope
    var token: ReaderHostToken?
    var confirm: (ReaderHostToken) -> Void
    var selectionChanged: (Bool) -> Void

    struct Footer {
        let content: AnyView
        let height: CGFloat
        let enabled: Bool
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        reference.controller = controller
        return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.configuration = self
        controller.updateFooter(footer, environment: context.environment)
        controller.configure()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.detach() }

    final class Controller: UIViewController, UISheetPresentationControllerDelegate {
        private static let compactID = UISheetPresentationController.Detent.Identifier("readerCompact")
        private static let annotationID = UISheetPresentationController.Detent.Identifier("readerAnnotation")
        private static let listeningID = UISheetPresentationController.Detent.Identifier("readerListeningSettings")
        var configuration: ReaderSheetConfiguration?
        private lazy var footerHost = UIHostingController(rootView: AnyView(EmptyView()))
        private var footerHeightConstraint: NSLayoutConstraint?
        private weak var sheet: UISheetPresentationController?
        private weak var forwardedDelegate: (any UISheetPresentationControllerDelegate)?
        private var resolverHeight: CGFloat = 220
        private var mode: Mode?
        private var requestedLarge = false
        // Keep the SwiftUI request separate from UIKit's interactive selection.
        private var listeningExpansion: Bool?
        private var applying = false
        private var confirmedID: UUID?
        private var appeared = false
        private var listeningHeight: CGFloat = 0
        private var displayLink: CADisplayLink?
        private var lastListeningVisibility: Bool?
        private var maximumDetentHeight: CGFloat?
        private var listeningStartResize: (id: UUID, height: CGFloat)?
        private var revealedListeningStart: UUID?
        private lazy var compact = UISheetPresentationController.Detent.custom(identifier: Self.compactID) { [weak self] context in
            let maximumHeight = context.maximumDetentValue
            self?.maximumDetentHeight = maximumHeight
            return min(self?.resolverHeight ?? 220, maximumHeight)
        }
        private lazy var annotation = UISheetPresentationController.Detent.custom(identifier: Self.annotationID) { [weak self] context in
            min(self?.resolverHeight ?? 220, context.maximumDetentValue * 0.82)
        }
        private lazy var listening = UISheetPresentationController.Detent.custom(identifier: Self.listeningID) { [weak self] context in
            guard let self else { return nil }
            let maximumHeight = context.maximumDetentValue
            maximumDetentHeight = maximumHeight
            return min(max(resolverHeight + 52, listeningHeight), maximumHeight)
        }
        private enum Mode: Equatable { case compact, expandable, listening, voices, task, resizableTask, annotationDetails }

        override func loadView() { view = FooterContainerView() }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            configure()
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            configure()
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            configure()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
            configure()
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            stopSamplingListeningHeight()
        }

        func updateFooter(_ footer: Footer?, environment: EnvironmentValues) {
            guard let footer else {
                if footerHeightConstraint != nil { footerHost.view.isHidden = true }
                return
            }
            footerHost.rootView = AnyView(
                footer.content.themeScope(environment.theme)
                    .environment(\.locale, environment.locale)
                    .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
                    .environment(\.layoutDirection, environment.layoutDirection)
                    .environment(\.moonreadReduceMotion, environment.moonreadReduceMotion))
            footerHost.view.isHidden = false
            footerHost.view.isUserInteractionEnabled = footer.enabled
            footerHost.view.accessibilityElementsHidden = !footer.enabled
        }

        private func pinFooter(in owner: UIViewController, height: CGFloat) {
            if let footerHeightConstraint {
                footerHeightConstraint.constant = height
                return
            }
            // A lifecycle callback can precede the view's insertion in the sheet.
            guard view.isDescendant(of: owner.view) else { return }
            addChild(footerHost)
            footerHost.safeAreaRegions = []
            let footerView = footerHost.view!
            footerView.backgroundColor = .clear
            footerView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(footerView)
            let safeArea = owner.view.safeAreaLayoutGuide
            let heightConstraint = footerView.heightAnchor.constraint(equalToConstant: height)
            NSLayoutConstraint.activate([
                footerView.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
                footerView.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
                footerView.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor),
                heightConstraint,
            ])
            footerHeightConstraint = heightConstraint
            footerHost.didMove(toParent: self)
        }

        // Preserve the SwiftUI accessibility subtree and let touches outside
        // the footer continue to the sheet's SwiftUI content.
        private final class FooterContainerView: UIView {
            override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
                let hit = super.hitTest(point, with: event)
                return hit === self ? nil : hit
            }
        }

        private func sampleListeningHeight(_ enabled: Bool) {
            guard enabled else {
                stopSamplingListeningHeight()
                return
            }
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(readListeningHeight))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func readListeningHeight() {
            guard let configuration, configuration.listeningPage != nil, let window = view.window,
                let visible = view.layer.presentation()
            else { return }
            let transition = configuration.currentListeningTransition()
            if case .stopping = transition { return }
            guard !configuration.dismissing, sheet?.presentedViewController.isBeingDismissed != true else { return }
            let model = view.layer.convert(view.bounds, to: window.layer)
            let drawn = visible.convert(visible.bounds, to: window.layer.presentation() ?? window.layer)
            guard model.width > 0, drawn.width > 0 else { return }
            // The system moves/scales the floating sheet during a drag. Read
            // the presented top against the resting bottom in the same window.
            let height = (model.maxY - drawn.minY) * view.bounds.width / model.width
            guard height.isFinite else { return }
            if case .starting(let id, _) = transition {
                guard let resize = listeningStartResize, resize.id == id else { return }
                let ready = height <= resize.height + listeningHandoff
                // A detent invalidation updates the model before the sheet
                // finishes moving. Acknowledge only the native drawn frame.
                let settled = ready && abs(model.minY - drawn.minY) < 1 && abs(model.maxY - drawn.maxY) < 1
                if settled {
                    lastListeningVisibility = false
                    listeningStartResize = nil
                }
                if settled || (ready && revealedListeningStart != id) {
                    revealedListeningStart = id
                    configuration.listeningStartChanged(id, ready, settled)
                }
                return
            }
            let handoffHeight = configuration.height + listeningHandoff
            let handoffUnreachable = maximumDetentHeight.map { $0 < handoffHeight + listeningHandoffDeadband } ?? false
            // Give a held drag a small spatial deadband at the handoff.
            let deadband = lastListeningVisibility == true ? -listeningHandoffDeadband : listeningHandoffDeadband
            // If even the tallest detent can't reveal settings by height, the
            // expanded selection chooses the visible face in both directions.
            let visibleDetails = handoffUnreachable ? configuration.expanded : height >= handoffHeight + deadband
            guard lastListeningVisibility != visibleDetails else { return }
            lastListeningVisibility = visibleDetails
            configuration.listeningVisibilityChanged(visibleDetails)
        }

        private func stopSamplingListeningHeight() {
            displayLink?.invalidate()
            displayLink = nil
            lastListeningVisibility = nil
            listeningStartResize = nil
        }
        private func confirmInstallation() {
            guard sheet != nil, let configuration, let token = configuration.token, confirmedID != token.id else { return }
            confirmedID = token.id
            Task { @MainActor in configuration.confirm(token) }
        }

        func configure() {
            guard !applying, let configuration, !configuration.dismissing else { return }
            if case .stopping = configuration.currentListeningTransition() { return }
            guard let owner = ReaderNativeLayerRegistry.presentedRoot(containing: self),
                !owner.isBeingDismissed, let sheet = owner.sheetPresentationController
            else { return }
            if configuration.scope.registry.origin(for: owner) != configuration.scope.origin {
                configuration.scope.attach(owner)
            }
            applying = true
            defer { applying = false }
            if self.sheet !== sheet {
                detach()
                self.sheet = sheet
                mode = nil
            }
            if sheet.delegate !== self {
                forwardedDelegate = sheet.delegate
                sheet.delegate = self
            }
            if let footer = configuration.footer { pinFooter(in: owner, height: footer.height) }
            if appeared { confirmInstallation() }
            let next: Mode =
                switch configuration.taskID {
                case "ai": .resizableTask
                case "annotationDetails": .annotationDetails
                case .some: .task
                case nil:
                    switch configuration.listeningPage {
                    case .voices: .voices
                    case .controls: configuration.expanded && configuration.holdsVoiceHeight ? .voices : .listening
                    case nil: configuration.canExpand ? .expandable : .compact
                    }
                }
            sampleListeningHeight(configuration.listeningPage != nil)
            let large = next == .task || ((next == .expandable || next == .listening || next == .voices) && configuration.expanded)
            let changedMode = mode != next
            let changedHeight =
                abs(resolverHeight - configuration.height) > 1
                || (next == .listening && abs(listeningHeight - configuration.listeningHeight) > 1)
            let isListening = next == .listening || next == .voices
            let changedSelection =
                isListening
                ? listeningExpansion != large
                : next != .resizableTask && requestedLarge != large
            guard changedMode || changedHeight || changedSelection else { return }
            let first = mode == nil
            mode = next
            requestedLarge = large
            listeningExpansion = isListening ? large : nil
            let changes = {
                self.resolverHeight = configuration.height
                self.listeningHeight = configuration.listeningHeight
                if changedMode {
                    sheet.detents =
                        switch next {
                        case .resizableTask: [.medium(), .large()]
                        case .annotationDetails: [self.annotation]
                        case .compact: [self.compact]
                        case .listening: [self.compact, self.listening]
                        case .expandable, .voices, .task: [self.compact, .large()]
                        }
                    sheet.largestUndimmedDetentIdentifier =
                        next == .task || next == .annotationDetails || next == .resizableTask
                        ? nil : Self.compactID
                    sheet.prefersScrollingExpandsWhenScrolledToEdge = false
                    sheet.prefersGrabberVisible = true
                    sheet.preferredCornerRadius = 32
                }
                if changedMode || changedSelection {
                    let selected: UISheetPresentationController.Detent.Identifier =
                        switch next {
                        case .resizableTask: .medium
                        case .annotationDetails: Self.annotationID
                        case .listening: large ? Self.listeningID : Self.compactID
                        default: large ? .large : Self.compactID
                        }
                    if !isListening || sheet.selectedDetentIdentifier != selected { sheet.selectedDetentIdentifier = selected }
                }
                if !isListening || changedHeight { sheet.invalidateDetents() }
            }
            if first || (isListening && !changedMode && !changedSelection) { changes() } else { sheet.animateChanges(changes) }
        }
        func resize(to height: CGFloat, listeningStart: UUID?, alongside: () -> Void) {
            guard let sheet, mode != nil, !sheet.presentedViewController.isBeingDismissed else {
                alongside()
                return
            }
            // A native invalidation can lay out this child synchronously,
            // before SwiftUI sends the updated configuration. Do not let that
            // re-enter configure() with the previous height.
            applying = true
            defer { applying = false }
            configuration?.height = height
            if let listeningStart { listeningStartResize = (listeningStart, height) }
            // Commit SwiftUI's new layout and the native resolver in the same
            // resize context, before the next representable update.
            sheet.animateChanges {
                resolverHeight = height
                alongside()
                sheet.invalidateDetents()
            }
        }
        func detach() {
            if let footerHeightConstraint {
                footerHost.willMove(toParent: nil)
                footerHeightConstraint.isActive = false
                footerHost.view.removeFromSuperview()
                footerHost.removeFromParent()
                self.footerHeightConstraint = nil
            }
            stopSamplingListeningHeight()
            maximumDetentHeight = nil
            if let sheet, sheet.delegate === self { sheet.delegate = forwardedDelegate }
            sheet = nil
            forwardedDelegate = nil
        }
        func sheetPresentationControllerDidChangeSelectedDetentIdentifier(_ sheetPresentationController: UISheetPresentationController) {
            if !applying, mode != .resizableTask, mode != .annotationDetails {
                let selected = sheetPresentationController.selectedDetentIdentifier
                let large = selected == .large || (mode == .listening && selected == Self.listeningID)
                requestedLarge = large
                if configuration?.currentListeningTransition() == nil { configuration?.selectionChanged(large) }
            }
            forwardedDelegate?.sheetPresentationControllerDidChangeSelectedDetentIdentifier?(sheetPresentationController)
        }
        // SwiftUI still receives its adaptive-presentation callbacks (including
        // shouldDismiss/didDismiss); this bridge never owns the sheet binding.
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (forwardedDelegate?.responds(to: selector) ?? false)
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            forwardedDelegate?.responds(to: selector) == true ? forwardedDelegate : super.forwardingTarget(for: selector)
        }
    }
}
