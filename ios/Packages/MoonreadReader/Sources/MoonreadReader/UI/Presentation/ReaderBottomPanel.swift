import MoonreadDesign
import MoonreadCoreBindings
import SwiftUI
import UIKit

/// The compact content and its fixed footer share one render and native sheet
/// transition. Only the content above the four tools needs measurement.
struct ReaderBottomPanel<Compact: View, Footer: View, Details: View, TaskContent: View>: View {
    @Binding var expanded: Bool
    @Binding var compactHeight: CGFloat
    let canExpand: Bool
    let listeningPage: ReaderListeningVisit?
    let isPlaybackActive: () -> Bool
    let currentListeningTransition: () -> ReaderListeningPanelTransition?
    let completeListeningStart: (UUID) -> Void
    let input: ReaderInputAdmission
    let dismissing: Bool
    let taskID: String?
    let scope: ReaderNativeToolScope
    let token: ReaderHostToken?
    let confirm: (ReaderHostToken) -> Void
    let footerHeight: CGFloat
    let startFooterHeight: CGFloat
    let closeTask: () -> Void
    @ViewBuilder let compact: (_ keepsStartControls: Bool) -> Compact
    @ViewBuilder let footer: (_ keepsStartControls: Bool) -> Footer
    @ViewBuilder let details: (_ readyForInput: Bool, _ voices: Bool, _ keepsStartControls: Bool,
        _ measureListening: @escaping (CGFloat) -> Void, _ voicePageVisible: @escaping (Bool) -> Void) -> Details
    @ViewBuilder let taskContent: (_ measureAnnotations: @escaping (ReaderAnnotationPanelSize) -> Void) -> TaskContent
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var nativeSheet = ReaderSheetReference()
    @State private var phase = PanelLayoutPhase.compact(.init())
    @State private var annotationHeight: CGFloat?
    @State private var listeningHeight: CGFloat = 0
    @State private var listeningDetailsVisible: Bool?
    @State private var retainedVoices = false
    @State private var nativeVoicePageVisible = false
    @State private var revealedStart: UUID?
    @State private var startSettingsHeight: CGFloat = 0

    private var wantsExpanded: Bool { canExpand && expanded && taskID == nil }
    private var compactVisible: Bool { taskID == nil && !wantsExpanded }
    private var showsAnnotations: Bool { taskID == "annotationDetails" }
    private var detentHeight: CGFloat { showsAnnotations ? annotationHeight ?? compactHeight : compactHeight }
    private var listeningTransition: ReaderListeningPanelTransition? { currentListeningTransition() }
    private var showsPlayback: Bool { stoppingListening || isPlaybackActive() }
    private var listeningStart: UUID? {
        if case .starting(let id, _) = listeningTransition { return id }
        return nil
    }
    private var stoppingListening: Bool {
        if case .stopping = listeningTransition { return true }
        return false
    }

    var body: some View {
        GeometryReader { geometry in
            let sheetHeight = geometry.size.height
            ZStack(alignment: .bottom) {
                if let taskID {
                    taskContent { measurement in
                        updateAnnotationHeight(measurement, sheetHeight: sheetHeight)
                    }
                        .id(taskID)
                        .allowsHitTesting(input.enabled)
                        .accessibilityHidden(!input.enabled)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .transition(MotionTokens.accessoryContent(reduced: reduceMotion))
                } else {
                    if listeningPage != nil {
                        listeningAccessory(in: geometry)
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
                    } else {
                        accessoryContent(in: geometry)
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
                            .transition(.identity)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
        }
        .overlay(ReaderSheetConfiguration(reference: nativeSheet, height: detentHeight, canExpand: canExpand,
            listeningPage: listeningPage, holdsVoiceHeight: nativeVoicePageVisible,
            listeningHeight: listeningHeight, currentListeningTransition: currentListeningTransition,
            listeningStartChanged: { id, ready, finished in
                if ready { revealedStart = id }
                if finished {
                    listeningDetailsVisible = false
                    completeListeningStart(id)
                }
            }, listeningVisibilityChanged: { visible in
                listeningDetailsVisible = visible
            },
            dismissing: dismissing, expanded: wantsExpanded, taskID: taskID, scope: scope, token: token, confirm: confirm) { large in
                guard input.enabled else { return }
                if taskID != nil { if !large { closeTask() }; return }
                if canExpand, expanded != large { expanded = large }
            }.allowsHitTesting(false).accessibilityHidden(true))
        .background { Color(uiColor: theme.surface).ignoresSafeArea() }
        .presentationBackground(Color(uiColor: theme.surface))
        .onPreferenceChange(ReaderPanelSize.self, perform: updateMeasurement)
        .onChange(of: wantsExpanded, initial: true) { _, expanded in setExpanded(expanded) }
        .onChange(of: showsAnnotations) { _, showing in if !showing { annotationHeight = nil } }
        .onChange(of: listeningPage == nil) { _, inactive in
            if inactive {
                listeningHeight = 0; listeningDetailsVisible = nil; retainedVoices = false; nativeVoicePageVisible = false
                startSettingsHeight = 0
            }
        }
        .onChange(of: showsPlayback) { _, playing in
            if !playing, let listeningStart { completeListeningStart(listeningStart) }
        }
        .animation(MotionTokens.accessoryResize(reduced: reduceMotion), value: taskID)
        .accessibilityElement(children: .contain).accessibilityIdentifier("readerBottomPanel")
    }

    private func updateAnnotationHeight(_ measurement: ReaderAnnotationPanelSize, sheetHeight: CGFloat) {
        guard showsAnnotations, !dismissing, measurement.content > 0, measurement.viewport > 0 else { return }
        // The scroll viewport excludes the native toolbar and the undo row.
        let chrome = max(0, sheetHeight - measurement.viewport)
        let height = ceil(measurement.content + chrome)
        if annotationHeight != height { annotationHeight = height }
    }

    private func accessoryContent(in geometry: GeometryProxy) -> some View {
        ZStack(alignment: .top) {
            if canExpand && (wantsExpanded || phase.retainsDetails) {
                details(phase.focusReady && input.enabled, false, false, { _ in }, { _ in })
                    .frame(width: geometry.size.width, height: max(240, geometry.size.height), alignment: .top)
                    .opacity(wantsExpanded ? 1 : 0)
                    .allowsHitTesting(wantsExpanded && input.enabled)
                    .accessibilityHidden(!wantsExpanded || !input.enabled)
            }
            compactContents()
                .opacity(compactVisible ? 1 : 0)
                .animation(nil, value: compactVisible)
                .allowsHitTesting(compactVisible && input.enabled)
                .accessibilityHidden(!compactVisible || !input.enabled)
        }
    }

    private func listeningAccessory(in geometry: GeometryProxy) -> some View {
        let showingStart = listeningStart.map { $0 != revealedStart } ?? false
        let startingFromDetails: Bool = if case .starting(_, let fromDetails) = listeningTransition { fromDetails } else { false }
        let detailsVisible = if stoppingListening { false }
            else if listeningStart != nil { showingStart && startingFromDetails }
            // At accessibility sizes, the preplay settings may already fill
            // the compact detent. An explicit navigation still opens details.
            else if wantsExpanded && !showsPlayback { true }
            else { listeningDetailsVisible ?? (geometry.size.height >= compactHeight + listeningHandoff) }
        let interactive = input.enabled && listeningTransition == nil
        let detailsInteractive = detailsVisible && wantsExpanded && interactive
        let compactInteractive = !detailsVisible && !wantsExpanded && interactive
        let showsStartControls = !showsPlayback || (showingStart && !startingFromDetails)
        let voices = listeningPage == .voices || (!wantsExpanded && retainedVoices && detailsVisible)
        return Color.clear
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay(alignment: .top) {
                details(detailsInteractive, voices, showingStart && startingFromDetails, { measured in
                    let height = ceil(measured)
                    if height > 0, abs(listeningHeight - height) > 1 { listeningHeight = height }
                }, { nativeVoicePageVisible = $0 })
                .frame(width: geometry.size.width, height: max(240, geometry.size.height), alignment: .top)
                .opacity(detailsVisible ? 1 : 0)
                .allowsHitTesting(detailsInteractive)
                .accessibilityHidden(!detailsInteractive)
            }
            .overlay(alignment: .bottom) {
                if showsPlayback {
                    compactContents()
                        .frame(height: min(geometry.size.height, compactHeight))
                        .opacity(detailsVisible || showingStart ? 0 : 1)
                        .allowsHitTesting(compactInteractive)
                        .accessibilityHidden(!compactInteractive)
                        .transition(.identity)
                }
            }
            .overlay(alignment: .top) {
                if showsStartControls {
                    // Keep the same settings view laid out at its outgoing
                    // size while UIKit shrinks the surrounding sheet.
                    let height = showingStart ? max(geometry.size.height, startSettingsHeight)
                        : min(geometry.size.height, compactHeight)
                    compactContents(keepsStartControls: true, measuresHeight: !showsPlayback)
                        .frame(height: height)
                        .opacity(detailsVisible ? 0 : 1)
                        .allowsHitTesting(compactInteractive)
                        .accessibilityHidden(!compactInteractive)
                        .transition(.identity)
                }
            }
            .mask(alignment: .top) {
                Rectangle().frame(height: showingStart ? max(geometry.size.height, startSettingsHeight) : geometry.size.height)
            }
            .animation(nil, value: detailsVisible)
            .animation(nil, value: showingStart)
            .onChange(of: listeningPage == .voices, initial: true) { _, showing in
                if showing || wantsExpanded { retainedVoices = showing }
            }
            .onChange(of: detailsVisible) { _, visible in
                if !visible && !wantsExpanded { retainedVoices = false }
            }
    }

    private func compactContents(keepsStartControls: Bool = false, measuresHeight: Bool = true) -> some View {
        let footerHeight = keepsStartControls ? startFooterHeight : footerHeight
        return ScrollView {
            compact(keepsStartControls)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    if measuresHeight {
                        GeometryReader { content in
                            Color.clear.preference(key: ReaderPanelSize.self,
                                value: .init(content: content.size.height, footer: footerHeight, playback: showsPlayback))
                        }
                    }
                }
        }
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer(keepsStartControls)
                .frame(maxWidth: .infinity).frame(height: footerHeight)
                .background(Color(uiColor: theme.surface))
        }
        .clipped()
    }

    private func updateMeasurement(_ measurement: PanelMeasurement) {
        guard !dismissing, !stoppingListening, taskID == nil, measurement.content + measurement.footer > 0 else { return }
        phase = phase.measured(measurement)
        if listeningPage != nil, !measurement.playback { startSettingsHeight = measurement.detent }
        if listeningStart != nil, !measurement.playback { return }
        guard !wantsExpanded, abs(measurement.detent - compactHeight) > 1 || listeningStart != nil else { return }
        if let controller = nativeSheet.controller {
            controller.resize(to: measurement.detent, listeningStart: listeningStart) { compactHeight = measurement.detent }
        } else { compactHeight = measurement.detent }
    }

    private func setExpanded(_ expanded: Bool) {
        if listeningPage != nil {
            if !expanded {
                let measured = PanelMeasurement(content: phase.measurement.content, footer: footerHeight)
                if listeningStart == nil {
                    if measured.content + measured.footer > 0 { compactHeight = measured.detent }
                } else {
                    updateMeasurement(phase.measurement)
                }
            }
            return
        }
        let transition = UUID()
        withAnimation(MotionTokens.panel(reduced: reduceMotion), completionCriteria: .removed) {
            let measurement = phase.measurement
            if !expanded, measurement.content + footerHeight > 0 {
                compactHeight = PanelMeasurement(content: measurement.content, footer: footerHeight).detent
            }
            phase = expanded ? .expanding(measurement, transition) : .collapsing(measurement, transition)
        } completion: {
            guard phase.transition == transition else { return }
            phase = expanded ? .expanded(phase.measurement) : .compact(phase.measurement)
        }
    }
}

private let listeningHandoff: CGFloat = 28
private let listeningHandoffDeadband: CGFloat = 4

private struct PanelMeasurement: Equatable {
    var content: CGFloat = 0
    var footer: CGFloat = 0
    var playback = false
    var detent: CGFloat { max(60, content + footer) }
}

private enum PanelLayoutPhase {
    case compact(PanelMeasurement), expanding(PanelMeasurement, UUID), expanded(PanelMeasurement), collapsing(PanelMeasurement, UUID)

    var measurement: PanelMeasurement {
        switch self {
        case .compact(let size), .expanded(let size), .expanding(let size, _), .collapsing(let size, _): size
        }
    }
    var transition: UUID? {
        switch self {
        case .expanding(_, let id), .collapsing(_, let id): id
        default: nil
        }
    }
    var focusReady: Bool { if case .expanded = self { return true }; return false }
    var retainsDetails: Bool { if case .compact = self { return false }; return true }
    func measured(_ size: PanelMeasurement) -> Self {
        switch self {
        case .compact: .compact(size)
        case .expanding(_, let id): .expanding(size, id)
        case .expanded: .expanded(size)
        case .collapsing(_, let id): .collapsing(size, id)
        }
    }
}

private struct ReaderPanelSize: PreferenceKey {
    static let defaultValue = PanelMeasurement()
    static func reduce(value: inout PanelMeasurement, nextValue: () -> PanelMeasurement) {
        let next = nextValue()
        if next.content + next.footer > 0 { value = next }
    }
}

/// Only the incoming accessory supplies the next natural height. Departing
/// content is still laid out for its opacity transition, but cannot delay a
/// shrink or add a second height to the measurement.
struct ReaderCompactIdentity: LayoutValueKey {
    static let defaultValue = ReaderCompactContent.none
}
struct ReaderCompactLayout: Layout {
    let selection: ReaderCompactContent
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let target = subviews.first { $0[ReaderCompactIdentity.self] == selection }
        return target?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

private final class ReaderSheetReference {
    weak var controller: ReaderSheetConfiguration.Controller?
}

/// The existing SwiftUI sheet keeps its native presentation/dismissal. This is
/// its only detent owner: ordinary tools change a stable resolver, never a set
/// of value-identified heights. No timer or SwiftUI completion acknowledges a
/// native animation.
/// https://developer.apple.com/documentation/uikit/uisheetpresentationcontroller/invalidatedetents()
private struct ReaderSheetConfiguration: UIViewControllerRepresentable {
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
    var scope: ReaderNativeToolScope
    var token: ReaderHostToken?
    var confirm: (ReaderHostToken) -> Void
    var selectionChanged: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller(); reference.controller = controller; return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.configuration = self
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

        override func loadView() { view = UIView(); view.isUserInteractionEnabled = false }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); configure() }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated); configure()
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews(); configure()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated); appeared = true; configure()
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            stopSamplingListeningHeight()
        }

        private func sampleListeningHeight(_ enabled: Bool) {
            guard enabled else { stopSamplingListeningHeight(); return }
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(readListeningHeight))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func readListeningHeight() {
            guard let configuration, configuration.listeningPage != nil, let window = view.window,
                  let visible = view.layer.presentation() else { return }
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
                  !owner.isBeingDismissed, let sheet = owner.sheetPresentationController else { return }
            if configuration.scope.registry.origin(for: owner) != configuration.scope.origin {
                configuration.scope.attach(owner)
            }
            applying = true
            defer { applying = false }
            if self.sheet !== sheet { detach(); self.sheet = sheet; mode = nil }
            if sheet.delegate !== self { forwardedDelegate = sheet.delegate; sheet.delegate = self }
            if appeared { confirmInstallation() }
            let next: Mode = switch configuration.taskID {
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
            let changedHeight = abs(resolverHeight - configuration.height) > 1
                || (next == .listening && abs(listeningHeight - configuration.listeningHeight) > 1)
            let isListening = next == .listening || next == .voices
            let changedSelection = isListening
                ? listeningExpansion != large
                : next != .resizableTask && requestedLarge != large
            guard changedMode || changedHeight || changedSelection else { return }
            let first = mode == nil
            mode = next; requestedLarge = large
            listeningExpansion = isListening ? large : nil
            let changes = {
                self.resolverHeight = configuration.height
                self.listeningHeight = configuration.listeningHeight
                if changedMode {
                    sheet.detents = switch next {
                    case .resizableTask: [.medium(), .large()]
                    case .annotationDetails: [self.annotation]
                    case .compact: [self.compact]
                    case .listening: [self.compact, self.listening]
                    case .expandable, .voices, .task: [self.compact, .large()]
                    }
                    sheet.largestUndimmedDetentIdentifier = next == .task || next == .annotationDetails || next == .resizableTask
                        ? nil : Self.compactID
                    sheet.prefersScrollingExpandsWhenScrolledToEdge = false
                    sheet.prefersGrabberVisible = true
                    sheet.preferredCornerRadius = 32
                }
                if changedMode || changedSelection {
                    let selected: UISheetPresentationController.Detent.Identifier = switch next {
                    case .resizableTask: .medium
                    case .annotationDetails: Self.annotationID
                    case .listening: large ? Self.listeningID : Self.compactID
                    default: large ? .large : Self.compactID
                    }
                    if !isListening || sheet.selectedDetentIdentifier != selected { sheet.selectedDetentIdentifier = selected }
                }
                if !isListening || changedHeight { sheet.invalidateDetents() }
            }
            if first || (isListening && !changedMode && !changedSelection) { changes() }
            else { sheet.animateChanges(changes) }
        }
        func resize(to height: CGFloat, listeningStart: UUID?, alongside: () -> Void) {
            guard let sheet, mode != nil, !sheet.presentedViewController.isBeingDismissed else { alongside(); return }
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
            stopSamplingListeningHeight()
            maximumDetentHeight = nil
            if let sheet, sheet.delegate === self { sheet.delegate = forwardedDelegate }
            sheet = nil; forwardedDelegate = nil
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
