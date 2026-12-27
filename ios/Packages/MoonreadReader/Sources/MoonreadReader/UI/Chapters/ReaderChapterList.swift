import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

extension EnvironmentValues {
    @Entry var readerTaskReady = true
}

struct ReaderChapterList: View {
    @Bindable var model: ReaderToolsModel
    let session: ReaderSession
    let navigate: (UInt64, UInt64?, ReadingTargetPlacement) -> Void
    @Binding var visibleChapters: Set<UInt64>
    @Binding var chapterVisibilityKnown: Bool
    @Binding var editingOutline: Bool
    let editChapter: (ChapterEditDraft) -> Void
    @Binding var removedChapter: ChapterEntry?
    @FocusState.Binding var chapterFilterFocused: Bool
    let refreshOutline: () async -> Void
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    @State private var visibility = ChapterVisibility()
    @State private var searching = false
    @State private var restore: ChapterViewport.Anchor?
    @Environment(\.readerTaskReady) private var taskReady
    @State private var openingHeight: CGFloat = 0

    private struct Placement: Equatable {
        let height: CGFloat
        let revision: Int
    }

    var body: some View {
        let currentParent =
            !editingOutline && model.chapterFilter.isEmpty
            ? model.chapterSnapshot.first(where: isCurrent)?.parentUtf8 : nil
        ScrollViewReader { proxy in
            List {
                if session.incomplete {
                    HStack {
                        Text("目录准备中").foregroundStyle(Color(uiColor: theme.secondary))
                        Spacer()
                        Button("刷新目录", systemImage: "arrow.clockwise") {
                            Task { await model.refreshChapters() }
                        }.labelStyle(.iconOnly)
                    }.font(.caption).frame(minHeight: LayoutTokens.hit).listRowBackground(Color(uiColor: theme.surface))
                }
                if model.chapterFilter.isEmpty {
                    let groups = outlineGroups
                    let firstGroup = groups.first
                    if firstGroup == nil || firstGroup?.volume != nil {
                        Section {
                            coverRow
                        }
                        .listSectionSpacing(0)
                    }
                    ForEach(groups) { group in
                        Section {
                            if group.volume == nil, group.id == firstGroup?.id {
                                coverRow
                            }
                            // A pinned Section header alone is not a List scroll target.
                            // Leave a zero-height destination in an otherwise empty section.
                            if !editingOutline, let volume = group.volume, group.chapters.isEmpty {
                                Color.clear.frame(height: 0).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                                    .accessibilityHidden(true).id("fold-\(volume.startUtf8)")
                            }
                            if editingOutline, let volume = group.volume { chapterRow(volume) }
                            ForEach(group.chapters, id: \.startUtf8) { chapter in
                                chapterRow(chapter, occludingParent: editingOutline ? nil : group.volume?.startUtf8)
                            }
                        } header: {
                            if !editingOutline, let volume = group.volume {
                                volumeHeader(
                                    volume, firstChild: group.chapters.first?.startUtf8, occludesCurrent: volume.startUtf8 == currentParent)
                            }
                        }
                    }
                } else {
                    ForEach(model.chapters, id: \.startUtf8) { chapter in
                        chapterRow(chapter)
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 0)
            .listSectionSpacing(.custom(LayoutTokens.compact))
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: theme.surface))
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height > 0 ? geometry.containerSize.height : 0
            } action: { _, height in
                if height > 0, openingHeight == 0 || !taskReady { openingHeight = height }
            }
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                visibility.browse.viewport = $0
                chapterVisibilityKnown = $0.height > 0
                publishVisibility()
            }
            .scrollDismissesKeyboard(.interactively)
            .modifier(ChapterSearch(text: Binding(get: { model.chapterFilter }, set: filter), presented: $searching))
            .onChange(of: searching) { _, active in
                if !active { filter("") }
            }
            .searchFocused($chapterFilterFocused)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .onSubmit(of: .search) { chapterFilterFocused = false }
            .accessibilityIdentifier("chapterList")
            .safeAreaInset(edge: .bottom) {
                if let target = returnTarget {
                    Button {
                        chapterFilterFocused = false
                        searching = false
                        restore = nil
                        visibility.browse.reset()
                        if model.chapterFilter.isEmpty, model.chapters.contains(where: { $0.startUtf8 == target }) {
                            withAnimation(reduceMotion ? nil : MotionTokens.panel(reduced: false)) {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        } else {
                            model.showChapter(target)
                        }
                    } label: {
                        Label("回到当前章", systemImage: "scope").font(.subheadline.weight(.medium))
                            .padding(.horizontal, LayoutTokens.content).frame(minHeight: LayoutTokens.hit)
                            .background(Color(uiColor: theme.raised), in: .capsule)
                            .overlay { Capsule().strokeBorder(Color(uiColor: theme.border), lineWidth: LayoutTokens.border) }
                    }
                    .buttonStyle(.plain).foregroundStyle(Color(uiColor: theme.ink))
                    .accessibilityIdentifier("returnToCurrentChapter")
                    .padding(.vertical, LayoutTokens.compact)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let error = model.chapterCoverageError, !editingOutline {
                    Text(verbatim: error).font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                        .padding(.horizontal).padding(.vertical, 6)
                }
            }
            .task(id: model.chapterAccountRevision) {
                if model.chapterAccountRevision != nil { await model.refreshChapters() }
            }
            .task(id: editingOutline ? nil : model.chapterCoverageRequest) {
                model.releaseCoverage()
                if !editingOutline, let request = model.chapterCoverageRequest { await model.observeCoverage(request) }
            }
            .onDisappear {
                visibility.browse.reset()
                restore = nil
                model.releaseCoverage()
            }
            // A cached outline is first laid out at the quick panel's height.
            // Follow the opening sheet only until it accepts input.
            .onChange(of: Placement(height: openingHeight, revision: model.chapterJumpRevision)) {
                guard openingHeight > 0 else { return }
                visibility.browse.reset()
                restore = nil
                if session.showingCover && model.chapterFilter.isEmpty {
                    proxy.scrollTo("reader-cover", anchor: .top)
                } else if let target = model.chapterTarget {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
            .onChange(of: restore) { _, target in
                guard let target else { return }
                restore = nil
                guard target.revision == model.chapterJumpRevision else { return }
                if let offset = target.offset {
                    if model.collapsedVolumes.contains(offset), model.chapterFilter.isEmpty, !editingOutline {
                        proxy.scrollTo("fold-\(offset)", anchor: UnitPoint(x: 0.5, y: target.fraction))
                    } else {
                        proxy.scrollTo(offset, anchor: UnitPoint(x: 0.5, y: target.fraction))
                    }
                } else {
                    proxy.scrollTo("reader-cover", anchor: .top)
                }
            }
            .overlay {
                if model.chapters.isEmpty {
                    if model.loadingChapters {
                        LoadingActivity(fullPage: true, delay: LoadingTiming.inlineDelay)
                    } else {
                        ThemedEmptyState(title: String(localized: "没有找到章节"), symbol: "list.bullet")
                    }
                }
            }
        }
    }

    private func filter(_ value: String) {
        guard value != model.chapterFilter else { return }
        let browse = visibility.browse
        if model.chapterFilter.isEmpty {
            browse.beforeSearch = browse.nearest(revision: model.chapterJumpRevision)
            browse.frames.removeAll(keepingCapacity: true)
        }
        model.filterChapters(value)
        if value.isEmpty {
            restore = browse.beforeSearch?.resolved(in: editingOutline ? model.chapterSnapshot : model.chapters)
            browse.beforeSearch = nil
        } else {
            restore = model.chapters.first.map { .init(offset: $0.startUtf8, fraction: 0, revision: model.chapterJumpRevision) }
        }
    }

    private func toggle(_ offset: UInt64, firstChild: UInt64?) {
        let expanding = model.collapsedVolumes.contains(offset)
        let browse = visibility.browse
        let target = browse.toggle(
            offset, expanding: expanding, revision: model.chapterJumpRevision, firstChild: firstChild)
        model.toggleVolume(offset)
        // An outline refresh can move or remove the saved chapter. Keep the
        // volume in place instead of following a row now in another volume.
        if let target, expanding, !model.chapters.contains(where: { $0.startUtf8 == target.offset && $0.parentUtf8 == offset }) {
            return
        }
        restore = target
    }

    private var coverRow: some View {
        let current = session.showingCover
        return Button {
            chapterFilterFocused = false
            navigate(0, nil, .cover)
        } label: {
            HStack(spacing: LayoutTokens.compact) {
                Text("封面")
                    .font(.body)
                    .fontWeight(current ? .semibold : nil)
                    .foregroundStyle(Color(uiColor: theme.ink))
                Spacer(minLength: LayoutTokens.compact)
                Image(systemName: "book.closed")
                    .font(.footnote)
                    .foregroundStyle(Color(uiColor: theme.secondary))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: LayoutTokens.hit)
            .modifier(ReaderChapterRowSurface(current: current))
        }
        .buttonStyle(.plain)
        .id("reader-cover")
        .modifier(ReaderChapterFrame(tracked: true) { visibility.browse.frames[.cover] = $0 })
        .accessibilityIdentifier("showBookCover")
        .accessibilityAddTraits(current ? .isSelected : [])
        .listRowBackground(Color(uiColor: theme.surface))
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets())
    }

    private struct OutlineGroup: Identifiable {
        let id: UInt64
        let volume: ChapterEntry?
        var chapters: [ChapterEntry]
    }
    /// Presentation only: parent offsets already come from the Rust outline.
    private var outlineGroups: [OutlineGroup] {
        var groups: [OutlineGroup] = []
        for chapter in editingOutline ? model.chapterSnapshot : model.chapters {
            if chapter.level == 0 {
                groups.append(.init(id: chapter.startUtf8, volume: chapter, chapters: []))
            } else if let last = groups.indices.last, groups[last].volume?.startUtf8 == chapter.parentUtf8 {
                groups[last].chapters.append(chapter)
            } else {
                groups.append(.init(id: chapter.startUtf8, volume: nil, chapters: [chapter]))
            }
        }
        return groups
    }
    private var returnTarget: UInt64? {
        guard taskReady, !chapterFilterFocused, chapterVisibilityKnown, !session.showingCover,
            let target = session.chapter?.startUtf8, model.containsChapter(target)
        else { return nil }
        return visibleChapters.contains(target) ? nil : target
    }
    private func removeChapter(_ chapter: ChapterEntry) {
        guard let id = session.readingID else { return }
        Task {
            do {
                try await session.service.correctChapter(
                    id, offset: chapter.startUtf8, title: chapter.title, level: chapter.level, excluded: true)
                removedChapter = chapter
                await refreshOutline()
            } catch { model.error = ReaderMessages.error(error) }
        }
    }
    @ViewBuilder private func chapterActions(_ chapter: ChapterEntry) -> some View {
        Button("从这里阅读", systemImage: "book") { navigate(chapter.startUtf8, nil, .start) }
        if !session.incomplete {
            Button("编辑目录项", systemImage: "pencil") {
                editChapter(ChapterEditDraft(start: chapter.startUtf8, title: chapter.title, level: chapter.level))
            }
            Button("从目录移除", systemImage: "trash", role: .destructive) { removeChapter(chapter) }
        }
    }
    private func chapterRow(_ chapter: ChapterEntry, occludingParent: UInt64? = nil) -> some View {
        let current = isCurrent(chapter)
        let browsing = model.chapterFilter.isEmpty
        return ReaderChapterRow(
            chapter: model.chapterWithCoverage(chapter), current: current,
            showsCoverage: model.chapterCoverageReady
        ) {
            chapterFilterFocused = false
            if editingOutline {
                editChapter(ChapterEditDraft(start: chapter.startUtf8, title: chapter.title, level: chapter.level))
            } else if chapter.level == 0, model.volumeHasChapters(chapter.startUtf8) {
                model.toggleVolume(chapter.startUtf8)
            } else {
                navigate(chapter.startUtf8, nil, .start)
            }
        } actions: {
            chapterActions(chapter)
        }
        .modifier(
            ReaderChapterFrame(tracked: browsing || current) { frame in
                if browsing {
                    visibility.browse.frames[.chapter(chapter.startUtf8, occludingParent)] = frame
                }
                if current { reportChapterFrame(frame, for: chapter, occludingParent: occludingParent) }
            }
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color(uiColor: theme.surface))
        .listRowSeparator(.hidden)
    }

    private func isCurrent(_ chapter: ChapterEntry) -> Bool {
        !session.showingCover && session.chapter?.startUtf8 == chapter.startUtf8
    }

    private func volumeHeader(_ volume: ChapterEntry, firstChild: UInt64?, occludesCurrent: Bool) -> some View {
        let current = isCurrent(volume)
        let canFold = model.volumeHasChapters(volume.startUtf8)
        let expanded = !model.collapsedVolumes.contains(volume.startUtf8)
        return Button {
            if canFold {
                toggle(volume.startUtf8, firstChild: firstChild)
            } else {
                chapterFilterFocused = false
                navigate(volume.startUtf8, nil, .start)
            }
        } label: {
            HStack(spacing: LayoutTokens.control) {
                ReaderChapterLabel(title: Text(verbatim: volume.title), titleFont: .headline, current: current)
                Spacer(minLength: LayoutTokens.control)
                if canFold {
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(uiColor: theme.secondary))
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: LayoutTokens.hit)
            .modifier(ReaderChapterRowSurface(current: current))
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .background(Color(uiColor: theme.surface))
        .id(volume.startUtf8)
        .contextMenu { chapterActions(volume) }
        .accessibilityLabel(Text(verbatim: volume.title))
        .accessibilityValue(canFold ? (expanded ? Text("已展开") : Text("已收起")) : Text(verbatim: ""))
        .accessibilityAddTraits(current ? [.isHeader, .isSelected] : .isHeader)
        .accessibilityIdentifier("volume-\(volume.startUtf8)")
        .modifier(
            ReaderChapterFrame(tracked: true) { frame in
                visibility.browse.frames[.volume(volume.startUtf8)] = frame
                if current { reportChapterFrame(frame, for: volume, occludingParent: nil) }
                if occludesCurrent || visibility.header?.offset == volume.startUtf8 {
                    visibility.header = frame.map { .init(offset: volume.startUtf8, rect: $0) }
                    publishVisibility()
                }
            }
        )
        .listRowInsets(EdgeInsets())
    }

    // Publish only the current chapter’s visibility to the sheet.
    private final class ChapterVisibility {
        struct Frame {
            let offset: UInt64
            let rect: CGRect
        }

        let browse = ChapterViewport()
        var item: Frame?
        var parent: UInt64?
        var header: Frame?
    }

    private func reportChapterFrame(_ frame: CGRect?, for chapter: ChapterEntry, occludingParent: UInt64?) {
        if let frame {
            guard isCurrent(chapter) else { return }
            visibility.item = .init(offset: chapter.startUtf8, rect: frame)
            visibility.parent = occludingParent
        } else if visibility.item?.offset == chapter.startUtf8 {
            visibility.item = nil
        }
        publishVisibility()
    }

    private func publishVisibility() {
        var next: Set<UInt64> = []
        if !session.showingCover, let item = visibility.item, item.offset == session.chapter?.startUtf8 {
            let top = max(item.rect.minY, visibility.browse.viewport.minY)
            let bottom = min(item.rect.maxY, visibility.browse.viewport.maxY)
            let covered =
                visibility.header.flatMap { header in
                    header.offset == visibility.parent
                        ? max(0, min(bottom, header.rect.maxY) - max(top, header.rect.minY)) : nil
                } ?? 0
            if item.rect.height > 0, bottom - top - covered >= item.rect.height * 0.6 { next.insert(item.offset) }
        }
        if next != visibleChapters { visibleChapters = next }
    }
}

private struct ChapterSearch: ViewModifier {
    @Binding var text: String
    @Binding var presented: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.searchable(text: $text, isPresented: $presented, prompt: "查找章节")
                .searchToolbarBehavior(.minimize)
        } else {
            content.searchable(
                text: $text, isPresented: $presented, placement: .navigationBarDrawer(displayMode: .always), prompt: "查找章节")
        }
    }
}

// Kept only while the directory is open. Geometry from mounted rows is not observable:
// scrolling never invalidates the list to maintain a browsing position.
final class ChapterViewport {
    enum Item: Hashable {
        case cover, volume(UInt64), chapter(UInt64, UInt64?)
        var offset: UInt64? {
            switch self {
            case .cover: nil
            case .volume(let offset), .chapter(let offset, _): offset
            }
        }
    }
    struct Anchor: Equatable {
        var offset: UInt64?
        var fraction: CGFloat
        var revision: Int

        func resolved(in entries: [ChapterEntry]) -> Self {
            guard let offset else { return self }
            func distance(_ entry: ChapterEntry) -> UInt64 {
                let other = entry.startUtf8
                return other > offset ? other - offset : offset - other
            }
            let closest = entries.min { distance($0) < distance($1) }
            return Self(offset: closest?.startUtf8, fraction: fraction, revision: revision)
        }
    }
    var frames: [Item: CGRect] = [:]
    var viewport = CGRect.zero
    var beforeSearch: Anchor?
    private var volumes: [UInt64: Anchor] = [:]

    func reset() {
        beforeSearch = nil
        volumes.removeAll()
    }

    func nearest(in volume: UInt64? = nil, revision: Int) -> Anchor? {
        let rows = frames.filter { item, rect in
            var top = viewport.minY
            if case .chapter(_, let parent) = item {
                if let volume, parent != volume { return false }
                if let parent { top = max(top, frames[.volume(parent)]?.maxY ?? 0) }
            } else if volume != nil {
                return false
            }
            return rect.height > 0 && rect.midY > top && rect.midY < viewport.maxY
        }
        guard let row = rows.min(by: { abs($0.value.midY - viewport.midY) < abs($1.value.midY - viewport.midY) }) else { return nil }
        return anchor(row.key, row.value, revision)
    }

    private func anchor(_ item: Item, _ rect: CGRect, _ revision: Int) -> Anchor {
        let fraction = (rect.minY - viewport.minY) / max(1, viewport.height - rect.height)
        return Anchor(offset: item.offset, fraction: max(0, min(1, fraction)), revision: revision)
    }

    func toggle(_ offset: UInt64, expanding: Bool, revision: Int, firstChild: UInt64? = nil) -> Anchor? {
        if expanding, let previous = volumes.removeValue(forKey: offset) { return previous }
        guard let rect = frames[.volume(offset)] else { return nil }
        // In-flow headers already stay in place as their rows change below them.
        guard !expanding, rect.minY <= viewport.minY + 1, let row = nearest(in: offset, revision: revision) else { return nil }
        if let firstChild, let first = frames[.chapter(firstChild, offset)], first.minY >= rect.maxY - 1 { return nil }
        volumes[offset] = row
        return Anchor(offset: offset, fraction: 0, revision: revision)
    }
}
