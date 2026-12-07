import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI
import UIKit

/// The compact content and its fixed footer share one render and native sheet
/// transition. Only the content above the four tools needs measurement.
struct ReaderBottomPanel<Compact: View, Footer: View, Details: View, TaskContent: View>: View {
    @Binding var expanded: Bool
    @Binding var compactHeight: CGFloat
    let canExpand: Bool
    let listeningPage: ReaderListeningVisit?
    let standalonePlayback: Bool
    let isPlaybackActive: () -> Bool
    let currentListeningTransition: () -> ReaderListeningPanelTransition?
    let completeListeningStart: (UUID) -> Void
    let input: ReaderInputAdmission
    let dismissing: Bool
    let taskID: String?
    let scope: ReaderNativeToolScope
    let token: ReaderHostToken?
    let confirm: (ReaderHostToken) -> Void
    let showsFooterTools: Bool
    let footerHeight: CGFloat
    let startFooterHeight: CGFloat
    let closeTask: () -> Void
    @ViewBuilder let compact: (_ keepsStartControls: Bool) -> Compact
    @ViewBuilder let footer: (_ keepsStartControls: Bool) -> Footer
    @ViewBuilder let details:
        (
            _ readyForInput: Bool, _ voices: Bool, _ keepsStartControls: Bool,
            _ measureListening: @escaping (CGFloat) -> Void, _ voicePageVisible: @escaping (Bool) -> Void
        ) -> Details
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

    private var usesPlaybackGlass: Bool {
        if #available(iOS 26.0, *) {
            // Use the same native handoff that swaps the compact and expanded faces.
            let showsStart = listeningStart.map { $0 != revealedStart } ?? false
            return standalonePlayback && !showsStart && listeningDetailsVisible != true
        }
        return false
    }

    private var panelSurface: Color { usesPlaybackGlass ? .clear : Color(uiColor: theme.surface) }

    private var pinnedFooter: ReaderSheetConfiguration.Footer? {
        guard listeningPage == nil, compactVisible, showsFooterTools else { return nil }
        return .init(
            content: AnyView(footer(false).frame(maxWidth: .infinity, maxHeight: .infinity).background(panelSurface)),
            height: footerHeight, enabled: input.enabled && !dismissing)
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
        .overlay(
            ReaderSheetConfiguration(
                reference: nativeSheet, height: detentHeight, canExpand: canExpand,
                listeningPage: listeningPage, holdsVoiceHeight: nativeVoicePageVisible,
                listeningHeight: listeningHeight, currentListeningTransition: currentListeningTransition,
                listeningStartChanged: { id, ready, finished in
                    if ready { revealedStart = id }
                    if finished {
                        listeningDetailsVisible = false
                        completeListeningStart(id)
                    }
                },
                listeningVisibilityChanged: { visible in
                    listeningDetailsVisible = visible
                },
                dismissing: dismissing, expanded: wantsExpanded, taskID: taskID, footer: pinnedFooter,
                scope: scope, token: token, confirm: confirm
            ) { large in
                guard input.enabled else { return }
                if taskID != nil {
                    if !large { closeTask() }
                    return
                }
                if canExpand, expanded != large { expanded = large }
            }
        )
        .background { panelSurface.ignoresSafeArea() }
        .presentationBackground {
            if #available(iOS 26.0, *), usesPlaybackGlass {
                Color.clear.glassEffect(.regular, in: .rect).ignoresSafeArea()
            } else {
                Color(uiColor: theme.surface).ignoresSafeArea()
            }
        }
        .onPreferenceChange(ReaderPanelSize.self, perform: updateMeasurement)
        .onChange(of: wantsExpanded, initial: true) { _, expanded in setExpanded(expanded) }
        .onChange(of: showsAnnotations) { _, showing in if !showing { annotationHeight = nil } }
        .onChange(of: listeningPage == nil) { _, inactive in
            if inactive {
                listeningHeight = 0
                listeningDetailsVisible = nil
                retainedVoices = false
                nativeVoicePageVisible = false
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
        let detailsVisible =
            if stoppingListening { false } else if listeningStart != nil { showingStart && startingFromDetails }
            // At accessibility sizes, the preplay settings may already fill
            // the compact detent. An explicit navigation still opens details.
            else if wantsExpanded && !showsPlayback { true } else {
                listeningDetailsVisible ?? (geometry.size.height >= compactHeight + listeningHandoff)
            }
        let interactive = input.enabled && listeningTransition == nil
        let detailsInteractive = detailsVisible && wantsExpanded && interactive
        let compactInteractive = !detailsVisible && !wantsExpanded && interactive
        let showsStartControls = !showsPlayback || (showingStart && !startingFromDetails)
        let voices = listeningPage == .voices || (!wantsExpanded && retainedVoices && detailsVisible)
        return Color.clear
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay(alignment: .top) {
                details(
                    detailsInteractive, voices, showingStart && startingFromDetails,
                    { measured in
                        let height = ceil(measured)
                        if height > 0, abs(listeningHeight - height) > 1 { listeningHeight = height }
                    }, { nativeVoicePageVisible = $0 }
                )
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
                    let height =
                        showingStart
                        ? max(geometry.size.height, startSettingsHeight)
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
                            Color.clear.preference(
                                key: ReaderPanelSize.self,
                                value: .init(content: content.size.height, footer: footerHeight, playback: showsPlayback))
                        }
                    }
                }
        }
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if listeningPage != nil {
                // Both listening faces keep their existing native handoff.
                footer(keepsStartControls)
                    .frame(maxWidth: .infinity).frame(height: footerHeight)
                    .background(panelSurface)
            } else {
                // Reserve the height of the single footer anchored by UIKit.
                Color.clear.frame(height: footerHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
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
        } else {
            compactHeight = measurement.detent
        }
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

let listeningHandoff: CGFloat = 28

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
    var focusReady: Bool {
        if case .expanded = self { return true }
        return false
    }
    var retainsDetails: Bool {
        if case .compact = self { return false }
        return true
    }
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
