import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

struct ReaderHistorySheet: View {
    let session: ReaderSession
    let navigate: (UInt64, String) -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var visibleVisits: Set<String> = []
    @State private var excerpts: [ExcerptRequest: String] = [:]
    @State private var lastFrame: (request: ExcerptRequest, frame: ReadingFrame)?

    private struct ExcerptRequest: Hashable {
        let opening: UUID?
        let readingID: String
        let visitID: String
        let offset: UInt64
    }

    private struct ExcerptLoad: Equatable {
        let requests: [ExcerptRequest]
        let complete: Bool
    }

    private var requests: [ExcerptRequest] {
        session.history.entries.compactMap { visibleVisits.contains($0.id) ? request(for: $0) : nil }
    }

    var body: some View {
        let load = ExcerptLoad(requests: requests, complete: session.snapshot?.preparation.isComplete == true)
        NavigationStack {
            List(Array(session.history.entries.enumerated()), id: \.element.id) { index, visit in
                historyRow(visit, ordinal: index + 1)
                    .onAppear { visibleVisits.insert(visit.id) }
                    .onDisappear { visibleVisits.remove(visit.id) }
            }.themedPage().navigationTitle("跳转历史").navigationBarTitleDisplayMode(.inline)
                .task(id: load) { await loadExcerpts(load.requests) }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        SystemToolbarButton("关闭", role: .close, action: close).labelStyle(.iconOnly)
                            .accessibilityIdentifier("closeReadingHistory")
                    }
                }
        }
    }

    private func historyRow(_ visit: ReadingVisit, ordinal: Int) -> some View {
        let current = session.history.isSelected(visit.id)
        let excerpt = request(for: visit).flatMap { excerpts[$0] }
        let title = visit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapter = title.isEmpty || title == session.book?.title ? nil : title
        let primary = chapter ?? excerpt ?? String(localized: "阅读位置 \(ordinal)")
        let secondary = chapter == nil ? nil : excerpt
        let percentage =
            session.snapshot?.preparation.isComplete == true && (session.book?.byteCount ?? 0) > 0
            ? (ReadingProgress.percentage(visit.offsetUtf8, of: session.book?.byteCount ?? 0) / 100)
                .formatted(.percent.precision(.fractionLength(1)))
            : nil
        return Button {
            navigate(visit.offsetUtf8, visit.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: primary).font(.headline).foregroundStyle(Color(uiColor: theme.ink))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    if !dynamicTypeSize.isAccessibilitySize, let percentage { progressLabel(percentage) }
                    if secondary == nil, current { selectionMark }
                }
                if let secondary {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: secondary).font(.subheadline)
                            .foregroundStyle(Color(uiColor: theme.secondary))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        Spacer(minLength: 4)
                        if current { selectionMark }
                    }
                }
                if dynamicTypeSize.isAccessibilitySize, let percentage { progressLabel(percentage) }
            }
            .frame(maxWidth: .infinity, minHeight: LayoutTokens.hit, alignment: .leading)
            .contentShape(.rect)
        }
        .listRowBackground(Color(uiColor: theme.surface))
        .accessibilityLabel(Text(verbatim: [primary, secondary, percentage].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("readingHistory-\(visit.id)")
    }

    private var selectionMark: some View {
        Image(systemName: "checkmark").foregroundStyle(Color(uiColor: theme.accent)).accessibilityHidden(true)
    }

    private func progressLabel(_ percentage: String) -> some View {
        Text(verbatim: percentage).font(.subheadline).monospacedDigit()
            .foregroundStyle(Color(uiColor: theme.secondary)).fixedSize()
    }

    private func request(for visit: ReadingVisit) -> ExcerptRequest? {
        guard !session.isLeaving, let id = session.readingID else { return nil }
        return .init(opening: session.opening.request?.id, readingID: id, visitID: visit.id, offset: visit.offsetUtf8)
    }

    private func loadExcerpts(_ pending: [ExcerptRequest]) async {
        for item in pending where excerpts[item] == nil {
            guard !Task.isCancelled else { return }
            var text: String?
            if let window = session.window, window.start <= item.offset, item.offset < window.end {
                text = ReadingHistoryExcerpt.text(from: item.offset, chunks: window.chunks, paragraphs: window.paragraphs)
            }
            if text == nil, let lastFrame,
                lastFrame.request.opening == item.opening, lastFrame.request.readingID == item.readingID,
                lastFrame.frame.sourceStart <= item.offset, item.offset < lastFrame.frame.sourceEnd
            {
                text = ReadingHistoryExcerpt.text(from: item.offset, chunks: lastFrame.frame.chunks, paragraphs: lastFrame.frame.paragraphs)
            }
            if text == nil, let frame = try? await session.service.frame(item.readingID, offset: item.offset) {
                guard !Task.isCancelled, requests.contains(item) else { return }
                lastFrame = (item, frame)
                text = ReadingHistoryExcerpt.text(from: item.offset, chunks: frame.chunks, paragraphs: frame.paragraphs)
            }
            guard !Task.isCancelled, requests.contains(item) else { return }
            if let text { excerpts[item] = text }
        }
    }
}

enum ReadingHistoryExcerpt {
    static func text(from offset: UInt64, chunks: [TextChunk], paragraphs: [ReadingParagraph]) -> String? {
        for paragraph in paragraphs where offset < paragraph.endUtf8 && (paragraph.kind == .body || paragraph.kind == .list) {
            let start = max(offset, paragraph.startUtf8)
            let end = min(paragraph.endUtf8, start + min(512, UInt64.max - start))
            var bytes = [UInt8]()
            for chunk in chunks where chunk.startUtf8 < end && start < chunk.endUtf8 {
                let lower = max(start, chunk.startUtf8)
                let upper = min(end, chunk.endUtf8)
                bytes.append(contentsOf: chunk.text.utf8.dropFirst(Int(lower - chunk.startUtf8)).prefix(Int(upper - lower)))
            }
            let scalarStart = bytes.drop(while: { $0 & 0xc0 == 0x80 })
            // The bounded slice can cut off up to three bytes of its final scalar.
            for count in 0...min(3, scalarStart.count) {
                if let text = String(bytes: scalarStart.dropLast(count), encoding: .utf8) {
                    let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty { return line }
                    break
                }
            }
        }
        return nil
    }
}

extension ReadingHistory {
    var canShowList: Bool { entries.count > 1 }

    func isSelected(_ id: String) -> Bool {
        entries.indices.contains(Int(cursor)) && entries[Int(cursor)].id == id
    }
}
