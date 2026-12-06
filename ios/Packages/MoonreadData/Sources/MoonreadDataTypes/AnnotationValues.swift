import Foundation
import MoonreadCoreBindings

public struct AnnotationContent: Codable, Equatable, Sendable {
    public var start: UInt64
    public var end: UInt64
    public var excerpt: String
    public var note: String

    public init(start: UInt64, end: UInt64, excerpt: String, note: String) {
        self.start = start
        self.end = end
        self.excerpt = excerpt
        self.note = note
    }
}
public struct AnnotationCandidate: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var ancestors: Set<String>
    public var content: AnnotationContent?  // nil is an explicit deletion based on ancestors.
    public var created: UInt64
    public var bookmark: Bool
    package var relatedMarks: Set<String> = []
    public var mergedInto: String? = nil
    private enum CodingKeys: String, CodingKey {
        case id, ancestors, content, created, bookmark, relatedMarks, mergedInto
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(ancestors.sorted(), forKey: .ancestors)
        try c.encode(content, forKey: .content)
        try c.encode(created, forKey: .created)
        try c.encode(bookmark, forKey: .bookmark)
        try c.encode(relatedMarks.sorted(), forKey: .relatedMarks)
        try c.encode(mergedInto, forKey: .mergedInto)
    }

    public init(
        id: String,
        ancestors: Set<String>,
        content: AnnotationContent? = nil,
        created: UInt64,
        bookmark: Bool,
        relatedMarks: Set<String> = [],
        mergedInto: String? = nil
    ) {
        self.id = id
        self.ancestors = ancestors
        self.content = content
        self.created = created
        self.bookmark = bookmark
        self.relatedMarks = relatedMarks
        self.mergedInto = mergedInto
    }
}
public struct AnnotationEdit: Sendable {
    public enum Scope: Sendable { case overlapping, single }
    public var id: String
    public var bookId: String
    public var startUtf8: UInt64
    public var endUtf8: UInt64
    public var excerpt: String
    public var note: String
    public var marks: [ReaderMark]
    public var baselines: [String: [AnnotationCandidate]]
    public var writeAdmission: DataSessionLease? = nil
    public var scope: Scope = .overlapping

    public static func excerpt(from text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
    }

    public init(
        id: String,
        bookId: String,
        startUtf8: UInt64,
        endUtf8: UInt64,
        excerpt: String,
        note: String,
        marks: [ReaderMark],
        baselines: [String: [AnnotationCandidate]],
        writeAdmission: DataSessionLease? = nil,
        scope: Scope = .overlapping
    ) {
        self.id = id
        self.bookId = bookId
        self.startUtf8 = startUtf8
        self.endUtf8 = endUtf8
        self.excerpt = excerpt
        self.note = note
        self.marks = marks
        self.baselines = baselines
        self.writeAdmission = writeAdmission
        self.scope = scope
    }
}

public struct ReaderAnnotationWindow: Sendable {
    public let marks: [ReaderMark]
    public let candidates: NoteCandidates

    public init(marks: [ReaderMark], candidates: NoteCandidates) {
        self.marks = marks
        self.candidates = candidates
    }
}
public struct UserDataConflict: LocalizedError {
    public let candidates: [AnnotationCandidate]
    public var errorDescription: String? { String(localized: "这条记录有多个修改版本，请在编辑页处理。") }

    public init(candidates: [AnnotationCandidate]) {
        self.candidates = candidates
    }
}
public struct MarkDeletion: Sendable {
    public let id: String
    public let key: String
    public let baseline: [AnnotationCandidate]
    public let content: AnnotationContent?
    public let deleted: Bool

    public init(id: String, key: String, baseline: [AnnotationCandidate], content: AnnotationContent? = nil, deleted: Bool) {
        self.id = id
        self.key = key
        self.baseline = baseline
        self.content = content
        self.deleted = deleted
    }
}

public struct MarkBaseline: Sendable {
    public let heads: [AnnotationCandidate]
    public let key: String
    public let admission: DataSessionLease

    public init(heads: [AnnotationCandidate], key: String, admission: DataSessionLease) {
        self.heads = heads
        self.key = key
        self.admission = admission
    }
}

public struct MarkUndo: Sendable {
    public let baseline: MarkBaseline
    public let content: AnnotationContent?

    public init(baseline: MarkBaseline, content: AnnotationContent? = nil) {
        self.baseline = baseline
        self.content = content
    }
}

/// Whole edit candidates use separate CloudKit objects. Automatic property merging
/// cannot destroy a sibling edit or mix its range with another edit's comment.
public enum AnnotationReduction {
    public struct Change {
        public let markID: String
        public let baseline: [AnnotationCandidate]
        public let content: AnnotationContent?
        public var related: Set<String> = []
        public var mergedInto: String? = nil
    }

    public static func heads(_ values: [AnnotationCandidate]) -> [AnnotationCandidate] {
        let superseded = values.reduce(into: Set<String>()) { $0.formUnion($1.ancestors) }
        var seen = Set<String>()
        return values.filter { !superseded.contains($0.id) && seen.insert($0.id).inserted }
            .sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }
    public static func conflicts(_ values: [AnnotationCandidate]) -> Bool {
        guard let first = values.first else { return false }
        return values.dropFirst().contains { $0.content != first.content || $0.bookmark != first.bookmark }
    }

    public static func successor(
        baseline: [AnnotationCandidate], content: AnnotationContent?, bookmark: Bool,
        related: Set<String>, mergedInto: String?
    ) -> AnnotationCandidate {
        let ancestors = baseline.reduce(into: Set<String>()) {
            $0.insert($1.id)
            $0.formUnion($1.ancestors)
        }
        return AnnotationCandidate(
            id: UUID().uuidString, ancestors: ancestors, content: content,
            created: baseline.map(\.created).min() ?? UInt64(Date().timeIntervalSince1970 * 1000), bookmark: bookmark,
            relatedMarks: baseline.reduce(into: related) { $0.formUnion($1.relatedMarks) }, mergedInto: mergedInto)
    }

    public static func editingBundle(_ edit: AnnotationEdit, groups: [String: [AnnotationCandidate]]) -> [String: [AnnotationCandidate]] {
        if edit.scope == .single { return [edit.id: groups[edit.id] ?? []] }
        var ids = Set(edit.baselines.keys).union([edit.id])
        var from = edit.startUtf8, to = edit.endUtf8
        while true {
            let previous = ids, previousFrom = from, previousTo = to
            for (mark, heads) in groups {
                let contents = heads.filter { !$0.bookmark }.compactMap(\.content)
                if ids.contains(mark) || heads.contains(where: { !$0.relatedMarks.isDisjoint(with: ids) })
                    || contents.contains(where: { $0.start < to && $0.end > from })
                {
                    ids.insert(mark)
                    for head in heads { ids.formUnion(head.relatedMarks) }
                    for content in contents {
                        from = min(from, content.start)
                        to = max(to, content.end)
                    }
                }
            }
            if previous == ids && previousFrom == from && previousTo == to { break }
        }
        return Dictionary(uniqueKeysWithValues: ids.map { ($0, groups[$0] ?? []) })
    }

    package static func checkBaseline(_ current: [AnnotationCandidate], expected: [AnnotationCandidate]) throws {
        guard Set(current.map(\.id)) == Set(expected.map(\.id)) else { throw UserDataConflict(candidates: current) }
    }

    public static func changes(
        _ edit: AnnotationEdit, current: [String: [AnnotationCandidate]],
        resolving expected: [String: [AnnotationCandidate]]? = nil,
        content: AnnotationContent?
    ) throws -> [Change] {
        let baseline: [String: [AnnotationCandidate]]
        if let expected {
            guard Set(current.keys) == Set(expected.keys) else { throw UserDataConflict(candidates: current.values.flatMap { $0 }) }
            for (mark, heads) in expected { try checkBaseline(current[mark, default: []], expected: heads) }
            baseline = expected
        } else {
            guard !edit.baselines.values.contains(where: conflicts), !current.values.contains(where: conflicts),
                Set(current.keys) == Set(edit.baselines.keys).union([edit.id])
            else {
                throw UserDataConflict(candidates: current.values.flatMap { $0 })
            }
            // Ordinary edit deliberately uses the shown heads, not siblings
            // that arrived after opening the editor.
            baseline = edit.baselines
        }
        let related = Set(baseline.keys).subtracting([edit.id])
        return [.init(markID: edit.id, baseline: baseline[edit.id] ?? [], content: content, related: related)]
            + related.sorted().map {
                .init(markID: $0, baseline: baseline[$0] ?? [], content: nil, related: [edit.id], mergedInto: edit.id)
            }
    }
}
