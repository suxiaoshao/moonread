import UIKit

/// Heights are resolved by the system for the current window and safe area.
@MainActor final class ReaderToolDetents {
    enum Mode: Equatable {
        case compact
        case expanded
        case browse(hasHistory: Bool)
        case task
        case resizableTask
        case annotation
        case listening(voices: Bool)
    }

    static let compact = UISheetPresentationController.Detent.Identifier("readerCompact")
    static let browseTools = UISheetPresentationController.Detent.Identifier("readerBrowseTools")
    static let annotation = UISheetPresentationController.Detent.Identifier("readerAnnotation")
    static let listening = UISheetPresentationController.Detent.Identifier("readerListeningSettings")

    var compactHeight: CGFloat = 220
    var browseToolsHeight: CGFloat = 220
    var annotationHeight: CGFloat?
    var listeningHeight: CGFloat = 0
    private(set) var maximumHeight: CGFloat?
    private(set) var mode: Mode?

    private lazy var compactDetent = UISheetPresentationController.Detent.custom(identifier: Self.compact) { [weak self] context in
        self?.maximumHeight = context.maximumDetentValue
        return min(self?.compactHeight ?? 220, context.maximumDetentValue)
    }
    private lazy var toolsDetent = UISheetPresentationController.Detent.custom(identifier: Self.browseTools) { [weak self] context in
        min(self?.browseToolsHeight ?? 220, context.maximumDetentValue)
    }
    private lazy var annotationDetent = UISheetPresentationController.Detent.custom(identifier: Self.annotation) { [weak self] context in
        min(self?.annotationHeight ?? self?.compactHeight ?? 220, context.maximumDetentValue * 0.82)
    }
    private lazy var listeningDetent = UISheetPresentationController.Detent.custom(identifier: Self.listening) { [weak self] context in
        guard let self else { return nil }
        maximumHeight = context.maximumDetentValue
        return min(max(compactHeight + 52, listeningHeight), context.maximumDetentValue)
    }

    func apply(
        _ mode: Mode, selection: UISheetPresentationController.Detent.Identifier?,
        to sheet: UISheetPresentationController
    ) {
        let modeChanged = self.mode != mode
        if modeChanged {
            self.mode = mode
            if mode != .annotation { annotationHeight = nil }
            sheet.detents =
                switch mode {
                case .compact: [compactDetent]
                case .expanded, .task: [compactDetent, .large()]
                case .browse(let hasHistory): hasHistory ? [compactDetent, toolsDetent, .large()] : [compactDetent, toolsDetent]
                case .resizableTask: [.medium(), .large()]
                case .annotation: [annotationDetent]
                case .listening(let voices): voices ? [compactDetent, .large()] : [compactDetent, listeningDetent]
                }
            sheet.largestUndimmedDetentIdentifier =
                switch mode {
                case .task, .resizableTask, .annotation: nil
                case .browse: Self.browseTools
                default: Self.compact
                }
        }
        if let selection, sheet.selectedDetentIdentifier != selection { sheet.selectedDetentIdentifier = selection }
    }

    func selection(
        for mode: Mode, expanded: Bool, showsBrowseTools: Bool
    ) -> UISheetPresentationController.Detent.Identifier? {
        switch mode {
        case .compact: Self.compact
        case .expanded: expanded ? .large : Self.compact
        case .browse: expanded ? .large : showsBrowseTools ? Self.browseTools : Self.compact
        case .task: .large
        case .resizableTask: self.mode != mode ? .medium : nil
        case .annotation: Self.annotation
        case .listening(let voices): expanded ? voices ? .large : Self.listening : Self.compact
        }
    }
}
