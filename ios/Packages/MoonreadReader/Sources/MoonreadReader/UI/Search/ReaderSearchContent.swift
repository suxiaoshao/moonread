import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI
import UIKit

struct ReaderSearchContent: View {
    @Bindable var model: ReaderToolsModel
    let session: ReaderSession
    @Binding var expanded: Bool
    let showsDetails: Bool
    let readyForInput: Bool
    let closeSearch: () -> Void
    let selectTarget: (UInt64, UInt64) -> Void
    let perform: (ReaderToolSession.Action) -> Void
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    private var panelAnimation: Animation { MotionTokens.panel(reduced: reduceMotion) }
    private var activeIndex: Int? {
        guard let range = session.focusRange else { return nil }
        return model.hits.firstIndex { $0.startUtf8 == range.startUtf8 && $0.endUtf8 == range.endUtf8 }
    }

    var body: some View {
        Group {
            if showsDetails {
                ReaderSearchPage(
                    model: model, session: session, expanded: expanded, readyForInput: readyForInput,
                    selectHit: select, collapseSearch: collapse, closeSearch: close)
            } else {
                searchCapsule
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readerSearchPanel")
    }

    private var searchCapsule: some View {
        let hasPreview = session.browseOrigin != nil
        let upperInkOffset: CGFloat = hasPreview ? 5 : 0
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                expandButton(inkOffset: upperInkOffset)
                resultButton("上一个结果", symbol: "chevron.up", id: "previousSearchHit", direction: -1, inkOffset: upperInkOffset)
                    .disabled(session.navigating || (activeIndex ?? 0) == 0)
                resultButton("下一个结果", symbol: "chevron.down", id: "nextSearchHit", direction: 1, inkOffset: upperInkOffset)
                    .disabled(session.navigating || model.hits.isEmpty || (activeIndex.map { $0 + 1 >= model.hits.count } ?? false))
                ReaderToolCloseButton(title: "结束搜索", verticalInkOffset: upperInkOffset, action: close)
                    .accessibilityIdentifier("closeCollapsedSearch")
            }
            if hasPreview {
                ReaderBrowseActions(session: session, verticalInkOffset: -4, perform: perform)
            }
        }
        .padding(.horizontal, LayoutTokens.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchCapsule")
    }

    private func expandButton(inkOffset: CGFloat) -> some View {
        Button {
            withAnimation(panelAnimation) { expanded = true }
        } label: {
            HStack(spacing: 7) {
                if model.searching {
                    LoadingActivity(size: 18, fraction: model.searchProgress, progressLabel: "搜索进度")
                } else {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color(uiColor: theme.accent))
                }
                Text(verbatim: model.query.isEmpty ? String(localized: "搜索这本书") : model.query)
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(verbatim: counter).font(.caption.monospacedDigit())
                    .foregroundStyle(Color(uiColor: theme.secondary))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .offset(y: inkOffset)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开搜索结果")
        .accessibilityValue(
            activeIndex.map { String(localized: "第 \($0 + 1) 处，共 \(model.hits.count) 处") }
                ?? String(localized: "已找到 \(model.hits.count) 处")
        )
        .accessibilityIdentifier("expandSearch")
    }

    private var counter: String {
        if let activeIndex {
            return "\(activeIndex + 1)/\(model.hits.count)"
        }
        return model.query.isEmpty ? "" : model.hits.count.formatted()
    }

    private func resultButton(_ title: LocalizedStringKey, symbol: String, id: String, direction: Int, inkOffset: CGFloat) -> some View {
        Button {
            moveResult(direction)
        } label: {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .offset(y: inkOffset)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func collapse() {
        withAnimation(panelAnimation) { expanded = false }
    }
    private func close() { closeSearch() }
    private func select(_ hit: SearchHit) {
        model.searchListPosition = hit.startUtf8
        selectTarget(hit.startUtf8, hit.endUtf8)
    }
    private func moveResult(_ direction: Int) {
        let index = activeIndex.map { $0 + direction } ?? 0
        guard model.hits.indices.contains(index) else { return }
        let hit = model.hits[index]
        model.searchListPosition = hit.startUtf8
        select(hit)
    }

}
