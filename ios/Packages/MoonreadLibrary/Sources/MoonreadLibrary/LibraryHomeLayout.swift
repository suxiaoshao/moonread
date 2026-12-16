import MoonreadDesign
import SwiftUI

/// The same metric drives the real cover and the space required for two covers.
public enum LibraryHomeMetrics {
    public static let recentCoverWidth: CGFloat = 96
}

public struct LibraryHomeLayout<SectionContent: View>: View {
    let enabledSections: [LibraryHomeSection]
    let showsSection: (LibraryHomeSection) -> Bool
    let hasCurrent: Bool
    let gridBooks: Int
    let editHome: () -> Void
    let refresh: () async -> Void
    let section: (LibraryHomeSection) -> SectionContent
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var cover = LibraryHomeMetrics.recentCoverWidth
    @ScaledMetric(relativeTo: .body) private var bodyUnit: CGFloat = 17
    @State private var topSection: LibraryHomeSection?

    public init(
        enabledSections: [LibraryHomeSection], showsSection: @escaping (LibraryHomeSection) -> Bool,
        hasCurrent: Bool = true, gridBooks: Int = 0,
        editHome: @escaping () -> Void, refresh: @escaping () async -> Void,
        @ViewBuilder section: @escaping (LibraryHomeSection) -> SectionContent
    ) {
        self.enabledSections = enabledSections
        self.showsSection = showsSection
        self.hasCurrent = hasCurrent
        self.gridBooks = gridBooks
        self.editHome = editHome
        self.refresh = refresh
        self.section = section
    }

    public var body: some View {
        GeometryReader { geometry in
            let space = LibraryHomeSpace(geometry)
            let items = enabledSections.filter(showsSection)
            let single = space.single(limit: 6 * cover + 5 * LayoutTokens.content)
            ScrollView {
                if items.isEmpty {
                    ContentUnavailableView {
                        Label(
                            enabledSections.isEmpty ? "首页区块已全部隐藏" : "暂无可显示的区块",
                            systemImage: "rectangle.3.group")
                    } actions: {
                        Button("编辑首页", systemImage: "pencil", action: editHome).buttonStyle(.bordered)
                    }
                    .frame(width: single.width).frame(minHeight: geometry.size.height)
                    .padding(.leading, single.minX).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LibraryHomeRows(
                        space: space, items: items, single: single,
                        banner: hasCurrent && enabledSections.first == .resume, grid: gridBooks > 0,
                        accessibility: typeSize.isAccessibilitySize
                    ) {
                        ForEach(items) { item in
                            section(item).frame(maxWidth: .infinity, alignment: .topLeading)
                                .layoutValue(key: HomeMinimumWidth.self, value: minimumWidth(for: item))
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.top, LayoutTokens.page).padding(.bottom)
                }
            }
            .scrollPosition(id: $topSection, anchor: .top)
            .refreshable { await refresh() }
        }.themedPage()
    }

    // Budget for a readable string, not the ideal width of a particular book title.
    private func minimumWidth(for item: LibraryHomeSection) -> CGFloat {
        switch item {
        case .resume: 60 + 4 * LayoutTokens.content + 16 + 7 * bodyUnit
        case .shelves, .saved: 2 * LayoutTokens.content + LayoutTokens.hit + 2 * LayoutTokens.compact + 9 * bodyUnit
        case .recent where gridBooks > 0: max(10 * bodyUnit, gridBooks > 1 ? 2 * cover + LayoutTokens.content : cover)
        case .recent: LayoutTokens.hit + 3 * LayoutTokens.content + 9 * bodyUnit
        }
    }
}

private struct HomeMinimumWidth: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// Coordinates are local to the safe area offered to the home scroll view.
struct LibraryHomeSpace {
    let width: CGFloat
    private let regions: [CGRect]

    init(_ geometry: GeometryProxy) {
        var obstacles: [CGRect] = []
        if #available(iOS 27.1, *) {
            for kind in [ReservedRegion.Kind.division, .occlusion] {
                for region in geometry.reservedRegions(kind: kind) where region.isActive {
                    // Horizontal folds follow the natural scroll direction.
                    if kind == .division && region.frame.width >= region.frame.height { continue }
                    obstacles.append(region.frame)
                }
            }
        }
        self.init(size: geometry.size, obstacles: obstacles)
    }

    init(size: CGSize, obstacles: [CGRect]) {
        width = size.width
        let bounds = CGRect(origin: .zero, size: size)
        var free = [bounds]
        for obstacle in obstacles {
            let cut = bounds.intersection(obstacle)
            guard !cut.isEmpty else { continue }
            free = free.flatMap { region -> [CGRect] in
                guard region.intersects(cut) else { return [region] }
                return [
                    CGRect(x: region.minX, y: 0, width: cut.minX - region.minX, height: size.height),
                    CGRect(x: cut.maxX, y: 0, width: region.maxX - cut.maxX, height: size.height),
                ].filter { $0.size.width > 0 }
            }
        }
        regions = free.isEmpty ? [bounds] : free
    }

    private func lane(_ region: CGRect, limit: CGFloat) -> CGRect {
        let leading = region.minX == 0 ? LayoutTokens.page : 0
        let trailing = region.maxX == width ? LayoutTokens.page : 0
        let available = max(0, region.width - leading - trailing)
        let span = min(limit, available)
        return CGRect(x: region.minX + leading + (available - span) / 2, y: 0, width: span, height: 0)
    }

    func single(limit: CGFloat) -> CGRect {
        lane(regions.max { $0.width < $1.width } ?? .zero, limit: min(1000, limit))
    }

    func frames(
        items: [LibraryHomeSection], single: CGRect, banner: Bool, grid: Bool, accessibility: Bool,
        minimum: (Int) -> CGFloat, height: (Int, CGFloat) -> CGFloat
    ) -> [CGRect] {
        let split = regions.count > 1
        let full = self.single(limit: 1000)
        let first = banner && !split && items.first == .resume ? 1 : 0
        let half = max(0, (full.width - LayoutTokens.section) / 2)
        let columns =
            split
            ? regions.map { lane($0, limit: 1000) }
            : [
                CGRect(x: full.minX, y: 0, width: half, height: 0),
                CGRect(x: full.maxX - half, y: 0, width: half, height: 0),
            ]
        func laneForItem(_ index: Int) -> CGRect {
            if index < first { return full }
            let column = (index - first) % 2
            if !split, grid, column == 0, index == items.count - 1, items[index] == .recent { return full }
            return columns[column]
        }
        let paired =
            !accessibility && columns.count == 2 && items.count - first >= 2
            && (first..<items.count).allSatisfy { minimum($0) <= laneForItem($0).width }
        var result: [CGRect] = []
        var nextY: CGFloat = 0
        for index in items.indices {
            var frame = paired ? laneForItem(index) : single
            let second = paired && index >= first && (index - first) % 2 == 1
            frame.origin.y = second ? result[index - 1].minY : nextY
            frame.size.height = height(index, frame.width)
            result.append(frame)
            nextY = max(nextY, frame.maxY + LayoutTokens.section)
        }
        return result
    }
}

private struct LibraryHomeRows: Layout {
    let space: LibraryHomeSpace
    let items: [LibraryHomeSection]
    let single: CGRect
    let banner: Bool
    let grid: Bool
    let accessibility: Bool

    private func frames(_ subviews: Subviews) -> [CGRect] {
        guard subviews.count == items.count else { return [] }
        return space.frames(
            items: items, single: single, banner: banner, grid: grid, accessibility: accessibility,
            minimum: { subviews[$0][HomeMinimumWidth.self] },
            height: { subviews[$0].sizeThatFits(.init(width: $1, height: nil)).height })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: space.width, height: frames(subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in frames(subviews).enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: .init(frame.size))
        }
    }
}
