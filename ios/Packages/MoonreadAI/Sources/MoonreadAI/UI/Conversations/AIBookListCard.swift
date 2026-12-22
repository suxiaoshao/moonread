import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

public struct AIBookListCard: View {
    public init(
        owner: String, books: [AIBookListPresentation], readingAccess: AIReadingAccess,
        readingInputRevision: @escaping @MainActor () -> UInt64, openBook: @escaping (String, String, LibraryEntry) -> Void
    ) {
        self.requested = nil
        self.owner = owner
        self.books = books
        self.readingAccess = readingAccess
        self.readingInputRevision = readingInputRevision
        self.openBook = openBook
    }
    init(refs: [String], host: AIConversationHost, perform: @escaping (AIConversationHostAction) -> Void) {
        requested = refs
        owner = ""
        books = []
        readingAccess = host.readingAccess
        readingInputRevision = host.readingInputRevision
        openBook = { perform(.openBook(reference: $0, title: $1, entry: $2)) }
    }

    private let requested: [String]?
    public let owner: String
    public let books: [AIBookListPresentation]
    private let readingAccess: AIReadingAccess
    private let readingInputRevision: @MainActor () -> UInt64
    private let openBook: (String, String, LibraryEntry) -> Void
    @Environment(\.theme) private var theme
    @State private var unavailable: Set<String> = []
    @State private var openFailed = false
    @State private var opening = false

    @State private var resolved: [String: LibraryEntry]?
    private var refs: [String] { requested ?? books.map(\.id) }

    private var displayed: [AIBookListPresentation] {
        guard let requested else { return books }
        return requested.compactMap { ref in
            guard let entry = resolved?[ref], !entry.directory else { return nil }
            let author = entry.displayMetadata?.author
            return .init(
                book: .init(ref: ref, title: entry.title, author: author.flatMap { $0.isEmpty ? nil : $0 }),
                needsDownload: entry.needsDownload, progress: entry.libraryProgressFraction,
                coverSeed: entry.readingIdentity?.formalSHA256, thumbnail: nil)
        }
    }

    public var body: some View {
        let books = displayed
        return Group {
            if requested != nil, resolved == nil, !refs.isEmpty {
                ProgressView()
            } else if books.isEmpty || books.count != refs.count {
                Text("来源已失效").font(.footnote).foregroundStyle(.secondary)
            } else {
                card(books)
            }
        }
        .task(id: readingInputRevision()) {
            guard !refs.isEmpty else { return }
            do { _ = try await refresh() } catch { if !Task.isCancelled { resolved = [:] } }
        }
        .alert("暂时无法打开这本书", isPresented: $openFailed) {
            Button("知道了", role: .cancel) {}
        }
    }

    private func card(_ books: [AIBookListPresentation]) -> some View {
        VStack(alignment: .leading, spacing: LayoutTokens.control) {
            Label("书单 · \(books.count) 本", systemImage: "books.vertical")
                .font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: LayoutTokens.compact) {
                ForEach(books) { item in
                    if item.id != books.first?.id {
                        Divider().overlay(Color(uiColor: theme.separator)).padding(.leading, BookFileRowLayout.textLeading)
                    }
                    if unavailable.contains(item.id) {
                        row(item, missing: true)
                    } else {
                        Button {
                            guard !opening else { return }
                            opening = true
                            Task { await open(item) }
                        } label: {
                            row(item, missing: false)
                        }.buttonStyle(.plain).accessibilityIdentifier("aiVerifiedBook")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LayoutTokens.content)
        .background(Color(uiColor: theme.raised), in: .rect(cornerRadius: LayoutTokens.inputRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LayoutTokens.inputRadius)
                .strokeBorder(Color(uiColor: theme.border), lineWidth: LayoutTokens.border)
                .allowsHitTesting(false)
        }
    }

    private func row(_ item: AIBookListPresentation, missing: Bool) -> some View {
        BookFileRowContent(
            title: Text(verbatim: item.book.title),
            author: item.book.author.map { Text(verbatim: $0) }, unavailable: missing
        ) {
            AIBookListCover(owner: owner, item: item, cover: resolved?[item.id]?.displayMetadata?.cover, access: readingAccess)
                .saturation(missing ? 0 : 1)
        } status: {
            Group {
                if missing {
                    Text("书架中已没有这本书")
                } else {
                    Text(verbatim: ReadingProgressLabel.text(needsDownload: item.needsDownload, fraction: item.progress)).lineLimit(1)
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func refresh() async throws -> AIBookListResolution {
        let revision = readingInputRevision()
        let result = try await readingAccess.aiBookListEntries(refs, requested != nil)
        try Task.checkCancellation()
        guard revision == readingInputRevision() else { throw CancellationError() }
        if requested != nil { resolved = result.entries }
        unavailable = Set(refs).subtracting(result.entries.keys)
        return result
    }

    private func open(_ item: AIBookListPresentation) async {
        defer { opening = false }
        do {
            guard let entry = try await refresh().entries[item.id], !entry.directory else { return }
            openBook(item.id, item.book.title, entry)
        } catch is CancellationError {
            return
        } catch {
            openFailed = true
        }
    }
}

private struct AIBookListCover: View {
    let owner: String
    let item: AIBookListPresentation
    let cover: BookCoverAsset?
    let access: AIReadingAccess
    @State private var image: UIImage?

    var body: some View {
        MetadataCoverPreview(
            title: item.book.title, image: image, contentSHA256: item.coverSeed,
            author: item.book.author, compact: true
        )
        .task(id: item.thumbnail) {
            image = nil
            if let cover {
                if let bytes = await access.aiBookListThumbnail(cover), !Task.isCancelled { image = UIImage(data: bytes) }
                return
            }
            guard let ref = item.thumbnail,
                let bytes = try? await AIImageStore.shared.read(owner: owner, ref: ref),
                !Task.isCancelled
            else { return }
            image = UIImage(data: bytes)
        }
    }
}
