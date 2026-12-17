import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

struct ReaderProgressControls: View {
    // The floating sheet scales its contents down. Leave room for a 44 pt hit target on screen.
    private static let chapterHitSize: CGFloat = 48
    @Bindable var session: ReaderSession
    let usesTightLayout: Bool
    let navigateTo: (UInt64) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
            if usesTightLayout && !dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        chapterTitle.frame(minWidth: 96, idealWidth: 120, maxWidth: 156, alignment: .leading)
                        previousChapter.font(.caption).fixedSize()
                        if session.incomplete {
                            Spacer()
                        } else {
                            progressSlider.frame(minWidth: 3 * Self.chapterHitSize, maxWidth: .infinity)
                        }
                        nextChapter.font(.caption).fixedSize()
                        percentageControls
                    }
                    .font(.subheadline)
                    stackedProgress
                }
            } else {
                stackedProgress
            }
            if let error { Text(error).font(.caption).foregroundStyle(Color(uiColor: theme.destructive)) }
        }
        .padding(.horizontal, LayoutTokens.page)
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
                self.previous = previous
                self.next = next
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

    private var stackedProgress: some View {
        VStack(spacing: 0) {
            progressHeading
            chapterNavigation
        }
    }

    @ViewBuilder private var progressHeading: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    chapterTitle.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    percentageControls
                }
                VStack(alignment: .leading, spacing: 4) {
                    chapterTitle
                    percentageControls
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
        } else {
            HStack(spacing: 12) {
                chapterTitle
                Spacer(minLength: 0)
                percentageControls
            }
            .font(.subheadline)
        }
    }

    private var chapterTitle: some View {
        Text(
            scrubbing
                ? (preview?.chapter?.title ?? session.chapter?.title ?? "") : (session.chapter?.title ?? session.book?.title ?? "")
        )
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        .foregroundStyle(Color(uiColor: theme.ink))
        .accessibilityIdentifier("readingChapterTitle")
    }

    @ViewBuilder private var percentageControls: some View {
        if locating || !session.incomplete {
            HStack(spacing: 4) {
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
                            .contentShape(.rect).keyboardInputRegion()
                            .accessibilityIdentifier("confirmReadingPercentage")
                    } else {
                        Button {
                            input = String(format: "%.1f", percentage)
                            isEditing = true
                        } label: {
                            Text(percentage / 100, format: .percent.precision(.fractionLength(1)))
                                .monospacedDigit()
                                .padding(.horizontal, LayoutTokens.compact).padding(.vertical, 4)
                                .background(Color(uiColor: theme.input), in: .capsule)
                                .frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit, alignment: .trailing)
                                .contentShape(.rect)
                        }.buttonStyle(.plain).foregroundStyle(Color(uiColor: theme.ink))
                            .keyboardInputRegion().accessibilityIdentifier("editReadingPercentage")
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder private var chapterNavigation: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 4) {
                    if !session.incomplete { progressSlider }
                    HStack(spacing: 12) {
                        previousChapter
                        Spacer(minLength: 0)
                        nextChapter
                    }
                }
            } else {
                HStack(spacing: 12) {
                    previousChapter
                    if session.incomplete { Spacer() } else { progressSlider }
                    nextChapter
                }
            }
        }
        .font(.caption)
    }

    private var progressSlider: some View {
        Slider(
            value: $percentage, in: 0...100,
            onEditingChanged: { editing in
                scrubbing = editing
                if !editing { navigate(percentage: percentage) }
            }
        ) { Text("阅读进度") }.accessibilityIdentifier("readingPositionSlider")
    }

    private var previousChapter: some View {
        Button {
            if let previous { jump(previous.startUtf8) }
        } label: {
            Text("上一章")
                .frame(minWidth: Self.chapterHitSize, minHeight: Self.chapterHitSize, alignment: .leading)
                .contentShape(.rect)
        }.disabled(previous == nil).accessibilityIdentifier("previousChapter")
    }

    private var nextChapter: some View {
        Button {
            if let next { jump(next.startUtf8) }
        } label: {
            Text("下一章")
                .frame(minWidth: Self.chapterHitSize, minHeight: Self.chapterHitSize, alignment: .trailing)
                .contentShape(.rect)
        }.disabled(next == nil).accessibilityIdentifier("nextChapter")
    }

    private func enterPercentage() {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(
            of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let value = Double(normalized), value.isFinite, (0...100).contains(value) else {
            error = String(localized: "请输入 0 到 100 之间的百分比。")
            return
        }
        editingPercentage = false
        percentage = value
        navigate(percentage: value)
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
        editingPercentage = false
        navigateTo(offset)
    }
}

/// Chapter and search browsing share the same return and resume actions.
struct ReaderBrowseActions: View {
    let session: ReaderSession
    let perform: (ReaderToolSession.Action) -> Void
    @Environment(\.theme) private var theme
    private var actionColor: Color { Color(uiColor: theme.accent) }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                perform(.returnToPreview)
            } label: {
                Label("回到刚才", systemImage: "arrow.uturn.backward")
                    .foregroundStyle(actionColor)
                    .frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit, alignment: .leading).contentShape(.rect)
            }
            .accessibilityIdentifier("returnFromBrowse")
            Spacer(minLength: 0)
            Button {
                perform(.continueHere)
            } label: {
                Text("从这里读").foregroundStyle(actionColor)
                    .frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit, alignment: .trailing).contentShape(.rect)
            }
            .accessibilityIdentifier("continueFromHere")
        }
        .buttonStyle(.plain).font(.subheadline)
        .disabled(session.navigating)
        .onAppear { session.synchronizeHistory() }
    }
}
