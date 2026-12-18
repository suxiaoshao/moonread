import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI
import UIKit

struct ReadingContentGeometry: Equatable {
    let size: CGSize
}

struct ReadingView: UIViewControllerRepresentable {
    var fontRevision = ReadingTypography.layoutVersion
    @Environment(\.launchEnvironment) private var launchEnvironment
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    let window: ReadingWindow
    let settings: ReaderSettings
    let anchor: UInt64
    var openingID: UUID? = nil
    var requestWindow: (ReadingDirection, SourceSpan) -> Bool = { _, _ in false }
    let dark: Bool
    let dynamicTypeSize: DynamicTypeSize
    var navigationRevision: Int = 0
    var navigation: ReadingNavigation?
    var automaticTouchBegan: () -> Bool = { false }
    var automaticBodyTap: (Bool) -> Bool = { _ in false }
    var showAutomaticControls: () -> Void = {}
    var endAutomaticReading: () -> Void = {}
    var didSelectText: () -> Void = {}
    var annotationWitness: String?
    var readingSelectionChanged: (Bool) -> Void = { _ in }
    var listening: ListeningSession?
    var listeningUIActive = true
    var autoReading: ReaderAutoReading?
    var viewportAccess: ReadingViewportAccess?
    var annotations: [ReaderMark] = []
    var bookmarkPositions: [UInt64] = []
    var rotorStops = ReaderRotorStops()
    var navigateFromRotor: (UInt64) -> Bool = { _ in false }
    var keyboardNavigationEnabled = false
    var openKeyboardTool: (ReaderKeyboardTool) -> Void = { _ in }
    var focusRange: TextRange?
    var selectionStart: UInt64?
    var selection: (UInt64, UInt64, ReaderSelectionAction) -> Void = { _, _, _ in }
    var annotationsTapped: ([String]) -> Void = { _ in }
    var allowsBackGesture = false
    var prepareInteractivePop: () -> Void = {}
    var endUnstartedInteractivePop: () -> Void = {}
    var allowsSelection = true
    var allowsChapterEditing = true
    var coverTitle: String? = nil
    var coverInformation: ReaderCoverInformation? = nil
    var renderCover: ReaderCoverRenderer? = nil
    var showBookDetails: () -> Void = {}
    var showingCover = false
    var coverChanged: (Bool) -> Void = { _ in }
    var brightnessChanged: (Double) -> Void = { _ in }
    var orientationFailed: () -> Void = {}
    var bodyDisplayed: () -> Void = {}
    var statisticsInteraction: () -> Void = {}
    var statisticsPresentationChanged: () -> Void = {}
    var annotationChooserChanged: (Bool) -> Void = { _ in }
    var edgeChanged: (Bool) -> Void = { _ in }
    let compactHeaderHeight: CGFloat
    var guideHeight: CGFloat = 0
    var contentGeometry: ReadingContentGeometry? = nil
    var layoutStatus: ReadingLayoutStatus? = nil
    var headerPositionChanged: (ReadingHeaderPlacement) -> Void = { _ in }
    let controlsVisible: Bool
    let toggleControls: () -> Void
    let readingBegan: () -> Void
    let positionChanged: (UInt64, Bool) -> Void

    func makeUIViewController(context: Context) -> ReadingController {
        let controller = ReadingController()
        controller.launchEnvironment = launchEnvironment
        viewportAccess?.controller = controller
        return controller
    }
    func updateUIViewController(_ controller: ReadingController, context: Context) {
        controller.automaticTouchBegan = automaticTouchBegan
        controller.automaticBodyTap = automaticBodyTap
        controller.showAutomaticControls = showAutomaticControls
        controller.endAutomaticReading = endAutomaticReading
        controller.readingSelectionChanged = readingSelectionChanged
        controller.didSelectText = didSelectText
        controller.annotationWitness = annotationWitness
        controller.renderCover = renderCover
        controller.autoReading = autoReading
        controller.deviceControls.willSuspend = { [weak autoReading] in autoReading?.pause() }
        controller.headerPositionChanged = headerPositionChanged
        controller.contentGeometry = contentGeometry
        controller.layoutStatus = layoutStatus
        controller.guideHeight = guideHeight
        controller.requestWindow = requestWindow
        controller.voiceOverEnabled = voiceOverEnabled
        controller.navigateFromRotor = navigateFromRotor
        controller.updateAccessibilityRotors(rotorStops)
        controller.openKeyboardTool = openKeyboardTool
        controller.updateKeyboardNavigation(keyboardNavigationEnabled)
        controller.openingID = openingID
        controller.allowsBackGesture = allowsBackGesture
        controller.backNavigation.prepareInteractivePop = prepareInteractivePop
        controller.backNavigation.endUnstartedInteractivePop = endUnstartedInteractivePop
        controller.allowsSelection = allowsSelection
        controller.allowsChapterEditing = allowsChapterEditing
        controller.deviceControls.brightnessChanged = brightnessChanged
        controller.deviceControls.orientationFailed = orientationFailed
        controller.deviceControls.update(settings)
        controller.annotationsTapped = annotationsTapped
        controller.annotationChooserChanged = annotationChooserChanged
        controller.bodyDisplayed = bodyDisplayed
        controller.statisticsInteraction = statisticsInteraction
        controller.statisticsPresentationChanged = statisticsPresentationChanged
        controller.configure(
            window: window, settings: settings, anchor: anchor,
            dark: dark, typeSize: dynamicTypeSize, theme: theme, reduceMotion: reduceMotion,
            navigationRevision: navigationRevision, navigation: navigation, annotations: annotations,
            bookmarkPositions: bookmarkPositions, focusRange: focusRange,
            selectionStart: selectionStart, selection: selection, edgeChanged: edgeChanged,
            coverTitle: coverTitle, coverInformation: coverInformation, showBookDetails: showBookDetails,
            showingCover: showingCover, coverChanged: coverChanged,
            compactHeaderHeight: compactHeaderHeight,
            controlsVisible: controlsVisible, toggleControls: toggleControls,
            readingBegan: readingBegan, changed: positionChanged)
        controller.updateListening(
            cursor: listeningUIActive && listening?.running == true ? listening?.cursor : nil,
            following: listeningUIActive && listening?.following == .following)
        controller.updateAutomaticReadingEdge()
    }
}
