import MoonreadDataTypes
import MoonreadDesign
import MoonreadData
import MoonreadCoreBindings
import SwiftUI

struct ReaderProgressControls: View {
    @Bindable var session: ReaderSession
    let navigateTo: (UInt64) -> Void
    @Environment(\.theme) private var theme
    @State private var percentage = 0.0
    @State private var input = ""
    @State private var preview: ReadingLocation?
    @State private var previous: ChapterInfo?
    @State private var next: ChapterInfo?
    @State private var error: String?
    @State private var locating = false
    @State private var scrubbing = false
    @State private var isEditing = false
    @State private var locationTask: Task<Void, Never>?
    @FocusState private var editingPercentage: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(scrubbing ? (preview?.chapter?.title ?? session.chapter?.title ?? "") : (session.chapter?.title ?? session.book?.title ?? ""))
                    .lineLimit(1).foregroundStyle(Color(uiColor: theme.ink))
                Spacer(minLength: 12)
                if locating { LoadingActivity(size: 22, waitingLabel: "正在定位") }
                if !session.incomplete {
                    if isEditing {
                        TextField("百分比", text: $input).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).frame(width: 64)
                            .focused($editingPercentage).keyboardInputRegion()
                            .accessibilityIdentifier("readingPercentageInput")
                            .submitLabel(.go).onSubmit(enterPercentage)
                            .onAppear { editingPercentage = true }
                        Button("前往", systemImage: "arrow.right", action: enterPercentage)
                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                            .keyboardInputRegion()
                            .accessibilityIdentifier("confirmReadingPercentage")
                    } else {
                        Button { input = String(format: "%.1f", percentage); isEditing = true } label: {
                            // A quiet capsule marks the value as editable inside a 44pt target.
                            Text(percentage / 100, format: .percent.precision(.fractionLength(1)))
                                .monospacedDigit()
                                .padding(.horizontal, LayoutTokens.compact).padding(.vertical, 4)
                                .background(Color(uiColor: theme.input), in: .capsule)
                                .frame(minHeight: LayoutTokens.hit).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(Color(uiColor: theme.ink))
                            .keyboardInputRegion().accessibilityIdentifier("editReadingPercentage")
                    }
                }
            }.font(.subheadline)
            HStack(spacing: 12) {
                Button { if let previous { jump(previous.startUtf8) } } label: {
                    Text("上一章").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }.disabled(previous == nil).accessibilityIdentifier("previousChapter")
                if !session.incomplete {
                    Slider(value: $percentage, in: 0...100, onEditingChanged: { editing in
                        scrubbing = editing
                        if !editing { navigate(percentage: percentage) }
                    }) { Text("阅读进度") }.accessibilityIdentifier("readingPositionSlider")
                } else { Spacer() }
                Button { if let next { jump(next.startUtf8) } } label: {
                    Text("下一章").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }.disabled(next == nil).accessibilityIdentifier("nextChapter")
            }.font(.caption)
            if let error { Text(error).font(.caption).foregroundStyle(Color(uiColor: theme.destructive)) }
        }
        .padding(.horizontal, LayoutTokens.page).padding(.top, LayoutTokens.content)
        .disabled(locating).dismissKeyboardOnOutsideTap($editingPercentage)
        .accessibilityElement(children: .contain).accessibilityIdentifier("readerProgressControls")
        .onDisappear { locationTask?.cancel() }
        .onChange(of: editingPercentage) { _, focused in if !focused { isEditing = false } }
        .onChange(of: session.anchor, initial: true) { _, offset in
            if !scrubbing, !isEditing { percentage = ReadingProgress.percentage(offset, of: session.book?.byteCount ?? 0) }
        }
        .task(id: session.chapter?.startUtf8) {
            session.synchronizeHistory()
            guard let id = session.readingID else { return }
            do {
                let previous = try await session.service.adjacentChapter(id, offset: session.anchor, forward: false)
                let next = try await session.service.adjacentChapter(id, offset: session.anchor, forward: true)
                guard !Task.isCancelled else { return }
                self.previous = previous; self.next = next
            } catch { if !Task.isCancelled { self.error = ReaderMessages.error(error) } }
        }
        .task(id: percentage) {
            guard scrubbing, let id = session.readingID, !session.incomplete else { return }
            do {
                try await Task.sleep(for: .milliseconds(60))
                let target = try await session.service.location(id, percentage: percentage)
                if !Task.isCancelled { preview = target }
            } catch is CancellationError {} catch { if !Task.isCancelled { self.error = ReaderMessages.error(error) } }
        }
    }

    private func enterPercentage() {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let value = Double(normalized), value.isFinite, (0...100).contains(value) else {
            error = String(localized: "请输入 0 到 100 之间的百分比。"); return
        }
        editingPercentage = false; percentage = value; navigate(percentage: value)
    }
    private func navigate(percentage: Double) {
        guard !locating, let id = session.readingID else { return }
        locating = true
        locationTask = Task {
            defer { locating = false }
            do {
                let value = try await session.service.location(id, percentage: percentage)
                guard !session.isLeaving, !Task.isCancelled else { return }
                jump(value.offsetUtf8)
            } catch { self.error = ReaderMessages.error(error) }
        }
    }
    private func jump(_ offset: UInt64) {
        editingPercentage = false; navigateTo(offset)
    }
}

/// Chapter and search browsing share actions and the same temporary history.
struct ReaderBrowseActions: View {
    let session: ReaderSession
    let showsHistory: Bool
    var retainsListeningAppearance = false
    let showHistory: () -> Void
    let perform: (ReaderToolSession.Action) -> Void
    private var returningToSpeech: Bool { retainsListeningAppearance || session.activeListening?.active == true }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                perform(returningToSpeech ? .returnToSpeech : .returnToPreview)
            } label: { Text(returningToSpeech ? "回到朗读处" : "回到刚才").frame(minHeight: 44).contentShape(.rect) }
                .accessibilityIdentifier(returningToSpeech ? "returnToSpeech" : "returnFromBrowse")
            Spacer(minLength: 0)
            if showsHistory {
                Menu {
                    Button("跳转历史", systemImage: "clock", action: showHistory)
                        .disabled(session.history.entries.isEmpty)
                    Button("返回上个位置", systemImage: "arrow.uturn.backward") { moveHistory(-1) }
                        .disabled(session.history.cursor == 0)
                    Button("前进", systemImage: "arrow.uturn.forward") { moveHistory(1) }
                        .disabled(Int(session.history.cursor) + 1 >= session.history.entries.count)
                } label: {
                    Text("历史").font(.caption).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }.accessibilityIdentifier("readingHistoryMenu")
            } else { ThemedDivider().frame(height: 16) }
            Spacer(minLength: 0)
            Button {
                perform(.continueHere)
            } label: { Text("从这里继续读").frame(minHeight: 44).contentShape(.rect) }
                .accessibilityIdentifier("continueFromHere")
        }
        .font(.subheadline).disabled(!retainsListeningAppearance && session.navigating)
        .onAppear { session.synchronizeHistory() }
    }

    private func moveHistory(_ direction: Int) {
        let index = Int(session.history.cursor) + direction
        guard session.history.entries.indices.contains(index) else { return }
        let visit = session.history.entries[index]
        perform(.navigate(.userJump(.init(start: visit.offsetUtf8, placement: .start, historyID: visit.id))))
    }
}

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
                .toolbar { ToolbarItem(placement: .topBarTrailing) {
                    SystemToolbarButton("关闭", role: .close, action: close).labelStyle(.iconOnly)
                        .accessibilityIdentifier("closeReadingHistory")
                } }
        }
    }

    private func historyRow(_ visit: ReadingVisit, ordinal: Int) -> some View {
        let current = session.history.isSelected(visit.id)
        let excerpt = request(for: visit).flatMap { excerpts[$0] }
        let title = visit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapter = title.isEmpty || title == session.book?.title ? nil : title
        let primary = chapter ?? excerpt ?? String(localized: "阅读位置 \(ordinal)")
        let secondary = chapter == nil ? nil : excerpt
        let percentage = session.snapshot?.preparation.isComplete == true && (session.book?.byteCount ?? 0) > 0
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
               lastFrame.frame.sourceStart <= item.offset, item.offset < lastFrame.frame.sourceEnd {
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
    func isSelected(_ id: String) -> Bool {
        entries.indices.contains(Int(cursor)) && entries[Int(cursor)].id == id
    }
}
