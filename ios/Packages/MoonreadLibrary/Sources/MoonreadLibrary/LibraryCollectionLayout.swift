import MoonreadDesign
import UIKit

@MainActor
enum LibraryCollectionLayout {
    static let headerKind = UICollectionView.elementKindSectionHeader

    static func section(
        for content: LibraryCollectionSection, layout: LibraryLayout, environment: NSCollectionLayoutEnvironment,
        canvas: UIColor, indexWidth: CGFloat, division: CGRect?,
        trailingSwipeActions: @escaping UICollectionLayoutListConfiguration.SwipeActionsConfigurationProvider
    ) -> NSCollectionLayoutSection {
        let section: NSCollectionLayoutSection
        switch content.content {
        case .rows:
            let height: NSCollectionLayoutDimension = .estimated(LayoutTokens.hit)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: height))
            section = NSCollectionLayoutSection(group: .vertical(layoutSize: item.layoutSize, subitems: [item]))
        case .files(_, let format) where format.usesGrid(layout):
            section = gridSection(environment, indexWidth: indexWidth, division: division)
            section.contentInsets.trailing = indexWidth
        case .files:
            return listSection(
                environment, canvas: canvas, hasHeader: content.header != nil,
                trailingSwipeActions: trailingSwipeActions)
        }
        if content.header != nil {
            section.boundarySupplementaryItems = [
                .init(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(32)),
                    elementKind: headerKind, alignment: .top)
            ]
        }
        return section
    }

    private static func listSection(
        _ environment: NSCollectionLayoutEnvironment, canvas: UIColor, hasHeader: Bool,
        trailingSwipeActions: @escaping UICollectionLayoutListConfiguration.SwipeActionsConfigurationProvider
    ) -> NSCollectionLayoutSection {
        var list = UICollectionLayoutListConfiguration(appearance: .plain)
        list.backgroundColor = canvas
        list.headerTopPadding = 0
        if hasHeader { list.headerMode = .supplementary }
        list.trailingSwipeActionsConfigurationProvider = trailingSwipeActions
        let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
        section.contentInsetsReference = .safeArea
        section.supplementaryContentInsetsReference = .safeArea
        for header in section.boundarySupplementaryItems { header.pinToVisibleBounds = false }
        return section
    }

    // One compositional group remains one row. Extra space belongs to the gap,
    // not to either cell, so selection, drag and the menu use the same frames.
    static func gridColumns(width: CGFloat, minimum: CGFloat, division: CGRect?) -> [CGRect] {
        let gap = LibraryCollectionSection.gridSpacing
        let row = CGRect(x: 0, y: 0, width: width, height: 1)
        var lanes = [row]
        if let division = division?.integral, division.minX < width, division.maxX > 0 {
            let leading = CGRect(x: 0, y: 0, width: max(0, division.minX), height: 1)
            let trailing = CGRect(x: division.maxX, y: 0, width: max(0, width - division.maxX), height: 1)
            lanes = [leading, trailing].filter { $0.width >= minimum }
            if lanes.isEmpty { lanes = [leading.width >= trailing.width ? leading : trailing] }
        }
        let counts = lanes.map { max(1, Int(($0.width + gap) / (minimum + gap))) }
        let tile =
            zip(lanes, counts).map { lane, count in
                max(1, (lane.width - CGFloat(count - 1) * gap) / CGFloat(count))
            }.min() ?? width
        // Use the smaller common width to keep cover and title baselines
        // aligned. Excess width stays next to the division.
        return zip(lanes, counts).flatMap { lane, count in
            let start = lane.minX == 0 ? 0 : lane.maxX - CGFloat(count) * (tile + gap) + gap
            return (0..<count).map {
                CGRect(x: start + CGFloat($0) * (tile + gap), y: 0, width: tile, height: 1)
            }
        }
    }

    private static func gridSection(_ environment: NSCollectionLayoutEnvironment, indexWidth: CGFloat, division: CGRect?)
        -> NSCollectionLayoutSection
    {
        let container = environment.container
        let width = max(1, container.effectiveContentSize.width - indexWidth)
        let minimum = UIFontMetrics(forTextStyle: .body).scaledValue(for: 96, compatibleWith: environment.traitCollection)
        let gap = LibraryCollectionSection.gridSpacing
        let columns = gridColumns(
            width: width, minimum: minimum, division: division?.offsetBy(dx: -container.effectiveContentInsets.leading, dy: 0))
        let estimate = (columns.map(\.width).max() ?? width) / 0.7 + LayoutTokens.hit
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(estimate))
        func item(_ width: CGFloat) -> NSCollectionLayoutItem {
            NSCollectionLayoutItem(
                layoutSize: .init(widthDimension: .absolute(width), heightDimension: .uniformAcrossSiblings(estimate: estimate)))
        }
        let group: NSCollectionLayoutGroup
        if division == nil {
            group = .horizontal(layoutSize: size, repeatingSubitem: item(columns[0].width), count: columns.count)
            group.interItemSpacing = .fixed(gap)
        } else {
            var previous: CGFloat = 0
            let items = columns.map { column in
                let cell = item(column.width)
                cell.edgeSpacing = .init(leading: .fixed(max(0, column.minX - previous)), top: nil, trailing: nil, bottom: nil)
                previous = column.maxX
                return cell
            }
            group = .horizontal(layoutSize: size, subitems: items)
        }
        let section = NSCollectionLayoutSection(group: group)
        // The footer already contributes part of the spacing below each row.
        section.interGroupSpacing = gap - LibraryCollectionSection.gridFooterSpacing
        return section
    }
}
