import CryptoKit
import MoonreadCoreBindings
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadReader

final class AnnotationEditingReaderIntegrationTests: ReaderIntegrationFixture {
    // A selection creates its own note. Detail edits, deletion and undo each target one saved ID.
    @MainActor
    func testSelectionAndSingleAnnotationEditingPreserveOverlappingMarks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try makeReaderIndexFixture(at: root)
        let service = AppDataService(core: core)
        let book = try core.prepareSample()
        let session = ReaderSession(service: service)
        await session.open(.book(book.id))
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in session.window != nil }, object: nil)
        await fulfillment(of: [ready], timeout: 5)
        let source = try XCTUnwrap(session.window.map { ReadingText($0).text })
        func offset(_ n: Int) -> UInt64 { UInt64(source.prefix(n).utf8.count) }
        let rightEdit = try await service.reader.prepareAnnotation(book.id, start: offset(8), end: offset(12))
        _ = try await service.reader.saveNote(rightEdit, text: "Second comment")
        let leftEdit = try await service.reader.prepareAnnotation(book.id, start: offset(1), end: offset(5))
        let left = try await service.reader.saveNote(leftEdit, text: "First comment")
        let position = session.anchor
        session.selectText(start: offset(4), end: offset(9), action: .comment)
        let opened = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in session.editor != nil }, object: nil)
        await fulfillment(of: [opened], timeout: 5)
        let edit = try XCTUnwrap(session.editor)
        XCTAssertEqual(edit.note, "")
        XCTAssertEqual(edit.startUtf8, offset(4))
        XCTAssertEqual(edit.endUtf8, offset(9))
        let draft = try XCTUnwrap(session.noteEditorModel)
        XCTAssertTrue(draft.hasUnsavedChanges)
        draft.text = "Exact selection"
        let write = try XCTUnwrap(draft.beginCommit())
        XCTAssertTrue(draft.saving, "Save admission is synchronous before task scheduling")
        let saved = await write.value
        XCTAssertTrue(saved)
        XCTAssertFalse(draft.hasUnsavedChanges)
        session.editor = nil

        let window = try await service.reader.annotationWindow(book.id, start: offset(4), end: offset(5))
        XCTAssertEqual(Set(window.marks.map(\.note)), ["First comment", "Exact selection"])
        try session.openAnnotation(left, shown: window.candidates)
        let existing = try XCTUnwrap(session.noteEditorModel)
        XCTAssertFalse(existing.hasUnsavedChanges)
        await existing.loadConflicts()
        XCTAssertTrue(existing.conflicts.isEmpty)
        existing.text = "Edited one"
        XCTAssertTrue(existing.hasUnsavedChanges)
        let edited = await existing.commit()
        XCTAssertTrue(edited)
        session.editor = nil

        let updated = try await service.reader.annotationWindow(book.id, start: offset(4), end: offset(5))
        let tools = session.toolsSession.tools
        var unreadable = updated.candidates
        unreadable.unknownMarks = true
        let rejected = await tools.delete([left.id], expected: unreadable)
        XCTAssertFalse(rejected)
        XCTAssertNotNil(tools.error)
        XCTAssertNil(tools.deletedIDs)
        let deleted = await tools.delete([left.id], expected: updated.candidates)
        XCTAssertTrue(deleted)
        XCTAssertNil(tools.error)
        XCTAssertEqual(tools.deletedIDs, [left.id])
        let remaining = try await service.reader.marks(book.id, kind: .annotation, offset: 0).items
        XCTAssertEqual(Set(remaining.map(\.note)), ["Second comment", "Exact selection"])
        await tools.undoDelete()
        let restored = try await service.reader.mark(left.id)
        XCTAssertEqual(restored.note, "Edited one")
        XCTAssertEqual(restored.endUtf8, offset(5))
        XCTAssertEqual(session.anchor, position)
        await session.leave().value
    }
}

final class AnnotationEditingApplicationStateTests: ApplicationStateFixture {
    // S443: 撤销仅在仍可见的有效期可用，取消的旧计时器不能清新撤销；假 clock 显式推进。
    func testUndoCountsOnlyVisibleTimeAndRejectsCancelledOldTimer() async {
        let clock = ManualTestClock()
        let tools = ReaderToolsModel(
            service: AppDataService.shared.reader,
            uptime: { .seconds(clock.now.timeIntervalSince1970 - 1_800_000_000) },
            sleep: { duration in
                let value = duration.components
                try await clock.sleep(Double(value.seconds) + Double(value.attoseconds) / 1e18)
            })
        tools.deletedIDs = ["mark"]
        tools.setUndoVisible(true)
        await awaitState { clock.pendingSleeps == 1 }
        clock.advance(2)
        tools.setUndoVisible(false)
        clock.advance(100)
        XCTAssertEqual(tools.deletedIDs, ["mark"])
        tools.setUndoVisible(true)
        await awaitState { clock.pendingSleeps == 1 }
        clock.advance(3)
        XCTAssertEqual(tools.deletedIDs, ["mark"])
        clock.advance(1)
        await awaitState { tools.deletedIDs == nil }
        XCTAssertNil(tools.deletedIDs)
    }
}

final class AnnotationEditingUserDataTests: UserDataFixture {
    // S472: 编辑器读取完整冲突并在远端更新后撤销旧选择；关闭不提交，重新明确选择才能写入。
    @MainActor func testEditorLoadsEntireMergeAndInvalidatesChoiceOnRemoteArrival() async throws {
        let (root, service, book, store) = try await editorFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults(suiteName: "Review-\(root.lastPathComponent)")?.removePersistentDomain(
                forName: "Review-\(root.lastPathComponent)")
        }
        let a = candidate("a", content: content("first", start: 0, end: 10))
        let b = candidate("b", content: content("A", start: 8, end: 20))
        let c = candidate("c", content: content("B", start: 8, end: 20))
        let d = candidate("d", content: content("third", start: 18, end: 30))
        for (mark, value) in [("a", a), ("b", b), ("b", c), ("c", d)] {
            try store.seedAnnotation(key: book.fixtureSHA256, mark: mark, candidate: value)
        }
        let edit = try await service.reader.prepareAnnotation(book.id, start: 0, end: 2)
        XCTAssertEqual(Set(edit.baselines.keys), ["a", "b", "c"])
        let model = NoteEditorModel(edit: edit, service: service.reader)
        await model.loadConflicts()
        XCTAssertEqual(model.conflicts.count, 4)
        await model.keepBoth()
        XCTAssertTrue(model.text.contains("A"))
        XCTAssertTrue(model.text.contains("B"))
        try store.seedAnnotation(
            key: book.fixtureSHA256, mark: "b",
            candidate: candidate("late", content: content("late", start: 8, end: 20)))
        await model.loadConflicts()
        XCTAssertFalse(model.conflictChoice)
        XCTAssertEqual(model.conflicts.count, 5)
        let unresolved = await model.commit()
        XCTAssertFalse(unresolved)
        await model.keepBoth()
        model.text += "\nmanual"
        let saved = await model.commit()
        XCTAssertTrue(saved)
        let results = try store.annotationHeads(book.fixtureSHA256).values.flatMap { $0 }
            .compactMap(\.content)
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].note.contains("late"))
        XCTAssertTrue(results[0].note.contains("manual"))
        let reopened = try await service.reader.prepareAnnotation(book.id, start: 0, end: 2)
        _ = try await service.reader.saveNote(reopened, text: "edited after merge")
        let subsequent = try store.annotationHeads(book.fixtureSHA256).values.flatMap { $0 }
            .compactMap(\.content)
        XCTAssertEqual(subsequent.count, 1)
        XCTAssertEqual(subsequent[0].note, "edited after merge")
        // Closing a resolution never implicitly commits the selected candidate.
        do {

            let (root, service, book, store) = try await editorFixture()
            defer {
                try? FileManager.default.removeItem(at: root)
                UserDefaults(suiteName: "Review-\(root.lastPathComponent)")?.removePersistentDomain(
                    forName: "Review-\(root.lastPathComponent)")
            }
            let live = candidate("live", content: content("retained"))
            let deletion = candidate("delete", content: nil)
            for value in [live, deletion] {
                try store.seedAnnotation(key: book.fixtureSHA256, mark: "m", candidate: value)
            }
            let edit = try await service.reader.prepareAnnotation(book.id, start: 0, end: 2)
            let model = NoteEditorModel(edit: edit, service: service.reader)
            await model.loadConflicts()
            model.choose(deletion)
            XCTAssertTrue(model.deleteChoice)
            XCTAssertEqual(model.text, "")
            let afterClose = try store.annotationHeads(book.fixtureSHA256)["m"] ?? []
            XCTAssertEqual(afterClose.count, 2)
            let reopened = NoteEditorModel(
                edit: try await service.reader.prepareAnnotation(book.id, start: 0, end: 2), service: service.reader)
            await reopened.loadConflicts()
            XCTAssertFalse(reopened.deleteChoice)
            XCTAssertFalse(reopened.conflictChoice)
            reopened.choose(live)
            reopened.text = "manual kept"
            let kept = await reopened.commit()
            XCTAssertTrue(kept)
            let keptHeads = try store.annotationHeads(book.fixtureSHA256)["m"] ?? []
            XCTAssertEqual(keptHeads.first?.content?.note, "manual kept")
            try store.seedAnnotation(
                key: book.fixtureSHA256, mark: "m", candidate: candidate("delete-again", content: nil))
            let final = NoteEditorModel(
                edit: try await service.reader.prepareAnnotation(book.id, start: 0, end: 2), service: service.reader)
            await final.loadConflicts()
            final.choose(candidate("delete-again", content: nil))
            let removed = await final.commit()
            XCTAssertTrue(removed)
            let deleted = try store.annotationHeads(book.fixtureSHA256)["m"] ?? []
            XCTAssertEqual(deleted.count, 1)
            XCTAssertNil(deleted.first?.content)

        }
    }

    // S477: 取消新增/编辑只丢草稿，不改既有批注正文和范围。
    @MainActor func testCancelledEditingDiscardsNewContentAndPreservesExistingTextAndRange()
        async throws
    {
        let (root, service, book, store) = try await editorFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let fresh = try await service.reader.prepareAnnotation(book.id, start: 0, end: 8)
        var session: NoteEditorModel? = NoteEditorModel(edit: fresh, service: service.reader)
        session?.text = "unconfirmed new comment"
        session?.edit.endUtf8 = 18
        session = nil  // X and swipe simply release the editing session.
        let afterNew = try store.annotationHeads(book.fixtureSHA256)
        XCTAssertTrue(afterNew.isEmpty)
        let empty = try await service.reader.prepareAnnotation(book.id, start: 0, end: 8)
        XCTAssertEqual(empty.note, "")
        XCTAssertEqual(empty.endUtf8, 8)
        let saved = try await service.reader.saveNote(empty, text: "confirmed")
        session = NoteEditorModel(
            edit: try await service.reader.prepareAnnotation(book.id, start: 0, end: 8), service: service.reader)
        session?.text = "unconfirmed edit"
        session?.edit.endUtf8 = 28
        session = nil
        let formal = try await service.reader.mark(saved.id)
        XCTAssertEqual(formal.note, "confirmed")
        XCTAssertEqual(formal.endUtf8, 8)
        let reopened = try await service.reader.prepareAnnotation(book.id, start: 0, end: 8)
        XCTAssertEqual(reopened.note, "confirmed")
        XCTAssertEqual(reopened.endUtf8, 8)
        let highlighted = try await service.reader.annotate(book.id, start: 40, end: 48)
        let keptHighlight = try await service.reader.mark(highlighted.id)
        XCTAssertEqual(keptHighlight.note, "")
        XCTAssertEqual(keptHighlight.endUtf8, 48)
    }
}
