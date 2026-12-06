import MoonreadDesign
import UIKit

@MainActor
enum LibraryCollectionLayout {
    static let headerKind = UICollectionView.elementKindSectionHeader

    static func section(
        for content: LibraryCollectionSection, layout: LibraryLayout, environment: NSCollectionLayoutEnvironment,
        canvas: UIColor, indexWidth: CGFloat,
        trailingSwipeActions: @escaping UICollectionLayoutListConfiguration.SwipeActionsConfigurationProvider
    ) -> NSCollectionLayoutSection {
        let section: NSCollectionLayoutSection
        switch content.content {
        case .rows:
            let height: NSCollectionLayoutDimension = .estimated(LayoutTokens.hit)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: height))
            section = NSCollectionLayoutSection(group: .vertical(layoutSize: item.layoutSize, subitems: [item]))
        case .files(_, let format) where format.usesGrid(layout):
            section = gridSection(environment, indexWidth: indexWidth)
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

    private static func gridSection(_ environment: NSCollectionLayoutEnvironment, indexWidth: CGFloat) -> NSCollectionLayoutSection {
        let width = max(1, environment.container.effectiveContentSize.width - indexWidth)
        let minimum = UIFontMetrics(forTextStyle: .body).scaledValue(for: 96, compatibleWith: environment.traitCollection)
        let gap = LibraryCollectionSection.gridSpacing
        let columns = max(1, Int((width + gap) / (minimum + gap)))
        let tileWidth = (width - CGFloat(columns - 1) * gap) / CGFloat(columns)
        let estimate = tileWidth / 0.7 + LayoutTokens.hit
        let item = NSCollectionLayoutItem(
            layoutSize: .init(
                widthDimension: .absolute(tileWidth), heightDimension: .uniformAcrossSiblings(estimate: estimate)
            ))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(estimate)),
            repeatingSubitem: item, count: columns
        )
        group.interItemSpacing = .fixed(gap)
        let section = NSCollectionLayoutSection(group: group)
        // The footer already contributes part of the spacing below each row.
        section.interGroupSpacing = gap - LibraryCollectionSection.gridFooterSpacing
        return section
    }
}
