import UIKit

/// Heights are resolved by the system for the current window and safe area.
@MainActor final class ReaderToolDetents {
    enum Mode: Equatable {
        case compact
        case expanded
        case browse(hasHistory: Bool)
        case search
        case task
        case resizableTask
        case annotation
        case listening(voices: Bool, hasTools: Bool)

        var hasToolsTier: Bool {
            switch self {
            case .browse, .search, .listening(_, true): true
            default: false
            }
        }

        var isVoices: Bool {
            if case .listening(true, _) = self { return true }
            return false
        }
    }

    static let compact = UISheetPresentationController.Detent.Identifier("readerCompact")
    static let tools = UISheetPresentationController.Detent.Identifier("readerAccessoryTools")
    static let annotation = UISheetPresentationController.Detent.Identifier("readerAnnotation")
    static let listening = UISheetPresentationController.Detent.Identifier("readerListeningSettings")

    var compactHeight: CGFloat = 220
    var toolsHeight: CGFloat = 220
    var annotationHeight: CGFloat?
    var listeningHeight: CGFloat = 0
    private(set) var maximumHeight: CGFloat?
    private(set) var mode: Mode?

    private lazy var compactDetent = UISheetPresentationController.Detent.custom(identifier: Self.compact) { [weak self] context in
        self?.maximumHeight = context.maximumDetentValue
        return min(self?.compactHeight ?? 220, context.maximumDetentValue)
    }
    private lazy var toolsDetent = UISheetPresentationController.Detent.custom(identifier: Self.tools) { [weak self] context in
        min(self?.toolsHeight ?? 220, context.maximumDetentValue)
    }
    private lazy var annotationDetent = UISheetPresentationController.Detent.custom(identifier: Self.annotation) { [weak self] context in
        min(self?.annotationHeight ?? self?.compactHeight ?? 220, context.maximumDetentValue * 0.82)
    }
    private lazy var listeningDetent = UISheetPresentationController.Detent.custom(identifier: Self.listening) { [weak self] context in
        guard let self else { return nil }
        maximumHeight = context.maximumDetentValue
        let lower = mode?.hasToolsTier == true ? toolsHeight : compactHeight
        return min(max(lower + 52, listeningHeight), context.maximumDetentValue)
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
                case .search: [compactDetent, toolsDetent, .large()]
                case .resizableTask: [.medium(), .large()]
                case .annotation: [annotationDetent]
                case .listening(true, true): [compactDetent, toolsDetent, .large()]
                case .listening(false, true): [compactDetent, toolsDetent, listeningDetent]
                case .listening(true, false): [compactDetent, .large()]
                case .listening(false, false): [compactDetent, listeningDetent]
                }
            sheet.largestUndimmedDetentIdentifier =
                switch mode {
                case .task, .resizableTask, .annotation: nil
                case _ where mode.hasToolsTier: Self.tools
                default: Self.compact
                }
        }
        if let selection, sheet.selectedDetentIdentifier != selection { sheet.selectedDetentIdentifier = selection }
    }

    func selection(
        for mode: Mode, expanded: Bool, showsTools: Bool
    ) -> UISheetPresentationController.Detent.Identifier? {
        switch mode {
        case .compact: Self.compact
        case .expanded: expanded ? .large : Self.compact
        case .browse, .search: expanded ? .large : showsTools ? Self.tools : Self.compact
        case .task: .large
        case .resizableTask: self.mode != mode ? (expanded ? .large : .medium) : nil
        case .annotation: Self.annotation
        case .listening(let voices, let hasTools):
            expanded ? voices ? .large : Self.listening : showsTools && hasTools ? Self.tools : Self.compact
        }
    }
}
