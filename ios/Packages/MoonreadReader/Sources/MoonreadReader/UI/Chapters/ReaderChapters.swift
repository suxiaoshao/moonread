import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

@MainActor @Observable final class ChapterEditDraft: Identifiable, Hashable {
    nonisolated let id = UUID()
    let start: UInt64
    var title: String
    var level: UInt32
    private let baselineTitle: String
    private let baselineLevel: UInt32
    let creating: Bool
    private(set) var saved = false
    var hasUnsavedChanges: Bool { !saving && !saved && (creating || title != baselineTitle || level != baselineLevel) }
    func markSaved() { saved = true }
    var saving = false
    var error: String?
    init(start: UInt64, title: String, level: UInt32, creating: Bool = false) {
        self.start = start
        self.title = title
        self.level = level
        baselineTitle = title
        baselineLevel = level
        self.creating = creating
    }
    nonisolated static func == (lhs: ChapterEditDraft, rhs: ChapterEditDraft) -> Bool { lhs.id == rhs.id }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct ChapterEditor: View {
    let bookID: String
    let service: any ReaderDataAccess
    @Bindable var draft: ChapterEditDraft
    let saved: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool
    init(bookID: String, draft: ChapterEditDraft, service: any ReaderDataAccess, saved: @escaping () async -> Void) {
        self.bookID = bookID
        self.draft = draft
        self.service = service
        self.saved = saved
    }
    private var fields: some View {
        Form {
            Section {
                TextField("章节名称", text: $draft.title, axis: .vertical).focused($focused)
                    .keyboardInputRegion().accessibilityIdentifier("chapterEditTitle")
                Picker("层级", selection: $draft.level) {
                    Text("章").tag(UInt32(1))
                    Text("卷").tag(UInt32(0))
                }.pickerStyle(.segmented).accessibilityIdentifier("chapterEditLevel")
            }.listRowBackground(Color(uiColor: theme.surface))
        }
        .disabled(draft.saving)
        .themedPage().dismissKeyboardOnOutsideTap($focused)
    }
    var body: some View {
        fields.navigationTitle("编辑目录项").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { saveButton } }
            .modifier(SystemReadingConfirmation(editor: true))
            .onAppear { focused = true }
            .alert("暂时无法完成", isPresented: Binding(get: { draft.error != nil }, set: { if !$0 { draft.error = nil } })) {
                Button("知道了", role: .cancel) { draft.error = nil }
            } message: {
                Text(draft.error ?? "")
            }
    }
    private var saveButton: some View {
        SystemToolbarButton("保存章节", role: .confirm) { save() }
            .disabled(draft.saving || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("saveChapterEdit")
    }
    private func finish() { dismiss() }
    private func save() {
        guard !draft.saving else { return }
        draft.saving = true
        Task {
            defer { draft.saving = false }
            do {
                try await service.correctChapter(bookID, offset: draft.start, title: draft.title, level: draft.level)
                draft.markSaved()
                focused = false
                await saved()
                finish()
            } catch { draft.error = ReaderMessages.error(error) }
        }
    }
}

@MainActor @Observable final class ChapterRebuildModel {
    let bookID: String
    private(set) var job: (any ChapterRebuildJob)?
    var progress: ChapterRebuildProgress?
    var headings: [ChapterInfo] = []
    var applying = false
    private(set) var invalid = false
    #if DEBUG
        @ObservationIgnored private var fixtureApplyFailure = true
    #endif
    var rebuildError: String?
    var actionError: String?
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    private var started = false
    var canApply: Bool { job != nil && progress?.done == true && progress?.cancelled != true && !invalid && !applying }
    @ObservationIgnored private let start: @MainActor (String) async throws -> any ChapterRebuildJob
    @ObservationIgnored private let advance: @MainActor (any ChapterRebuildJob) async throws -> ChapterRebuildProgress
    @ObservationIgnored private let preview: @MainActor (any ChapterRebuildJob) async throws -> [ChapterInfo]
    @ObservationIgnored private let commit: @MainActor (any ChapterRebuildJob) async throws -> Void
    init(
        bookID: String, reader: any ReaderDataAccess,
        start: (@MainActor (String) async throws -> any ChapterRebuildJob)? = nil,
        advance: (@MainActor (any ChapterRebuildJob) async throws -> ChapterRebuildProgress)? = nil,
        preview: (@MainActor (any ChapterRebuildJob) async throws -> [ChapterInfo])? = nil,
        commit: (@MainActor (any ChapterRebuildJob) async throws -> Void)? = nil
    ) {
        self.bookID = bookID
        self.start = start ?? { try await reader.rebuildChapters($0) }
        self.advance = advance ?? { try await reader.advanceRebuild($0) }
        self.preview = preview ?? { try await reader.rebuildPreview($0) }
        self.commit = commit ?? { try await reader.applyRebuild($0) }
    }
    func load() async {
        guard !started, !invalid else { return }
        started = true
        do {
            let value = try await start(bookID)
            guard !invalid, !Task.isCancelled else {
                value.cancel()
                return
            }
            job = value
            while !Task.isCancelled {
                let result = try await advance(value)
                guard !Task.isCancelled else {
                    cancel()
                    return
                }
                if result.cancelled {
                    invalid = true
                    return
                }
                if result.done {
                    do {
                        let rows = try await preview(value)
                        guard !invalid, !Task.isCancelled else {
                            cancel()
                            return
                        }
                        headings = rows
                    } catch is CancellationError {
                        cancel()
                        return
                    } catch {
                        guard !invalid, !Task.isCancelled else {
                            cancel()
                            return
                        }
                        actionError = ReaderMessages.error(error)
                    }
                    progress = result
                    return
                }
                headings.append(contentsOf: result.newHeadings)
                progress = result
                try await Task.sleep(for: .milliseconds(15))
            }
            cancel()
        } catch is CancellationError { cancel() } catch {
            invalid = true
            rebuildError = ReaderMessages.error(error)
        }
    }
    func startIfNeeded() {
        guard loadingTask == nil, !started, !invalid else { return }
        loadingTask = Task { await load() }
    }
    func cancel() {
        invalid = true
        loadingTask?.cancel()
        loadingTask = nil
        job?.cancel()
    }
    func apply(launchEnvironment: LaunchEnvironment = .production) async -> Bool {
        guard canApply, let job else { return false }
        applying = true
        actionError = nil
        defer { applying = false }
        do {
            #if DEBUG
                if fixtureApplyFailure && launchEnvironment.uiTesting && launchEnvironment.sessionArgumentPresent
                    && launchEnvironment.has(.chapterPreviewError)
                {
                    fixtureApplyFailure = false
                    throw CocoaError(.fileWriteUnknown)
                }
            #endif
            try await commit(job)
            return true
        } catch {
            if let error = ReaderError(bridging: error), [.Paused, .SourceChanged, .NotFound].contains(error) { invalid = true }
            actionError = ReaderMessages.error(error)
            return false
        }
    }
}

struct ChapterRebuildView: View {
    @Environment(\.launchEnvironment) private var launchEnvironment
    let applied: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Bindable var model: ChapterRebuildModel
    init(model: ChapterRebuildModel, applied: @escaping () async -> Void) {
        self.model = model
        self.applied = applied
    }
    private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if model.progress?.done != true && model.rebuildError == nil {
                    LoadingActivity(size: 28, fraction: model.progress?.fraction)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if model.applying {
                        InlineTaskProgress(title: Text("正在应用目录")).font(.headline)
                    } else {
                        Text(model.rebuildError != nil ? "识别未完成" : (model.progress?.done == true ? "识别完成" : "正在识别目录")).font(.headline)
                    }
                    Text("已识别 \(Int(model.progress?.count ?? 0)) 章").monospacedDigit().foregroundStyle(Color(uiColor: theme.secondary))
                }
            }
            if let error = model.rebuildError ?? model.actionError {
                Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(Color(uiColor: theme.destructive))
                    .accessibilityIdentifier("chapterRebuildError")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, LayoutTokens.content + LayoutTokens.compact)
        .padding(.vertical, LayoutTokens.compact)
    }
    private var fields: some View {
        List {
            Section {
                ForEach(model.headings, id: \.startUtf8) { heading in
                    Text(heading.title).font(heading.level == 0 ? .headline : .body)
                        .padding(.leading, heading.level == 0 ? 0 : 12).listRowBackground(Color(uiColor: theme.surface))
                        .listRowSeparatorTint(Color(uiColor: theme.separator))
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 0, for: .scrollContent)
    }
    var body: some View {
        VStack(spacing: 0) {
            status
            fields
        }
        .themedPage()
        .navigationTitle("目录预览").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { applyButton } }
        .onAppear { model.startIfNeeded() }
    }
    private var applyButton: some View {
        SystemToolbarButton("应用目录", role: .confirm) {
            Task {
                if await model.apply(launchEnvironment: launchEnvironment) {
                    await applied()
                    finish()
                }
            }
        }.disabled(!model.canApply).accessibilityIdentifier("applyChapterRebuild")
    }
    private func finish() { dismiss() }

}
