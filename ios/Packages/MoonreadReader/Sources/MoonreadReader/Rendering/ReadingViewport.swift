import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI
import UIKit

@MainActor
enum ReadingTextMetrics {
    static let compactHeaderHeight: CGFloat = 22
    // Pages stop above the home indicator; scrolling text extends behind its fade.
    static let insets = UIEdgeInsets(top: 16, left: 16, bottom: 4, right: 16)

    static func scrollFadeHeight(bottomSafeArea: CGFloat) -> CGFloat {
        bottomSafeArea > 0 ? bottomSafeArea : 24
    }

    static func contentSize(in size: CGSize, insets: UIEdgeInsets = ReadingTextMetrics.insets) -> CGSize {
        CGSize(
            width: max(1, size.width - insets.left - insets.right),
            height: max(1, size.height - insets.top - insets.bottom))
    }

    static func fadeOpacity(remaining: CGFloat, isEndOfBook: Bool, isPreparedTail: Bool = false, height: CGFloat = 24) -> Float {
        (isEndOfBook || isPreparedTail) ? Float(min(1, max(0, remaining) / max(1, height))) : 1
    }
}

struct SourceAnchor: Equatable, Sendable {
    let offset: UInt64
    init(_ offset: UInt64) { self.offset = offset }
}

enum ReadingSurface: Equatable, Sendable {
    case cover
    case body(SourceAnchor)
    var anchor: SourceAnchor? { if case .body(let anchor) = self { anchor } else { nil } }
}

enum ReadingTargetPlacement { case start, context, cover }

/// Transient display geometry, kept only for the current reader's return point.
/// Persistent locations remain Rust-owned UTF-8 offsets.
@MainActor
struct ReadingViewport {
    let offset: UInt64
    let lineY: CGFloat
    let size: CGSize
    let settings: ReaderSettings
    let typeSize: DynamicTypeSize
    let pages: [TextPage]
    var layoutVersion = ReadingTypography.layoutVersion
    var isCover = false
    var pageSize: CGSize? = nil
    var leafCount = 1
    var groupStart: UInt64? = nil
    // A reverse turn may stop just before an existing spread. This is
    // different from a partial tail waiting for more text.
    var unpairedBeforeSpread = false
}

@MainActor
struct ReadingNavigation {
    var placement: ReadingTargetPlacement = .start
    var bottomObstruction: CGFloat = 0
    var restoring: ReadingViewport?
    var accessibilityTarget: UInt64?
    func restoration(size: CGSize, settings: ReaderSettings?, typeSize: DynamicTypeSize, pageSize: CGSize? = nil, leafCount: Int = 1)
        -> ReadingViewport?
    {
        guard let settings, let saved = restoring else { return nil }
        var savedSettings = saved.settings
        savedSettings.pageTurnEffect = settings.pageTurnEffect
        guard saved.layoutVersion == ReadingTypography.layoutVersion, saved.size == size, savedSettings == settings,
            saved.typeSize == typeSize, saved.pageSize == pageSize, saved.leafCount == leafCount
        else { return nil }
        return saved
    }
    func pageIndex(in pages: [TextPage], anchor: UInt64) -> Int { pages.lastIndex { $0.start <= anchor } ?? 0 }
    func scrollTarget(lineY: CGFloat, textInset: CGFloat, target: CGRect, visible: CGRect, keepVisible: Bool) -> CGFloat? {
        if let restoring { return lineY + textInset - restoring.lineY }
        if placement == .context {
            if keepVisible && target.minY >= visible.minY + 8 && target.maxY <= visible.maxY - 8 { return nil }
            return target.minY - textInset - visible.height / 3
        }
        return lineY
    }
}

@MainActor
final class ReadingViewportAccess {
    weak var controller: ReadingController?
    private let captureOverride: (() -> ReadingViewport?)?
    private let rangeOverride: (() -> (UInt64, UInt64)?)?
    init(capture: (() -> ReadingViewport?)? = nil, range: (() -> (UInt64, UInt64)?)? = nil) {
        captureOverride = capture
        rangeOverride = range
    }
    func statisticsRange() -> (UInt64, UInt64)? { rangeOverride.map { $0() } ?? controller?.statisticsRange() }
    func capture() -> ReadingViewport? { captureOverride.map { $0() } ?? controller?.captureViewport() }
    func hasBlockingPresentation(allowingReaderAccessory: Bool, allowAccessoryTransitions: Bool = false) -> Bool {
        guard let controller else { return false }
        func modal(in container: UIViewController) -> UIViewController? {
            if let presented = container.presentedViewController { return presented }
            for child in container.children {
                if let presented = modal(in: child) { return presented }
            }
            return nil
        }
        // Only this reader's ancestors, never another scene or tab's content.
        var ancestor = controller.parent
        var presented = modal(in: controller)
        while let current = ancestor {
            if let modal = current.presentedViewController { presented = modal }
            ancestor = current.parent
        }
        guard let presented else { return false }
        guard allowingReaderAccessory else { return true }
        if !allowAccessoryTransitions, presented.isBeingPresented || presented.isBeingDismissed { return true }
        // SwiftUI identifies the current small accessory. Exempt only its own
        // layer; a task presented above it (even by a contained child) blocks.
        return modal(in: presented) != nil
    }

    func nativeListeningFacts(
        registry: ReaderNativeLayerRegistry, opening: UUID, requestingDock: Bool,
        searchVisit: UUID? = nil
    ) -> ReaderNativeListeningFacts {
        guard let controller else { return .clear }
        var checked = Set<ObjectIdentifier>()
        var facts = ReaderNativeListeningFacts.clear
        func inspect(_ owner: UIViewController, includeChildren: Bool) {
            if let presented = owner.presentedViewController, checked.insert(ObjectIdentifier(presented)).inserted {
                switch registry.origin(for: presented) {
                case .readerTool(let origin, _) where origin == opening: break
                case .selectionTask(let origin) where origin == opening: facts = .selection
                case .voiceTask(let origin) where origin == opening: facts = .voice
                case .external
                where searchVisit.map({ visit in
                    guard let search = presented as? UISearchController else { return false }
                    return registry.registerSearchInput(search, opening: opening, visit: visit)
                }) == true: break
                default:
                    ReaderSceneDiagnostics.record(
                        "native.unregistered", enabled: controller.launchEnvironment.readerEvents, opening: opening,
                        fields: [
                            "type": String(describing: type(of: presented)), "owner": String(describing: type(of: owner)),
                        ])
                    facts = .external
                }
                if facts == .external { return }
                inspect(presented, includeChildren: true)
            }
            if includeChildren {
                for child in owner.children where facts != .external {
                    inspect(child, includeChildren: true)
                }
            }
        }
        var ancestor: UIViewController? = controller
        while let current = ancestor, facts != .external {
            inspect(current, includeChildren: current === controller)
            ancestor = current.parent
        }
        return facts == .clear && requestingDock ? .mountingTool : facts
    }
}

@MainActor
/// Admission belongs to the application, independently of native viewport geometry.
struct ReadingFrontierAdmissions {
    private var accepted = Set<String>()
    mutating func reset() { accepted.removeAll() }
    mutating func request(_ direction: ReadingDirection, cursor: UInt64, keeping span: SourceSpan, admit: () -> Bool) {
        let key = "\(direction)-\(cursor)-\(span.startUtf8)-\(span.endUtf8)"
        guard !accepted.contains(key) else { return }
        if admit() { accepted.insert(key) }
    }
}

/// The lens is in reading-surface coordinates. Only the fading edge may
/// overlap it. Keep freshly opened lines below the translucent area.
struct ReadingScrollFade: Equatable {
    let height: CGFloat
    let lens: CGRect?
    var extendsIntoSafeArea = false
    var firstLineInset: CGFloat { extendsIntoSafeArea ? height : height + 4 }
    @MainActor var anchorInset: CGFloat {
        extendsIntoSafeArea ? height : max(0, firstLineInset - ReadingTextMetrics.insets.top)
    }

    // The ordinary phone fade occupies only the area above the first
    // readable line. Corner cameras use their own mask and placement.
    static func aboveText(safeTop: CGFloat) -> Self? {
        guard safeTop > 0 else { return nil }
        return Self(height: safeTop, lens: nil, extendsIntoSafeArea: true)
    }
}

/// One local rectangle policy for both capacity prediction and native text.
/// UIKit's reserved-region frame already contains its interactive margins.
enum ReadingContainerRegions {
    @available(iOS 27.1, *)
    @MainActor static func isExpandedPhone(_ window: UIWindow, wide: Bool) -> Bool {
        let traits = window.traitCollection
        // Split View can be compact on the inner display. The display is
        // still larger than the scene, unlike the cover screen.
        let split =
            window.windowScene.map { isSplitPhone(window: window.bounds.size, display: $0.screen.bounds.size) } == true
            && traits.verticalBarEdge != .unspecified
        return traits.userInterfaceIdiom == .phone && traits.verticalSizeClass == .regular && (wide || split)
    }

    static func isSplitPhone(window: CGSize, display: CGSize) -> Bool {
        max(window.width, window.height) < max(display.width, display.height)
            || min(window.width, window.height) < min(display.width, display.height)
    }

    // A vertical bar hosts back and details in two rows, below the status
    // corner on its side. Leave the rest of each text line visible.
    @MainActor static func navigationCorner(in canvas: CGRect, bar: CGRect, onLeft: Bool, occlusions: [CGRect]) -> CGRect {
        let status = occlusions.filter { isStatusCorner($0, in: canvas) && ($0.midX < canvas.midX) == onLeft }
        let width = max(bar.height + LayoutTokens.page, status.map(\.width).max() ?? 0)
        let start = max(bar.minY, status.map(\.maxY).max() ?? canvas.minY)
        return CGRect(
            x: onLeft ? canvas.minX : canvas.maxX - width, y: canvas.minY, width: width, height: start + 2 * bar.height - canvas.minY)
    }

    /// A horizontal fold creates a reading area above the control surface.
    /// A vertical fold instead keeps the active column for single-flow reading.
    static func preferred(
        _ regions: [CGRect], previous: CGRect?, horizontalDivision: CGRect?, minimumHeight: CGFloat
    ) -> CGRect? {
        let usable = regions.filter { $0.width >= 80 && $0.height >= minimumHeight }
        if let horizontalDivision, let upper = usable.first(where: { $0.maxY <= horizontalDivision.minY }) {
            return upper
        }
        if let previous, let same = usable.first(where: { $0.contains(CGPoint(x: previous.midX, y: previous.midY)) }) {
            return same
        }
        return usable.sorted {
            let a = $0.width * $0.height, b = $1.width * $1.height
            return a == b ? $0.minX < $1.minX : a > b
        }.first
    }

    // The transient system status cluster occupies a top corner on the
    // expanded display. Detached camera occlusions still constrain the text.
    static func isStatusCorner(_ frame: CGRect, in canvas: CGRect) -> Bool {
        let overlap = canvas.intersection(frame)
        return !overlap.isEmpty && overlap.minY == canvas.minY && overlap.maxY < canvas.midY
            && ((overlap.maxX == canvas.maxX && overlap.minX > canvas.midX)
                || (overlap.minX == canvas.minX && overlap.maxX < canvas.midX))
    }

    /// A top corner can share its row with the quiet header. Only the rows
    /// below it can use the full width. All rectangles use window coordinates.
    static func topCorner(
        in canvas: CGRect, safeArea: CGRect, occlusions: [CGRect], headerHeight: CGFloat, scrolling: Bool = false
    ) -> (header: CGRect, body: CGRect, fade: ReadingScrollFade?)? {
        let visible = occlusions.map { canvas.intersection($0) }.filter { !$0.isEmpty }
            .sorted { $0.width * $0.height < $1.width * $1.height }
        guard let inner = visible.first, let corner = visible.last,
            zip(visible, visible.dropFirst()).allSatisfy({ $1.contains($0) }),
            corner.maxY < canvas.midY, corner.minY <= safeArea.minY + headerHeight
        else { return nil }

        // Preserve any inset on the opposite side. A central cutout or a
        // full-height rail does not establish that either edge is available.
        let left: CGFloat
        let right: CGFloat
        if corner.minX > canvas.midX {
            left = safeArea.minX
            right = corner.maxX >= safeArea.maxX ? canvas.maxX : safeArea.maxX
        } else if corner.maxX < canvas.midX {
            left = corner.minX <= safeArea.minX ? canvas.minX : safeArea.minX
            right = safeArea.maxX
        } else {
            return nil
        }
        let headerLeft = corner.midX < canvas.midX ? max(safeArea.minX, corner.maxX) : left
        let headerRight = corner.midX < canvas.midX ? right : min(safeArea.maxX, corner.minX)
        let header = CGRect(
            x: headerLeft, y: max(canvas.minY, inner.midY - headerHeight / 2),
            width: headerRight - headerLeft, height: headerHeight)
        // Only a distinct camera inside the status region gives us a reliable
        // center for a radial fade. Keep clear of a lone reservation.
        let hasLens = scrolling && inner != corner && abs(inner.width - inner.height) < 1
        let clearance = hasLens ? header.maxY : inner.maxY + (scrolling ? 8 : 0)
        let top = max(header.maxY, safeArea.minY, clearance)
        guard header.width >= canvas.width / 2, top < safeArea.maxY else { return nil }
        let body = CGRect(x: left, y: top, width: right - left, height: safeArea.maxY - top)
        let fade =
            scrolling
            ? ReadingScrollFade(
                height: max(12, inner.maxY + 20 - top),
                lens: hasLens ? inner.offsetBy(dx: -left, dy: -top) : nil)
            : nil
        return (header, body, fade)
    }

    static func valid(_ surface: CGRect, inside canvas: CGRect, minimumHeight: CGFloat) -> Bool {
        [surface.minX, surface.minY, surface.width, surface.height].allSatisfy(\.isFinite)
            && surface.width >= 80 && surface.height >= minimumHeight && canvas.contains(surface)
    }
    static func available(_ surface: CGRect, blocked: [CGRect]) -> [CGRect] {
        blocked.reduce([surface]) { regions, frame in
            regions.flatMap { region -> [CGRect] in
                let overlap = region.intersection(frame)
                guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return [region] }
                if overlap.height >= overlap.width {
                    return [
                        CGRect(x: region.minX, y: region.minY, width: overlap.minX - region.minX, height: region.height),
                        CGRect(x: overlap.maxX, y: region.minY, width: region.maxX - overlap.maxX, height: region.height),
                    ].filter { $0.width > 0 }
                }
                return [
                    CGRect(x: region.minX, y: region.minY, width: region.width, height: overlap.minY - region.minY),
                    CGRect(x: region.minX, y: overlap.maxY, width: region.width, height: region.maxY - overlap.maxY),
                ].filter { $0.height > 0 }
            }
        }
    }
    static func permitsSpread(in size: CGSize) -> Bool { size.width > size.height }
}

/// Keep the system status row and the chapter row in the same scene geometry.
struct ReadingHeaderPlacement: Equatable {
    var frame: CGRect?
    var keepsStatusBar = false
}

/// Readiness of the local renderer, independent of tool presentation.
@MainActor @Observable final class ReadingLayoutStatus {
    private(set) var hasValidLayout = false
    func committed() { hasValidLayout = true }
}
