import MoonreadCoreBindings
import UIKit

/// A single window supplies the group and fallback values to the reader, settings and preview.
public struct ReadingPageMargins: Equatable, Sendable {
    enum Group: Sendable { case portrait, landscape, large }

    let group: Group
    public private(set) var withInfo: Double
    public private(set) var withoutInfo: Double
    public private(set) var bottom: Double
    public static let unobstructed = Self(group: .portrait, top: 0, bottom: 0)

    /// For a settled window a temporary island expansion must not shift the recommendation.
    public static func stableTop(_ previous: CGFloat, sampling current: CGFloat) -> CGFloat {
        guard previous > 0, current > 0 else { return max(previous, current) }
        return min(previous, current)
    }

    init(group: Group, top: CGFloat, bottom: CGFloat, cover: Bool = false) {
        self.group = group
        switch group {
        case .portrait:
            withInfo = cover ? 16 : 12
            withoutInfo = cover ? 74 : top > 0 ? min(96, (top / 2).rounded(.up) * 2) : 12
            self.bottom = bottom > 0 ? 20 : 12
        case .landscape:
            withInfo = 8
            withoutInfo = 8
            self.bottom = 16
        case .large:
            withInfo = 12
            withoutInfo = 16
            self.bottom = bottom > 0 ? 20 : 12
        }
    }

    @MainActor public init(window: UIWindow, stableInsets: UIEdgeInsets? = nil) {
        let bounds = window.bounds
        let traits = window.traitCollection
        let area = stableInsets ?? window.safeAreaInsets
        let isPad = traits.userInterfaceIdiom == .pad
        var large = isPad
        var upper = false
        var corner: (header: CGRect, body: CGRect, fade: ReadingScrollFade?)?
        if #available(iOS 27.1, *), traits.userInterfaceIdiom == .phone {
            // An inactive fold still identifies the inner display. Split windows can
            // be compact even when the fold is outside this scene.
            let divisions = window.reservedRegions(kind: .division, options: .includeInactive)
            let split =
                window.windowScene.map { ReadingContainerRegions.isSplitPhone(window: bounds.size, display: $0.screen.bounds.size) } == true
            large =
                !divisions.isEmpty || split || ReadingContainerRegions.isExpandedPhone(window, wide: traits.horizontalSizeClass == .regular)
            upper = divisions.contains { $0.isActive && $0.frame.width > $0.frame.height }
            if !large, bounds.height > bounds.width {
                corner = ReadingContainerRegions.topCorner(
                    in: bounds, safeArea: bounds.inset(by: area),
                    occlusions: window.reservedRegions(kind: .occlusion).map(\.frame),
                    headerHeight: ReadingTextMetrics.compactHeaderHeight)
            }
        }
        let group: Group = large ? .large : bounds.width > bounds.height ? .landscape : .portrait
        let statusHeight = window.windowScene?.statusBarManager?.statusBarFrame.height ?? 0
        let statusOnly = area.bottom == 0 && area.top <= statusHeight
        self.init(group: group, top: statusOnly ? 0 : area.top, bottom: upper ? 0 : area.bottom, cover: corner != nil)
    }

    private var key: WritableKeyPath<ReaderSettings, PageMarginOverrides?> {
        switch group {
        case .portrait: \.portraitMargins
        case .landscape: \.landscapeMargins
        case .large: \.largeMargins
        }
    }

    public func resolving(_ settings: ReaderSettings) -> Self {
        let edits = settings[keyPath: key]
        var result = self
        if let value = edits?.withInfo { result.withInfo = value }
        if let value = edits?.withoutInfo { result.withoutInfo = value }
        if let value = edits?.bottom { result.bottom = value }
        return result
    }

    public func editing(_ settings: ReaderSettings, _ field: WritableKeyPath<PageMarginOverrides, Double?>, to value: Double)
        -> ReaderSettings
    {
        var next = settings
        let defaults = PageMarginOverrides(withInfo: withInfo, withoutInfo: withoutInfo, bottom: bottom)
        let empty = PageMarginOverrides(withInfo: nil, withoutInfo: nil, bottom: nil)
        var edits = next[keyPath: key] ?? empty
        edits[keyPath: field] = value == defaults[keyPath: field] ? nil : value
        next[keyPath: key] = edits == empty ? nil : edits
        return next
    }

    public func resetting(_ settings: ReaderSettings) -> ReaderSettings {
        var next = settings
        next[keyPath: key] = nil
        return next
    }
}
