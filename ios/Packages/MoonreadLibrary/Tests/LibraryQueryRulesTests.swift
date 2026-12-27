import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadSearchText
import XCTest

@testable import MoonreadData
@testable import MoonreadLibrary

final class LibraryHomeLayoutTests: XCTestCase {
    @MainActor func testGridSplitsOnlyAtTheActiveLocalDivision() {
        let columns = LibraryCollectionLayout.gridColumns(width:minimum:division:)
        let fold = CGRect(x: 435.5, y: 0, width: 40, height: 1)
        let frames = columns(826, 96, fold)
        XCTAssertEqual(frames.count, 7)
        XCTAssertLessThanOrEqual(frames[3].maxX, fold.minX)
        XCTAssertGreaterThanOrEqual(frames[4].minX, fold.maxX)
        XCTAssertEqual(frames[3].width, frames[4].width)
        XCTAssertEqual(frames.last?.maxX, 826)
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX < $1.minX })
        XCTAssertTrue(frames.allSatisfy { !$0.intersects(fold) })
        XCTAssertEqual(columns(826, 96, nil).count, 7)
        XCTAssertEqual(columns(826, 96, CGRect(x: 900, y: 0, width: 10, height: 1)), columns(826, 96, nil))
        XCTAssertEqual(columns(260, 125, CGRect(x: 90, y: 0, width: 40, height: 1)).first?.minX, 130)
        XCTAssertEqual(columns(510, 96, CGRect(x: 235, y: 0, width: 40, height: 1)).count, 4)
    }

    private func frames(
        _ items: [LibraryHomeSection], width: CGFloat = 900, obstacles: [CGRect] = [],
        banner: Bool = false, grid: Bool = true, accessibility: Bool = false,
        minimum: [CGFloat] = []
    ) -> [CGRect] {
        let space = LibraryHomeSpace(size: CGSize(width: width, height: 720), obstacles: obstacles)
        return space.frames(
            items: items, single: space.single(limit: 656), banner: banner, grid: grid,
            accessibility: accessibility, minimum: { minimum.isEmpty ? 240 : minimum[$0] },
            height: { index, _ in [310, 140, 230, 110][index] })
    }

    func testCustomOrderPairsNeighboursAndClearsTheTallerCard() {
        let items: [LibraryHomeSection] = [.shelves, .recent, .resume, .saved]
        let cards = frames(items, width: 650)
        XCTAssertEqual(cards[0].minY, cards[1].minY)
        XCTAssertGreaterThan(cards[1].minX, cards[0].maxX)
        XCTAssertEqual(cards[2].minY, cards[3].minY)
        XCTAssertEqual(cards[2].minY, cards[0].maxY + 24)
        XCTAssertEqual(cards[0].minX, cards[2].minX)
        let missing = frames([.shelves, .resume, .saved])
        XCTAssertEqual(missing[0].minY, missing[1].minY)
        XCTAssertEqual(missing[2].width, missing[0].width)
    }

    func testBannerAndUnpairedRecentGridUseFullRowOnlyWithoutFold() {
        let items: [LibraryHomeSection] = [.resume, .shelves, .saved, .recent]
        let cards = frames(items, banner: true)
        XCTAssertEqual(cards[0].width, 860)
        XCTAssertEqual(cards[1].minY, cards[2].minY)
        XCTAssertGreaterThan(cards[3].minY, cards[2].maxY)
        XCTAssertEqual(cards[3].width, cards[0].width)
        XCTAssertEqual(frames(items, banner: true, grid: false)[3].width, cards[1].width)
        let fold = CGRect(x: 470, y: 0, width: 22, height: 720)
        let split = frames(items, obstacles: [fold], banner: true)
        XCTAssertEqual(split[0].minY, split[1].minY)
        XCTAssertEqual(split[0].maxX, fold.minX)
        XCTAssertEqual(split[1].minX, fold.maxX)
        XCTAssertEqual(split[3].width, split[1].width)
        XCTAssertFalse(split.contains { $0.intersects(fold) })
    }

    func testInsufficientColumnAndLargeTypeUseOneUnobstructedLane() {
        let items: [LibraryHomeSection] = [.shelves, .recent]
        for cards in [
            frames(items, width: 382), frames(items, accessibility: true),
            frames(items, minimum: [200, 450]),
            frames(items, obstacles: [CGRect(x: 206, y: 0, width: 20, height: 720)]),
        ] {
            XCTAssertEqual(cards[0].minX, cards[1].minX)
            XCTAssertGreaterThan(cards[1].minY, cards[0].maxY)
        }
        let edge = frames(items, obstacles: [CGRect(x: 0, y: 0, width: 84, height: 80)])
        XCTAssertGreaterThanOrEqual(edge[0].minX, 84)
        XCTAssertLessThanOrEqual(edge[1].maxX, 880)
        XCTAssertTrue(frames([]).isEmpty)
    }
}

final class LibraryQueryRulesTests: XCTestCase {
    func testReplacingBookMetadataInvalidatesNarrowCardPresentation() throws {
        var entry = candidate("fixture.txt", ordinal: 0).entry
        var row = try XCTUnwrap(entry.bookRow)
        row.cardMetadata = .init(author: "Stale card", cover: nil)
        entry.item = .book(row: row)
        let actual = BookMetadata(
            sha: String(repeating: "a", count: 64), author: "New full value", synopsis: "", tags: [], cover: nil, status: .unread)
        XCTAssertEqual(entry.withMetadata(actual).displayMetadata?.author, actual.author)
        XCTAssertNil(entry.withMetadata(nil).displayMetadata)
    }

    func testBookMatchingProfilesKeepTheirExistingContracts() {
        let metadata = BookMetadata(
            sha: String(repeating: "a", count: 64), author: "林澄", synopsis: "月港漫游", tags: ["武侠", "原创"], cover: nil, status: .paused)
        let rows = [
            candidate("星河书简.txt", ordinal: 3), candidate("星河外传.txt", ordinal: 4),
            candidate("书简星河.txt", ordinal: 0), candidate("雨巷.txt", ordinal: 5, metadata: metadata),
            candidate("txt说明.txt", ordinal: 1), candidate("星河", ordinal: 2, folder: true),
        ]
        func names(_ spec: LibraryQueryRules.SearchSpec) -> [String] { LibraryQueryRules.filterAndRank(rows, spec: spec).map(\.name) }
        XCTAssertEqual(names(.init(profile: .library, query: " 星河 ")), ["星河书简.txt", "星河外传.txt", "书简星河.txt", "星河"])
        XCTAssertEqual(names(.init(profile: .library, query: "txt")), ["txt说明.txt"])
        XCTAssertEqual(names(.init(profile: .library, query: "林")), ["雨巷.txt"])
        XCTAssertEqual(names(.init(profile: .library, author: "林澄")), ["雨巷.txt"])
        XCTAssertTrue(names(.init(profile: .library, author: "林")).isEmpty)
        XCTAssertTrue(names(.init(profile: .library, query: "  ")).isEmpty)
        XCTAssertEqual(names(.init(profile: .library, tags: ["武侠"])), ["雨巷.txt"])
        XCTAssertTrue(names(.init(profile: .library, query: "星", author: "林澄")).isEmpty)
        XCTAssertEqual(names(.init(profile: .ai, query: "月港", author: "林", tags: ["原创", "武侠"], status: "paused")), ["雨巷.txt"])
        XCTAssertTrue(names(.init(profile: .ai, query: " 月港 ")).isEmpty)
        XCTAssertTrue(names(.init(profile: .ai, tags: ["不存在"])).isEmpty)
        XCTAssertTrue(names(.init(profile: .ai, status: "finished")).isEmpty)
        XCTAssertEqual(names(.init(profile: .ai)).count, 5, "AI empty query includes all books but no folders")
        XCTAssertEqual(names(.init(profile: .ai, nameOrder: true)), ["txt说明.txt", "书简星河.txt", "星河书简.txt", "星河外传.txt", "雨巷.txt"])
        let unicode = [candidate("café.txt", ordinal: 0), candidate("cafe\u{301}.txt", ordinal: 1), candidate("星.txt", ordinal: 2)]
        XCTAssertEqual(
            LibraryQueryRules.filterAndRank(unicode, spec: .init(profile: .library, query: "cafe\u{301}")).map(\.id), ["cafe\u{301}.txt"])
        XCTAssertTrue(LibraryQueryRules.filterAndRank(unicode, spec: .init(profile: .library, query: "\u{200b}星")).isEmpty)
        XCTAssertEqual(LibraryQueryRules.filterSuggestions(["月港", "星灯"], query: "月"), ["月港"])
        XCTAssertTrue(LibraryQueryRules.selectionMatches("Moonread", query: "moon"))
    }

    func testLibraryPinyinSearchSharesSystemSpellingAndKeepsQueryBoundaries() {
        let author = BookMetadata(
            sha: String(repeating: "a", count: 64), author: "林清", synopsis: "", tags: ["原创"], cover: nil, status: .reading)
        let incidental = BookMetadata(
            sha: String(repeating: "b", count: 64), author: "", synopsis: "林清", tags: ["林清"], cover: nil, status: .unread)
        let rows = [
            candidate("林清集.txt", ordinal: 3), candidate("读林清记.txt", ordinal: 2),
            candidate("月光来信.txt", ordinal: 1, metadata: author, recent: 10),
            candidate("春日.txt", ordinal: 0, metadata: incidental),
            candidate("林清", ordinal: 4, folder: true), candidate("Clean Book.txt", ordinal: 5),
        ]
        func names(_ spec: LibraryQueryRules.SearchSpec) -> [String] { LibraryQueryRules.filterAndRank(rows, spec: spec).map(\.name) }
        let matches = ["林清集.txt", "读林清记.txt", "月光来信.txt"]
        XCTAssertEqual(names(.init(profile: .library, query: "linqing")), matches)
        XCTAssertEqual(names(.init(profile: .library, query: " LQ ")), matches)
        XCTAssertEqual(names(.init(profile: .library, query: "linqing", tags: ["原创"])), ["月光来信.txt"])
        XCTAssertEqual(
            names(.init(profile: .library, query: "lq", configuration: .init(sorts: [.init(field: .recent, descending: true)]))).first,
            "月光来信.txt")
        XCTAssertTrue(names(.init(profile: .library, author: "linqing")).isEmpty, "Explicit author selection remains exact")
        XCTAssertTrue(names(.init(profile: .library, query: "cb")).isEmpty, "Do not add Latin-word initials")
        XCTAssertTrue(names(.init(profile: .library, query: "lqjtxt")).isEmpty, "The extension is not part of title spelling")
        XCTAssertTrue(names(.init(profile: .ai, query: "linqing")).isEmpty, "The AI matching profile is unchanged")
        XCTAssertEqual(names(.init(profile: .library, query: "林")), ["林清集.txt", "读林清记.txt", "月光来信.txt", "林清"])
        let literal = LibraryQueryRules.searchOutcome(rows, spec: .init(profile: .library, query: " 林 "))
        let matchedTitle = "读林清记"
        XCTAssertEqual(literal.matches["读林清记.txt"], .title(matchedTitle.range(of: "林")))
        XCTAssertEqual(literal.matches["月光来信.txt"], .author(author.author, author.author.range(of: "林")))
        let pinyin = LibraryQueryRules.searchOutcome(rows, spec: .init(profile: .library, query: "lq"))
        XCTAssertEqual(pinyin.matches["林清集.txt"], .title(nil))
        XCTAssertEqual(pinyin.matches["月光来信.txt"], .author(author.author, nil))
        XCTAssertTrue(LibraryQueryRules.searchOutcome(rows, spec: .init(profile: .library, virtualShelf: true)).matches.isEmpty)
        XCTAssertEqual(LibraryQueryRules.pinyinSpellings("绿野"), ["lvye", "ly"])
        let title = "重山来信", spellings = LibraryQueryRules.pinyinSpellings(title)
        let systemTerms = LibraryQueryRules.systemMetadataTerms(title: title, author: "林清", tags: [])
        for spelling in spellings {
            XCTAssertTrue(systemTerms.contains(spelling))
            XCTAssertEqual(
                LibraryQueryRules.filterAndRank([candidate(title + ".txt", ordinal: 0)], spec: .init(profile: .library, query: spelling))
                    .count, 1, "Use the same system-default polyphonic reading")
        }
    }

    func testBundledTagMapResolvesExactTermsAndSuppliesGroupOrder() {
        let examples: [(String, BookTagCategory)] = [
            ("硬科幻", .fiction), ("签到流", .plot), ("机甲", .world), ("宫廷", .setting),
            ("宫廷贵族", .character), ("F/F", .relationship), ("群像", .narrative),
            ("資料庫", .subject), ("口述史", .form), ("Canon Divergence", .origin),
            ("HE", .ending), ("Young Adult", .audience), ("R-18", .content), ("he", .uncategorized),
        ]
        let choices = examples.reversed().map { name, expected in
            let category = BookTagCategory.category(for: name)
            XCTAssertEqual(category, expected, name)
            return BookTagChoice(name: name, bookCount: 1, category: category)
        }

        XCTAssertEqual(BookTagCategory.groups(choices).map(\.category), examples.map(\.1))
        XCTAssertEqual(BookTagCategory.category(for: "Fandom: Example"), .origin)
        XCTAssertEqual(BookTagCategory.category(for: "Character: Example"), .character)
        XCTAssertEqual(BookTagCategory.category(for: "Relationship: Example"), .relationship)
        XCTAssertEqual(BookTagCategory.category(for: "Fandom: "), .uncategorized)
    }

    func testBookSearchExpressionsKeepUnknownDistinctFromAbsenceAndCompose() {
        let known = candidate(
            "已索引.txt", ordinal: 0,
            metadata: .init(sha: String(repeating: "a", count: 64), author: "林澄", synopsis: "", tags: [], cover: nil, status: .unread))
        let unknown = candidate("未索引.txt", ordinal: 1)
        var future = known
        future.resolvedMetadata?.status = .other(value: "Future")
        let unread = BookSearchNode(kind: .rule(.status([.unread])))
        XCTAssertEqual(LibraryQueryRules.evaluate(unread, candidate: known), .yes)
        XCTAssertEqual(LibraryQueryRules.evaluate(unread, candidate: unknown), .unknown)
        XCTAssertEqual(LibraryQueryRules.evaluate(unread, candidate: future), .unknown)
        var notRead = BookSearchNode(excluded: true, kind: .group(.all, [unread]))
        XCTAssertEqual(LibraryQueryRules.evaluate(notRead, candidate: unknown), .unknown)
        let author = BookSearchNode(kind: .rule(.author(["林澄"])))
        var either = BookSearchNode(kind: .group(.any, [author, unread]))
        XCTAssertEqual(LibraryQueryRules.evaluate(either, candidate: future), .yes, "Known true OR unknown is true")
        either.group = .all
        XCTAssertEqual(LibraryQueryRules.evaluate(either, candidate: future), .unknown)
        notRead.children = [BookSearchNode(kind: .rule(.tag(.any, [.untagged])))]
        XCTAssertEqual(LibraryQueryRules.evaluate(notRead, candidate: known), .no)
        XCTAssertEqual(LibraryQueryRules.evaluate(notRead, candidate: unknown), .unknown)
        var tags = BookSearchNode(kind: .rule(.tag(.any, [.untagged, .text("生活")])))
        XCTAssertEqual(LibraryQueryRules.evaluate(tags, candidate: known), .yes)
        tags.match = .all
        XCTAssertNotNil(tags.validation())
        tags.match = .none
        XCTAssertNil(tags.validation())
        XCTAssertEqual(LibraryQueryRules.evaluate(tags, candidate: known), .no)
        tags.values = [.text("生活")]
        XCTAssertEqual(LibraryQueryRules.evaluate(tags, candidate: known), .yes)
        XCTAssertEqual(LibraryQueryRules.evaluate(tags, candidate: unknown), .unknown)
        XCTAssertNotNil(BookSearchNode(kind: .group(.all, [BookSearchNode()])).validation(isRoot: true))
        let config = BookSearchConfiguration(root: BookSearchNode(kind: .group(.all, [unread])))
        let result = LibraryQueryRules.searchOutcome([known, unknown, future], spec: .init(profile: .library, configuration: config))
        XCTAssertEqual(result.entries.map(\.id), [known.entry.id])
        XCTAssertEqual(result.unknownCount, 2)
        let scope = BookSearchConfiguration(
            root: BookSearchNode(kind: .group(.all, [BookSearchNode(kind: .rule(.shelf([known.entry.shelfId])))])))
        XCTAssertEqual(
            LibraryQueryRules.filterAndRank([known, unknown], spec: .init(profile: .library, configuration: scope)).count, 2,
            "Shelf-only queries include unindexed files")
    }

    func testExplicitBookSortingOverridesMatchAndMissingValuesStayLast() {
        let meta = BookMetadata(sha: String(repeating: "a", count: 64), author: "A", synopsis: "", tags: [], cover: nil, status: .reading)
        let prefix = candidate("星河1.txt", ordinal: 0, metadata: meta, recent: 1)
        let contains = candidate("夜星河.txt", ordinal: 1, metadata: meta, recent: 10)
        let missing = candidate("星河2.txt", ordinal: 2)
        func ids(_ sorts: [BookSearchSort]) -> [String] {
            LibraryQueryRules.filterAndRank(
                [prefix, contains, missing], spec: .init(profile: .library, query: "星河", configuration: .init(sorts: sorts))
            ).map(\.id)
        }
        XCTAssertEqual(ids([]), [prefix.entry.id, missing.entry.id, contains.entry.id])
        XCTAssertEqual(ids([.init(field: .recent, descending: true)]), [contains.entry.id, prefix.entry.id, missing.entry.id])
        XCTAssertEqual(ids([.init(field: .recent)]), [prefix.entry.id, contains.entry.id, missing.entry.id])
        XCTAssertEqual(ids([.init(field: .author, descending: true)]).last, missing.entry.id)
        var sameName = contains
        sameName.naturalNameOrdinal = prefix.naturalNameOrdinal
        let ordered = LibraryQueryRules.filterAndRank(
            [prefix, sameName],
            spec: .init(profile: .library, configuration: .init(sorts: [.init(field: .name), .init(field: .recent, descending: true)])))
        XCTAssertEqual(ordered.map(\.id), [sameName.entry.id, prefix.entry.id], "Equal natural names defer to the next explicit key")
        XCTAssertEqual(
            LibraryQueryRules.filterAndRank(
                [prefix, missing], spec: .init(profile: .library, configuration: .init(sorts: [.init(field: .rank)]))
            ).count, 2)
    }

    func testDirectoryOrderingKeepsFoldersAndUsesTheirOwnModificationDate() {
        var folder = candidate("Series", ordinal: 0, folder: true, recent: 40).entry
        folder.item = .folder(row: .init(childBookCount: 2, coverPreviews: []))
        folder.modified = 15
        var empty = candidate("Archive", ordinal: 1, folder: true).entry
        empty.modified = 90
        var ten = candidate("Book10.txt", ordinal: 2, recent: 20).entry
        ten.modified = 25
        let two = candidate("Book2.txt", ordinal: 3).entry
        let entries = [ten, folder, two, empty]
        func ordered(_ field: BookSearchSortField, descending: Bool = true) -> [LibraryEntry] {
            LibraryQueryRules.sortedDirectory(entries, sorts: [.init(field: field, descending: descending)])
        }
        XCTAssertEqual(LibraryQueryRules.sortedDirectory(entries, sorts: []), entries)
        XCTAssertEqual(ordered(.modified), [ten, folder, two, empty])
        XCTAssertEqual(ordered(.recent), [folder, ten, two, empty])
        XCTAssertEqual(ordered(.name, descending: false), [empty, folder, two, ten])
        XCTAssertEqual(ordered(.size), [empty, folder, two, ten])
    }

    func testSavingRealShelfKeepsScopeOutsideAnyOrExcludedGroup() throws {
        var hit = candidate("Example", ordinal: 0)
        let group = BookSearchNode(kind: .group(.any, [.init(kind: .rule(.shelf(["s"]))), .init(kind: .rule(.shelf(["t"])))]))
        var configuration = BookSearchConfiguration(root: group, sorts: [.init(field: .modified, descending: true), .init(field: .rank)])
        let scoped = configuration.limitedToShelf("s")
        XCTAssertEqual(LibraryQueryRules.evaluate(scoped.root, candidate: hit), .yes)
        hit.entry.shelfId = "t"
        XCTAssertEqual(LibraryQueryRules.evaluate(scoped.root, candidate: hit), .no)
        configuration.root.excluded = true
        hit.entry.shelfId = "outside"
        XCTAssertEqual(LibraryQueryRules.evaluate(configuration.limitedToShelf("s").root, candidate: hit), .no)
        XCTAssertEqual(scoped.sorts.map(\.field), [.modified])
        XCTAssertEqual(try JSONDecoder().decode(BookSearchConfiguration.self, from: JSONEncoder().encode(scoped)), scoped)
    }

    @MainActor func testFilterIndicatorSeparatesConditionsFromOrderingAndVirtualBaseline() {
        let order = BookSearchSort(field: .modified, descending: true)
        let draft = BookSearchDraft(.init(sorts: [order]))
        XCTAssertTrue(draft.configuration.booksOnly)
        XCTAssertFalse(draft.configuration.hasActiveFilters())
        let saved = draft.configuration.limitedToShelf("s")
        XCTAssertTrue(saved.hasActiveFilters())
        XCTAssertFalse(saved.hasActiveFilters(comparedTo: saved))
        var temporary = saved
        temporary.sorts.removeAll()
        XCTAssertFalse(temporary.hasActiveFilters(comparedTo: saved))
        temporary.root.children.append(.init(kind: .rule(.status([.reading]))))
        XCTAssertTrue(temporary.hasActiveFilters(comparedTo: saved))
        XCTAssertFalse(BookSearchConfiguration().hasActiveFilters(comparedTo: saved))
    }

    @MainActor func testScopedVirtualShelfReopensAndEditsNestedRulesAndSortPriority() throws {
        let status = BookSearchNode(kind: .rule(.status([.unread, .reading])))
        let tags = BookSearchNode(kind: .rule(.tag(.all, [.text("A"), .text("B")])))
        let group = BookSearchNode(excluded: true, kind: .group(.any, [status, tags]))
        let search = BookSearchConfiguration(
            root: .init(kind: .group(.all, [group])),
            sorts: [.init(field: .rank), .init(field: .modified, descending: true), .init(field: .size)])
        let saved = search.limitedToShelf("s")
        func reopen(_ value: BookSearchConfiguration) throws -> BookSearchConfiguration {
            try JSONDecoder().decode(BookSearchConfiguration.self, from: JSONEncoder().encode(value))
        }
        let draft = BookSearchDraft(try reopen(saved))
        XCTAssertEqual(draft.node(group.id), group)
        draft.edit(status.id) { $0.kind = .rule(.status([.finished, .paused])) }
        draft.value.sorts.reverse()
        let updated = try reopen(draft.value.forVirtualShelf)
        XCTAssertNil(updated.validation)
        XCTAssertEqual(updated.sorts.map(\.field), [.size, .modified])
        XCTAssertEqual(updated.root.children.last, saved.root.children.last)
        let edited = try XCTUnwrap(updated.root.children.first)
        XCTAssertTrue(edited.excluded)
        XCTAssertEqual(edited.children.first?.kind, .rule(.status([.finished, .paused])))
        XCTAssertEqual(edited.children.last, tags)
        XCTAssertEqual(draft.original, saved)
    }

    func testCatalogueFilteringKeepsTagMembershipsAndSortsInsideGroups() {
        let first = candidate("A", ordinal: 0).entry
        let second = candidate("B", ordinal: 1).entry
        let groups = [
            CatalogueTagSection(kind: .tag, tag: "t", fileIDs: ["A", "B", "extra"]),
            CatalogueTagSection(kind: .tag, tag: "u", fileIDs: ["B"]),
            CatalogueTagSection(kind: .unindexed, tag: "", fileIDs: ["extra"]),
        ]
        let entries = [second, first]
        XCTAssertEqual(CatalogueTagSection.filtered(groups, entries: entries, sorted: true).map(\.fileIDs), [["B", "A"], ["B"]])
        XCTAssertEqual(CatalogueTagSection.filtered(groups, entries: entries, sorted: false).map(\.fileIDs), [["A", "B"], ["B"]])
        XCTAssertTrue(CatalogueTagSection.filtered(groups, entries: [], sorted: true).isEmpty)
        let names = LibraryNameGroup.group([first, second])
        XCTAssertEqual(
            LibraryNameGroup.filtered(names, entries: entries, sorts: [.init(field: .name, descending: true)]).map(\.id), ["B", "A"])
    }

    private func candidate(_ name: String, ordinal: UInt64, folder: Bool = false, metadata: BookMetadata? = nil, recent: Int64 = 0)
        -> LibrarySearchCandidate
    {
        let resolution: BookResolution =
            metadata.map {
                .resolved(record: .init(key: .formal(sha256: $0.sha), body: .absent, aliases: []))
            } ?? .unidentified(fileId: name)
        let item: MoonreadCoreBindings.LibraryItem =
            folder
            ? .folder(row: .init(childBookCount: 0, coverPreviews: []))
            : .book(
                row: .init(
                    resolution: resolution, needsDownload: false, positionUtf8: 0, byteCount: 0,
                    chapterTitle: nil, preferred: false, metadata: metadata, cardMetadata: nil))
        let entry = LibraryEntry(
            id: name, shelfId: "s", shelfName: "Shelf", relativePath: name, parentPath: "", name: name,
            size: 0, modified: 0, lastRead: recent, item: item)
        return .init(entry: entry, naturalNameOrdinal: ordinal, naturalOrderOrdinal: ordinal, resolvedMetadata: metadata, matchFields: nil)
    }
}
