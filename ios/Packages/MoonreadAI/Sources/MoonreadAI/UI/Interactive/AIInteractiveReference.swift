import AISDKProvider
import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

/// Values in this index are obtained from committed tools, not JSX attributes.
enum AIInteractiveReference: Equatable, Sendable {
    case book(String)
    case chapter(book: String, id: String, title: String)
    case passage(book: String, start: UInt64, end: UInt64, exact: Bool)

    var bookRef: String {
        switch self {
        case .book(let book), .chapter(let book, _, _), .passage(let book, _, _, _): book
        }
    }

    func entry(_ access: AIReadingAccess) async throws -> LibraryEntry {
        let sha = try AIReadingReferences.parseBookReference(bookRef).sha
        guard let entry = try await access.aiBookListEntries([bookRef], true).entries[bookRef],
            !entry.directory, entry.readingIdentity?.formalSHA256 == sha
        else { throw AIToolError("stale_reference") }
        return entry
    }

    func resolve(_ access: AIReadingAccess, excerpt: String) async throws -> AIReadingDestination {
        let entry = try await entry(access)
        let sha = try AIReadingReferences.parseBookReference(bookRef).sha
        guard !entry.needsDownload else { throw AIToolError("needs_preparation") }
        let id = try await AIReadingReferences(access: access).available(bookRef)
        let book = try await access.book(id)
        guard book.readingKey.formalSHA256 == sha else { throw AIToolError("stale_reference") }
        let start: UInt64, end: UInt64?
        switch self {
        case .book: throw AIToolError("invalid_argument")
        case .chapter(_, let key, let title):
            let outline = try await access.chapters(id)
            guard let chapter = outline.items.first(where: { AIReadingTools.ref("c", "\(bookRef):\($0.startUtf8)") == key }),
                chapter.title == title, chapter.startUtf8 < book.byteCount
            else { throw AIToolError("stale_reference") }
            start = chapter.startUtf8
            end = nil
        case .passage(_, let a, let b, let exact):
            guard a < b, b <= book.byteCount, b - a <= 51200 else { throw AIToolError("stale_reference") }
            let verified = try await access.textRange(id, a, b)
            guard verified.startUtf8 == a, verified.endUtf8 == b, UInt64(verified.text.utf8.count) == b - a,
                !exact || verified.text.utf8.elementsEqual(excerpt.utf8)
            else { throw AIToolError("stale_reference") }
            start = a
            end = b
        }
        try Task.checkCancellation()
        return .init(entry: entry, sha: sha, start: start, end: end, bookID: id)
    }
}

/// The app chooses whether to reuse its open reader or show read-only context.
public struct AIReadingDestination: Identifiable, Sendable {
    public let id = UUID()
    public let entry: LibraryEntry
    public let sha: String
    public let start: UInt64
    public let end: UInt64?
    let bookID: String
}

@MainActor struct AIInteractiveLinks {
    let host: AIConversationHost
    let returnToRow: @MainActor () -> Void
}
extension EnvironmentValues {
    @Entry var interactiveLinks: AIInteractiveLinks?
}

/// Outside the current book, stay in the existing conversation stack. No new reading session or progress writes.
public struct AIReadingContextPage: View {
    let destination: AIReadingDestination
    let access: AIReadingAccess
    @State private var bodyText: AttributedString?
    @State private var failed = false
    @Environment(\.theme) private var theme
    public init(destination: AIReadingDestination, access: AIReadingAccess) {
        self.destination = destination
        self.access = access
    }
    public var body: some View {
        Group {
            if let bodyText {
                ScrollView {
                    Text(bodyText).font(.body).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            } else if failed {
                ContentUnavailableView("来源已失效", systemImage: "book.closed")
            } else {
                ProgressView()
            }
        }
        .navigationTitle(destination.entry.title).navigationBarTitleDisplayMode(.inline)
        .task(id: destination.id) {
            do {
                let book = AIReadingTools.bookRef(destination.sha)
                _ = try await AIInteractiveReference.book(book).entry(access)
                let id = try await AIReadingReferences(access: access).available(book)
                guard id == destination.bookID else { throw AIToolError("stale_reference") }
                let context = try await access.textContext(id, destination.start, 3, 6)
                let start = destination.start
                let end = destination.end ?? start
                let lower = min(start, context.startUtf8)
                let upper = max(end, context.endUtf8)
                guard upper - lower <= 262144 else { throw AIToolError("stale_reference") }
                func piece(_ a: UInt64, _ b: UInt64) async throws -> AttributedString {
                    if a == b { return AttributedString() }
                    return AttributedString(try await access.textRange(id, a, b).text)
                }
                let prefix = try await piece(lower, start)
                var marked = try await piece(start, end)
                marked.backgroundColor = Color(uiColor: theme.search)
                let suffix = try await piece(end, upper)
                try Task.checkCancellation()
                bodyText = prefix + marked + suffix
            } catch is CancellationError {} catch { failed = true }
        }
    }
}
