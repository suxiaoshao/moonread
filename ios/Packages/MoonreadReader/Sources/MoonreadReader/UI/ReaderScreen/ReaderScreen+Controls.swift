import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI
import TipKit
import UIKit

extension ReaderPage {
    var undoCapsule: some View {
        ReaderUndoAction(session: readerSession, tools: readerTools)
            .alert("阅读遇到问题", isPresented: Binding(get: { readerTools.error != nil }, set: { if !$0 { readerTools.error = nil } })) {
                Button("知道了", role: .cancel) { readerTools.error = nil }
            } message: {
                Text(readerTools.error ?? "")
            }
    }

    func browsePanel(_ snapshot: ReaderRenderSnapshot) -> some View {
        ReaderBrowseActions(
            session: readerSession,
            perform: { sendTool($0, from: snapshot.context) }
        )
        .padding(.horizontal, LayoutTokens.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readerBrowsePanel")
    }

    func searchContent(_ snapshot: ReaderRenderSnapshot, details: Bool, readyForInput: Bool = false) -> some View {
        let context = snapshot.context
        return ReaderSearchContent(
            model: readerTools, session: readerSession,
            expanded: Binding(get: { snapshot.expanded }, set: { sendTool($0 ? .expand : .collapse, from: context) }),
            showsDetails: details, readyForInput: readyForInput,
            closeSearch: { sendTool(.endSearch, from: context) },
            selectTarget: { start, end in navigate(start, end: end, placement: .context, obstruction: readerDockHeight, from: context) },
            perform: { sendTool($0, from: context) })
    }

    func continuationContent(_ message: String, from context: ReaderActionContext? = nil) -> some View {
        ReadingContinuationContent(
            message: message, busy: readerSession.navigating,
            accept: {
                Task {
                    if await readerSession.acceptSyncedContinuation(), let context {
                        sendTool(.hideChrome, from: context)
                    }
                }
            }, stay: { readerSession.stayAtLocalPosition() })
    }

    func bottomControls(_ snapshot: ReaderRenderSnapshot, tight: Bool) -> some View {
        let context = snapshot.context
        return ReaderToolRow(tight: tight) {
            toolButton("目录", symbol: "list.bullet", id: "showChapters") {
                sendTool(.open(.library(.listing(.chapters))), from: context)
            }
            toolButton("搜索", symbol: "magnifyingglass", id: "showSearch") { sendTool(.openSearch, from: context) }
            toolButton("设置", symbol: "textformat.size", id: "readingSettings", selected: snapshot.compact == .settings) {
                sendTool(.quick(.settings), from: context)
            }
            toolButton("更多", symbol: "ellipsis", id: "readerMore", selected: snapshot.compact == .more) {
                sendTool(.quick(.more), from: context)
            }
        }
        .labelStyle(ReaderToolLabelStyle(tight: tight))
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readerBottomControls")
    }

    private func toolButton(
        _ title: LocalizedStringKey, symbol: String, id: String, selected: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .foregroundStyle(Color(uiColor: selected ? theme.accent : theme.ink))
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        }.accessibilityIdentifier(id).accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 更多 replaces the dock content like quick settings. Its actions use the same
    /// label style, columns and targets as the tools below; at accessibility sizes the
    /// same labels stack as rows so they stay readable.
    func moreContent(_ snapshot: ReaderRenderSnapshot, tight: Bool) -> some View {
        let context = snapshot.context
        return ReaderMoreContent(
            tight: tight, session: readerSession,
            openList: { sendTool(.openMoreList($0), from: context) },
            showDetails: { openBookDetails(from: context) },
            automaticReading: { sendTool(.openAutomatic, from: context) },
            listening: { sendTool(.openListening, from: context) },
            changeEncoding: { sendTool(.encode($0), from: context) })
    }

    func automaticContent(_ automatic: ReaderAutoReading, snapshot: ReaderRenderSnapshot, expanded: Bool) -> some View {
        let context = snapshot.context
        return ReaderAutoReadingContent(
            state: automatic, mode: readerSession.settings?.mode ?? .scroll,
            speed: Binding(
                get: { readerSession.settings?.autoReadingSpeed ?? autoReadingControl().defaultValue },
                set: { value in
                    guard var settings = readerSession.settings else { return }
                    settings.autoReadingSpeed = value
                    readerSession.updateSettings(settings)
                }), expanded: expanded, collapse: { sendTool(.collapse, from: context) },
            close: { sendTool(.hideAccessory, from: context) },
            canStart: readerSession.opening.phase == .reading && readerSession.window != nil && !readerSession.showingCover
                && !readerSession.isLoading && !readerSession.navigating && readerSession.error == nil,
            start: { sendTool(.startAutomatic, from: context) }, end: { sendTool(.endAutomatic, from: context) },
            retry: {
                automatic.retrying()
                readerSession.retryPreparation()
                readerSession.viewportAccess.controller?.requestedFrontiers.reset()
                readerSession.viewportAccess.controller?.requestMore(.forward)
            }
        )
        .accessibilityAction(named: Text("展开自动阅读")) { sendTool(.expand, from: context) }
    }

}
