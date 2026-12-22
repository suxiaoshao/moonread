import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI
import UIKit

struct ReaderTaskContent: View {
    let host: ReaderPageHost
    let visit: ReaderToolVisit?
    let session: ReaderSession
    let tools: ReaderToolsModel
    let toolSession: ReaderToolSession
    let locatingInChapters: Bool
    @Binding var aiConversationID: String?
    let openingIsActive: () -> Bool
    let closeTask: () -> Void
    let measureAnnotations: (ReaderAnnotationPanelSize) -> Void
    let navigate: (UInt64, UInt64?, ReadingTargetPlacement, String?) -> Void
    let edit: (ReaderMark) -> Void
    let editorClosed: () -> Void

    var body: some View { taskContent.modifier(SystemReadingConfirmation()) }

    @ViewBuilder private var taskContent: some View {
        switch visit?.route {
        case .ai(let context) where host.aiAvailable:
            host.aiPage(
                .init(
                    context: context, selected: $aiConversationID, close: closeTask,
                    openingIsActive: openingIsActive,
                    isOpenBook: { entry in
                        if let sha = session.book?.readingKey.formalSHA256 { return entry.readingKey == sha }
                        return session.readingID.map { entry.bookId == $0 } ?? false
                    },
                    preview: { sha, start, end in
                        guard openingIsActive(), let visit else { return false }
                        return toolSession.previewReference(visit: visit.id, sha: sha, start: start, end: end)
                    }))
        case .note(let model), .library(.note(_, let model)):
            NoteEditor(model: model, close: closeTask)
        case .annotations(_, .some(let model)):
            NoteEditor(model: model, close: { session.editor = nil })
        case .annotations(let ids, nil):
            ReaderAnnotationDetails(ids: ids, session: session, tools: tools, close: closeTask, onMeasure: measureAnnotations)
        case .history:
            ReaderHistorySheet(session: session, navigate: { navigate($0, nil, .start, $1) }, close: closeTask)
        case .chapter(let editor):
            if case let .chapter(draft) = editor.payload, let id = session.readingID {
                NavigationStack {
                    ChapterEditor(bookID: id, draft: draft, service: session.service) {
                        await session.refreshOutline()
                        closeTask()
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            SystemToolbarButton("取消", role: .cancel, action: closeTask)
                        }
                    }
                }
            }
        case .library:
            ReaderLibrarySheet(
                model: tools, session: session, navigate: { navigate($0, $1, $2, nil) },
                edit: edit, close: closeTask, editing: toolSession.libraryEditing,
                locatingInChapters: locatingInChapters, editorClosed: editorClosed
            )
            .disabled(session.navigating)
        default:
            EmptyView()
        }
    }
}
