import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadSearchText

/// Book matching and result composition. Fixed reads supply scope/identity;
/// Rust supplies natural ordinals. The library and AI profiles stay distinct.
extension LibraryQueryRules {
    public struct SearchSpec: Sendable {
        public enum Profile: Sendable, Equatable { case library, ai }
        public var profile: Profile
        public var query = ""
        public var author: String?
        public var tags: [String] = []
        public var status: String?
        public var nameOrder = false
        public var configuration = BookSearchConfiguration()
        public var virtualShelf = false
        public var booksOnly: Bool { virtualShelf || configuration.booksOnly }

        public init(
            profile: Profile,
            query: String = "",
            author: String? = nil,
            tags: [String] = [],
            status: String? = nil,
            nameOrder: Bool = false,
            configuration: BookSearchConfiguration = BookSearchConfiguration(),
            virtualShelf: Bool = false
        ) {
            self.profile = profile
            self.query = query
            self.author = author
            self.tags = tags
            self.status = status
            self.nameOrder = nameOrder
            self.configuration = configuration
            self.virtualShelf = virtualShelf
        }
    }
    public struct SearchMetadata {
        let author: String
        let synopsis: String
        let tags: [String]
        let status: BookReadingStatus
        init(_ value: BookMetadata) {
            author = value.author
            synopsis = value.synopsis
            tags = value.tags
            status = value.status
        }
        init(_ value: LibrarySearchFields) {
            author = value.author
            synopsis = ""
            tags = value.tags
            status = value.status
        }
    }
    static func matchDomains(_ spec: SearchSpec) -> UserProjectionDomain {
        // A raw empty-author filter distinguishes an absent object from a
        // default object, so it uses the full presence boundary.
        if spec.author == "" { return [.position, .metadata] }
        var domains: UserProjectionDomain = .position  // includes folder activity and default reading state
        if !literalQuery(spec.query).isEmpty || spec.author != nil || spec.configuration.sorts.contains(where: { $0.field == .author }) {
            domains.insert(.author)
        }
        if !spec.tags.isEmpty { domains.insert(.tags) }
        if spec.status != nil { domains.insert(.status) }
        func add(_ node: BookSearchNode) {
            switch node.kind {
            case .rule(let predicate):
                switch predicate.field {
                case .author: domains.insert(.author)
                case .tag: domains.insert(.tags)
                case .status: domains.insert(.status)
                case .shelf: break
                }
            case .group(_, let children):
                for child in children { add(child) }
            }
        }
        if spec.configuration.booksOnly { add(spec.configuration.root) }
        return domains
    }
    public static func selectionMatches(_ title: String, query: String) -> Bool {
        query.isEmpty || title.localizedStandardContains(query)
    }
    public static func filterSuggestions(_ values: [String], query: String) -> [String] {
        values.filter { selectionMatches($0, query: query) }
    }
    public static func filterShelves(_ shelves: [LibraryShelf]) -> [LibraryShelf] {
        shelves.filter { $0.error == nil }
    }
    public static func filterShelfName(_ shelf: LibraryShelf) -> String {
        shelf.id == "builtin" ? String(localized: "我的书架") : shelf.name
    }
    public static func statusName(_ status: BookReadingStatus) -> String {
        switch status {
        case .unread: "unread"
        case .reading: "reading"
        case .finished: "finished"
        case .paused: "paused"
        case .other: "other"
        }
    }
    // Rust str::trim's Unicode White_Space set (Foundation additionally trims
    // U+200B). Keep original-text matching byte-exact; pinyin is a separate fallback.
    private static func rustWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 9...13, 32, 133, 160, 5760, 8192...8202, 8232, 8233, 8239, 8287, 12288: true
        default: false
        }
    }
    private static func literalQuery(_ value: String) -> String {
        let scalars = value.unicodeScalars.drop(while: rustWhitespace).reversed().drop(while: rustWhitespace).reversed()
        return String(String.UnicodeScalarView(scalars)).lowercased()
    }
    private static func literalTitle(_ entry: LibraryEntry) -> String {
        // URL path access can normalize a filename to NFD. The old Rust Path
        // stem search used the exact indexed bytes, including NFC/NFD differences.
        let bytes = Array(entry.name.utf8)
        guard !entry.directory, let dot = bytes.lastIndex(of: 46), dot > 0 else { return entry.name.lowercased() }
        return String(decoding: bytes[..<dot], as: UTF8.self).lowercased()
    }
    private static func literalContains(_ value: String, _ query: String) -> Bool {
        Data(value.utf8).range(of: Data(query.utf8)) != nil
    }
    /// Direct folder cards already contain descendant activity, authors and positions.
    /// Use the same natural ordinals and tie breakers as search without loading descendants.
    public static func sortedDirectory(_ entries: [LibraryEntry], sorts: [BookSearchSort]) -> [LibraryEntry] {
        guard let first = sorts.first else { return entries }
        let cards = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let candidates = searchFileOrdinals(
            rows: entries.map {
                .init(id: $0.id, name: $0.name, relativePath: $0.relativePath, folderDescendants: nil, lastRead: 0, modified: 0)
            }
        ).compactMap { rank -> LibrarySearchCandidate? in
            guard let entry = cards[rank.id] else { return nil }
            return .init(
                entry: entry, naturalNameOrdinal: rank.name, naturalOrderOrdinal: rank.order,
                resolvedMetadata: nil, matchFields: nil)
        }
        return candidates.sorted { a, b in
            let left = a.entry, right = b.entry
            if first.field == .modified || first.field == .recent {
                let empty = left.folderRow?.childBookCount == 0
                if empty != (right.folderRow?.childBookCount == 0) { return !empty }
            } else {
                if left.directory != right.directory { return left.directory }
                if left.directory && first.field != .name { return a.naturalOrderOrdinal < b.naturalOrderOrdinal }
            }
            return precedes(a, b, sorts: sorts, ranks: nil)
        }.map(\.entry)
    }

    private static func progress(_ entry: LibraryEntry) -> Double? {
        guard entry.readingIdentity?.formalSHA256 != nil, entry.lastRead > 0 || entry.positionUtf8 > 0, entry.byteCount > 0 else {
            return nil
        }
        return ReadingProgress.fraction(entry.positionUtf8, of: entry.byteCount)
    }

    private static func precedes(
        _ a: LibrarySearchCandidate, _ b: LibrarySearchCandidate,
        sorts: [BookSearchSort], ranks: (Int, Int)?
    ) -> Bool {
        let left = a.entry, right = b.entry
        for key in sorts {
            // Missing data stays last in either direction. Ties fall through to the next key.
            func compare<T: Comparable>(_ x: T?, _ y: T?) -> Bool? {
                guard let x, let y else { return (x == nil) == (y == nil) ? nil : x != nil }
                if x == y { return nil }
                return key.descending ? x > y : x < y
            }
            let result: Bool?
            switch key.field {
            case .rank: result = compare(ranks?.0, ranks?.1)
            case .name: result = compare(a.naturalNameOrdinal, b.naturalNameOrdinal)
            case .recent: result = compare(left.lastRead == 0 ? nil : left.lastRead, right.lastRead == 0 ? nil : right.lastRead)
            case .modified: result = compare(left.modified == 0 ? nil : left.modified, right.modified == 0 ? nil : right.modified)
            case .size: result = compare(left.size == 0 ? nil : left.size, right.size == 0 ? nil : right.size)
            case .progress: result = compare(progress(left), progress(right))
            case .author:
                let x = a.resolvedSearchMetadata?.author ?? left.displayMetadata?.author ?? ""
                let y = b.resolvedSearchMetadata?.author ?? right.displayMetadata?.author ?? ""
                if x.isEmpty != y.isEmpty { return !x.isEmpty }
                result = compare(compareAuthors(x, y).rawValue, 0)
            }
            if let result { return result }
        }
        if a.naturalOrderOrdinal != b.naturalOrderOrdinal { return a.naturalOrderOrdinal < b.naturalOrderOrdinal }
        return left.id < right.id
    }

    static func filterAndRank(_ candidates: [LibrarySearchCandidate], spec: SearchSpec) -> [LibraryEntry] {
        searchOutcome(candidates, spec: spec).entries
    }
    public enum SearchMatch: Equatable, Sendable {
        case title(Range<String.Index>?)
        case author(String, Range<String.Index>?)
    }

    public struct SearchOutcome: Sendable {
        public var entries: [LibraryEntry]
        public var unknownCount: Int
        public var matches: [String: SearchMatch] = [:]
    }
    public static func searchOutcome(_ candidates: [LibrarySearchCandidate], spec: SearchSpec) -> SearchOutcome {
        let literal = spec.profile == .library
        let query = literal ? literalQuery(spec.query) : spec.query
        if literal && query.isEmpty && spec.author == nil && spec.tags.isEmpty && spec.status == nil && !spec.booksOnly {
            return .init(entries: [], unknownCount: 0)
        }
        let usesPinyin =
            literal && query.unicodeScalars.allSatisfy(\.isASCII)
            && query.utf8.contains { (97...122).contains($0) }
        // Request-local only: shared authors/copies need one transform per text,
        // with no persisted index or invalidation state.
        var spellingsByText: [String: [String]] = [:]
        func pinyinRank(_ text: String) -> Int? {
            guard usesPinyin, text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else { return nil }
            let spellings: [String]
            if let saved = spellingsByText[text] {
                spellings = saved
            } else {
                spellings = pinyinSpellings(text)
                spellingsByText[text] = spellings
            }
            if spellings.contains(where: { $0.utf8.starts(with: query.utf8) }) { return 0 }
            return spellings.contains(where: { literalContains($0, query) }) ? 1 : nil
        }
        var unknownCount = 0
        let ranked = candidates.compactMap { candidate -> (LibrarySearchCandidate, LibraryEntry, Int, SearchMatch?)? in
            var row = candidate.entry
            if !literal { row = row.withMetadata(candidate.resolvedMetadata) }
            let metadata = literal ? candidate.storedSearchMetadata : candidate.resolvedSearchMetadata
            if literal {
                if spec.booksOnly || spec.status != nil { guard !row.directory else { return nil } }
                if spec.author != nil || !spec.tags.isEmpty {
                    guard !row.directory, spec.author.map({ metadata?.author.utf8.elementsEqual($0.utf8) == true }) ?? true,
                        spec.tags.allSatisfy({ tag in metadata?.tags.contains(where: { $0.utf8.elementsEqual(tag.utf8) }) == true })
                    else { return nil }
                }
                let title = literalTitle(row)
                let titlePrefix = title.utf8.starts(with: query.utf8)
                let rank: Int
                let match: SearchMatch?
                if query.isEmpty {
                    rank = 0
                    match = nil
                } else if titlePrefix || literalContains(title, query) {
                    rank = titlePrefix ? 0 : 1
                    match = .title(row.title.range(of: query, options: .caseInsensitive))
                } else if !row.directory, let spellingRank = pinyinRank(title) {
                    rank = spellingRank
                    match = .title(nil)
                } else if !row.directory, let author = metadata?.author {
                    let authorLiteral = literalContains(author.lowercased(), query)
                    guard authorLiteral || pinyinRank(author) != nil else { return nil }
                    rank = 2
                    match = .author(author, authorLiteral ? author.range(of: query, options: .caseInsensitive) : nil)
                } else {
                    return nil
                }
                if let status = spec.status {
                    guard let metadata = candidate.resolvedSearchMetadata, statusName(metadata.status) != "other" else {
                        unknownCount += 1
                        return nil
                    }
                    guard statusName(metadata.status) == status else { return nil }
                }
                if spec.configuration.booksOnly {
                    let truth = evaluate(spec.configuration.root, candidate: candidate)
                    if truth == .unknown { unknownCount += 1 }
                    guard truth == .yes else { return nil }
                }
                row = row.withMetadata(candidate.resolvedMetadata)
                return (candidate, row, rank, match)
            }
            guard !row.directory,
                query.isEmpty
                    || [row.title, metadata?.author ?? "", metadata?.synopsis ?? ""].contains(where: {
                        $0.localizedCaseInsensitiveContains(query)
                    }),
                spec.author.map({ $0.isEmpty || metadata?.author.localizedCaseInsensitiveContains($0) == true }) ?? true,
                spec.tags.allSatisfy({ metadata?.tags.contains($0) == true }),
                spec.status.map({ status in metadata.map { statusName($0.status) == status } ?? false }) ?? true
            else { return nil }
            // AI find_books combines keywords with the search page's filter: one evaluation for both.
            if spec.configuration.booksOnly {
                let truth = evaluate(spec.configuration.root, candidate: candidate)
                if truth == .unknown { unknownCount += 1 }
                guard truth == .yes else { return nil }
            }
            return (candidate, row, 0, nil)
        }
        let entries = ranked.sorted { a, b in
            if !spec.configuration.sorts.isEmpty {
                return precedes(a.0, b.0, sorts: spec.configuration.sorts, ranks: query.isEmpty ? nil : (a.2, b.2))
            }
            if literal {
                if a.1.directory != b.1.directory { return !a.1.directory }
                if a.2 != b.2 { return a.2 < b.2 }
                if a.1.lastRead != b.1.lastRead { return a.1.lastRead > b.1.lastRead }
                return a.0.naturalOrderOrdinal < b.0.naturalOrderOrdinal
            }
            if spec.nameOrder { return (a.1.name, a.1.id) < (b.1.name, b.1.id) }
            return a.1.lastRead == b.1.lastRead ? a.1.id < b.1.id : a.1.lastRead > b.1.lastRead
        }
        let matches = entries.reduce(into: [String: SearchMatch]()) { result, hit in
            result[hit.1.id] = hit.3
        }
        return .init(entries: entries.map { $0.1 }, unknownCount: unknownCount, matches: matches)
    }
}

extension LibrarySearchCandidate {
    var storedSearchMetadata: LibraryQueryRules.SearchMetadata? {
        if let fields = matchFields { return fields.stored ? .init(fields) : nil }
        return entry.metadata.map(LibraryQueryRules.SearchMetadata.init)
    }
    var resolvedSearchMetadata: LibraryQueryRules.SearchMetadata? {
        if let fields = matchFields {
            return entry.readingIdentity?.formalSHA256 == nil ? nil : .init(fields)
        }
        return resolvedMetadata.map(LibraryQueryRules.SearchMetadata.init)
    }
}
