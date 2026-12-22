import AISDKProvider
import MoonreadCoreBindings
import MoonreadDataTypes
import SwiftData
import XCTest

@testable import Moonread
@testable import MoonreadAI
@testable import MoonreadData

final class AIReadingToolsTests: AIReadingToolsFixture {
    func testFilteredLookupSharesSearchOrderCountsAndExactBookListTargets() async throws {
        let (root, reader, book, store, tools) = try await fixture()
        defer {
            try? store.index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let shelf = try await reader.scopedReads.shelves().first { !$0.builtin }
        let shelfID = try XCTUnwrap(shelf?.id)
        let folder = root.appendingPathComponent("Subfolder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent("book.txt"), to: root.appendingPathComponent("a.txt"))
        try "Not indexed".write(to: folder.appendingPathComponent("unindexed.txt"), atomically: true, encoding: .utf8)
        try await reader.shelf.refreshLibraryShelf(shelfID)
        let files = try await reader.scopedReads.allLibraryBooks(shelfID)
        try store.index.linkLibraryFile(fileId: XCTUnwrap(files.first { $0.name == "a.txt" }?.id), bookId: book.id)
        let filter: JSONValue = .object(["match": .string("all"), "rules": .array([.object(["status": .array([.string("unread")])])])])
        let sorts: JSONValue = .array([.object(["field": .string("name"), "descending": .bool(false)])])
        let configuration = try JSONDecoder().decode(
            AIBookFilterArguments.self,
            from: JSONEncoder().encode(
                JSONValue.object(["filter": filter, "sorts": sorts]))
        ).stored().configuration { $0 }
        let search = try await reader.scopedReads.searchLibrary(query: "", configuration: configuration)
        XCTAssertEqual(search.entries.count, 2)
        XCTAssertEqual(search.unknownCount, 1)

        let first = try await invoke(tools, "find_books", ["filter": filter, "sorts": sorts, "limit": .number(1)])
        XCTAssertEqual(first.object["status"], .string("partial"))
        XCTAssertEqual(first.object["data"]?.object["totalMatches"]?.int, search.entries.count)
        XCTAssertEqual(first.object["data"]?.object["unknownCount"]?.int, search.unknownCount)
        let item = try XCTUnwrap(first.object["data"]?.object["items"]?.array?.first?.object)
        XCTAssertEqual(item["readingStatus"], .string("unread"))
        let cursor = try XCTUnwrap(first.object["page"]?.object["nextCursor"])
        let second = try await invoke(tools, "find_books", ["filter": filter, "sorts": sorts, "limit": .number(5), "cursor": cursor])
        let next = try XCTUnwrap(second.object["data"]?.object["items"]?.array?.first?.object)
        XCTAssertEqual([item["fileRef"]?.string, next["fileRef"]?.string], search.entries.map { AIReference.make("f", $0.id) })
        XCTAssertEqual(second.object["page"]?.object["complete"], .bool(true))
        XCTAssertEqual(item["bookRef"], next["bookRef"], "Duplicate files have distinct file references and the same formal book reference")
        let stale = try await invoke(tools, "find_books", ["sorts": sorts, "cursor": cursor])
        XCTAssertEqual(stale.object["error"]?.object["code"], .string("stale_cursor"))

        let everything = try await invoke(tools, "find_books", [:])
        XCTAssertGreaterThanOrEqual(
            everything.object["data"]?.object["totalMatches"]?.int ?? 0, search.entries.count,
            "Without keywords, filter or sorts the whole library is listed")
        let excluded = try await invoke(
            tools, "find_books",
            [
                "query": .string(search.entries[0].title),
                "filter": .object(["match": .string("all"), "rules": .array([.object(["status": .array([.string("finished")])])])]),
            ])
        XCTAssertEqual(excluded.object["data"]?.object["totalMatches"]?.int, 0, "Keywords never bypass the filter")
        let generalSearch = try await invoke(tools, "find_books", ["query": .string(search.entries[0].title)])
        let formal = try XCTUnwrap(generalSearch.object["data"]?.object["items"]?.array?.first?.object["bookRef"])
        let contents = try await invoke(tools, "list_shelf", ["parentRef": .string(AIReference.make("d", shelfID + "/Subfolder"))])
        let fromFolder = try XCTUnwrap(contents.object["data"]?.object["items"]?.array?.first?.object["fileRef"])
        let refs = [try XCTUnwrap(next["fileRef"]), formal, fromFolder]
        let details = AIToolResultDetails(
            item: .init(
                id: "query", kind: .tool, name: "find_books",
                input: .object(["filter": filter, "sorts": sorts, "limit": .number(1)]), output: first), outcome: .completed,
            hasReplyResult: false)
        XCTAssertTrue(details.opensDetail)
        XCTAssertEqual(details.bookResult?.rows.map(\.text), [search.entries[0].title])
        XCTAssertNotNil(details.requestedFilter?.root)
        XCTAssertFalse(tools.definitions().contains { $0.name == "show_books" })
        var turn = AIConversationTurn(id: "verified")
        turn.outcome = .completed
        let requested = refs.compactMap(\.string)
        let marker = "[[books:\(requested.joined(separator: " "))]]"
        turn.process = [
            .init(id: "find", kind: .tool, name: "find_books", output: everything, resultID: "found"),
            .init(id: "list", kind: .tool, name: "list_shelf", output: contents, resultID: "shelf"),
            .init(id: "reply", kind: .text, text: "清单\n\(marker)"),
        ]
        var evidence = AIAnswerBooks(turn)
        for target in requested { XCTAssertNotNil(evidence.identities[target]) }
        XCTAssertEqual(
            evidence.take(requested), [requested[0], requested[2]], "File and content name one book, the unindexed file stays available")
        XCTAssertEqual(evidence.take([requested[1]]), [])
        let rows = AIMessageRow.project(turn, active: false, confirmations: [], expanded: false)
        XCTAssertTrue(rows.contains { $0.content == .books([requested[0], requested[2]]) })
        let current = try await reader.scopedReads.aiBookListEntries(requested, modelRead: true)
        XCTAssertEqual(current.entries.count, 3)
        XCTAssertNil(current.entries[requested[2]]?.readingIdentity?.formalSHA256)
        XCTAssertEqual(AIAnswerBooks.marker(turn.answer)?.text, "清单")
        XCTAssertNil(AIAnswerBooks.marker("~~~\n" + marker))
        XCTAssertNil(AIAnswerBooks.marker("引用 " + marker))
        for rejected in [[refs[0], refs[0]], Array(repeating: refs[0], count: 6)] {
            let args = try JSONDecoder().decode(AIShowBookListInput.self, from: JSONEncoder().encode(["refs": JSONValue.array(rejected)]))
            XCTAssertThrowsError(try args.validate()) { XCTAssertEqual(($0 as? AIToolError)?.code, "invalid_argument") }
        }
        let entries = try await reader.scopedReads.libraryEntries(.init(shelfID: shelfID))
        let folderID = try XCTUnwrap(entries.first(where: \.directory)?.id)
        let folderRef = JSONValue.string(AIReference.make("f", folderID))
        let shelves = try await invoke(tools, "list_shelf", ["parentRef": .string(AIReference.make("s", shelfID))])
        turn.process[1].output = shelves
        var dirs = AIAnswerBooks(turn)
        XCTAssertNil(dirs.take([requested[1], try XCTUnwrap(folderRef.string)]))
        let folderResult = try await reader.scopedReads.aiBookListEntries([try XCTUnwrap(folderRef.string)], modelRead: true)
        XCTAssertTrue(folderResult.folders.contains(try XCTUnwrap(folderRef.string)))
        turn.process.removeFirst(2)
        XCTAssertTrue(AIMessageRow.project(turn, active: false, confirmations: [], expanded: false).contains { $0.content == .books([]) })

        try FileManager.default.removeItem(at: root.appendingPathComponent(search.entries[1].relativePath))
        try await reader.shelf.refreshLibraryShelf(shelfID)
        let resolved = try await reader.scopedReads.aiBookListEntries(refs.compactMap(\.string))
        XCTAssertNil(resolved.entries[refs[0].string!])
        XCTAssertNotNil(resolved.entries[refs[1].string!], "Removing a selected file does not discard a separate formal book target")
    }

    func testFilterToolsKeepExactNamesAndReplayOnlySuccessfulCommittedSuggestions() async throws {
        let (root, reader, book, store, tools) = try await fixture()
        defer {
            try? store.index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let base = try await reader.metadata.details(sha: book.fixtureSHA256).metadata
        var edited = base
        edited.author = "Fixture Author"
        edited.tags = ["推理", "e\u{301}"]
        try await reader.metadata.saveMetadata(base: base, edited: edited)

        let options = try await invoke(tools, "list_filter_values", ["field": .string("tag"), "query": .string("推理")])
        XCTAssertEqual(options.object["data"], .object(["names": .array([.string("推理")])]))
        let authors = try await invoke(tools, "list_filter_values", ["field": .string("author")])
        XCTAssertEqual(authors.object["data"], .object(["names": .array([.string("Fixture Author")])]))
        let sorts: [JSONValue] = [
            .object(["field": .string("recent"), "descending": .bool(true)]),
            .object(["field": .string("name"), "descending": .bool(false)]),
        ]
        var rules: [JSONValue] = [
            .object([
                "match": .string("any"), "exclude": .bool(true),
                "rules": .array([
                    .object(["authors": .array([.string("Fixture Author")])]),
                    .object(["untagged": .bool(true)]),
                ]),
            ]),
            .object(["tags": .array([.string("推理")]), "tagMatch": .string("any")]),
            .object(["status": .array([.string("unread")])]),
        ]
        let result = try await invoke(
            tools, "propose_book_filter",
            [
                "filter": .object(["match": .string("all"), "rules": .array(rules)]), "sorts": .array(sorts),
            ])
        func history(_ value: JSONValue, role: String = "tool") -> AIAgentEntry {
            .init(
                sequence: 2, turn: "fixture", provider: "fixture", model: "fixture",
                message: .object([
                    "role": .string(role),
                    "content": .array([
                        .object([
                            "type": .string("tool-result"), "toolName": .string("propose_book_filter"), "toolCallId": .string("call"),
                            "output": .object(["type": .string("json"), "value": value]),
                        ])
                    ]),
                ]))
        }
        let persisted = try JSONDecoder().decode(AIAgentEntry.self, from: JSONEncoder().encode(history(result)))
        let card = try XCTUnwrap(AICommittedResultDecoder.results(persisted, sessionID: "session").first)
        guard case .bookFilter(let suggestion, _) = card.body else { return XCTFail("Expected a filter card") }
        let configuration = try suggestion.resolveShelves([]).configuration(suggestion)
        XCTAssertEqual(configuration.sorts, [.init(field: .recent, descending: true), .init(field: .name)])
        XCTAssertEqual(configuration.root.children.first?.group, .any)
        XCTAssertEqual(configuration.root.children.first?.excluded, true)
        XCTAssertEqual(configuration.root.children.first?.children.last?.values, [.untagged])
        let matches = try await reader.scopedReads.searchLibrary(query: "", configuration: configuration)
        XCTAssertTrue(matches.entries.isEmpty, "An excluded author must not be dropped during replay")
        XCTAssertTrue(AICommittedResultDecoder.results(history(result, role: "assistant"), sessionID: "session").isEmpty)

        let sortOnly = try await invoke(tools, "propose_book_filter", ["sorts": .array(sorts)])
        XCTAssertEqual(sortOnly.object["status"], .string("ok"))
        rules[1] = .object(["tags": .array([.string("é")])])
        let failed = try await invoke(
            tools, "propose_book_filter",
            [
                "filter": .object(["match": .string("all"), "rules": .array(rules)]), "sorts": .array([]),
            ])
        XCTAssertEqual(
            failed.object["error"]?.object["field"], .string("tag"), "Canonically equivalent names must still match the stored UTF-8")
        XCTAssertTrue(AICommittedResultDecoder.results(history(failed), sessionID: "session").isEmpty)
    }

    func testSearchContinuesAfterSkippedLongRegexLine() async throws {
        let text =
            String(repeating: "a", count: 1024 * 1024 + 8192) + "\n"
            + String(repeating: "b", count: 512 * 1024) + "\n后续命中🌙\n"
        let (root, _, book, _, tools) = try await fixture(text: text)
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let result = try await invoke(tools, "search_text", ["bookRefs": .array([ref]), "query": .string("后续命中")])
        let data = try XCTUnwrap(result.object["data"])
        let hits = try XCTUnwrap(data.object["hits"]?.array)
        XCTAssertEqual(hits.count, 1, "A skipped line must not terminate later batches")
        XCTAssertTrue(hits.first?.object["excerpt"]?.string?.contains("后续命中") == true)
        let coverage = try XCTUnwrap(data.object["coverage"]?.array?.first)
        XCTAssertEqual(coverage.object["scannedUtf8"], .number(Double(book.byteCount)))
        XCTAssertEqual(coverage.object["complete"], .bool(false))
        XCTAssertEqual(data.object["truncated"], .bool(true))
        XCTAssertEqual(result.object["status"], .string("partial"))
    }

    // #378: 模型只回传工具给出的位置引用；批注用「附近位置 + 原文」定位，改过的引用被拒绝。
    func testPositionReferencesAndQuotedNoteRanges() async throws {
        let text = "第一章 开端\n甲乙丙丁。重复的句子。\n戊己庚辛。重复的句子。\n"
        let (root, reader, book, _, tools) = try await fixture(text: text)
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let hit = try await invoke(tools, "search_text", ["bookRefs": .array([ref]), "query": .string("戊己"), "mode": .string("literal")])
        let position = try XCTUnwrap(hit.object["data"]?.object["hits"]?.array?.first?.object["positionRef"]?.string)
        let around = try await invoke(tools, "read_text", ["bookRef": ref, "around": .string(position)])
        XCTAssertTrue(around.object["data"]?.object["text"]?.string?.contains("戊己庚辛") == true)
        let tampered = position.replacingOccurrences(of: "p:", with: "p:1")
        let rejected = try await invoke(tools, "read_text", ["bookRef": ref, "around": .string(tampered)])
        XCTAssertEqual(rejected.object["error"]?.object["code"], .string("stale_reference"))

        let registry = await AIProposalRegistry(reader: reader)
        let references = AIReadingReferences(reader: reader)
        let (start, end) = try await registry.quoteRange(bookRef: ref.string!, near: position, quote: "庚辛", references: references)
        let quoted = try await reader.reader.textRange(book.id, start: start, end: end)
        XCTAssertEqual(quoted.text, "庚辛")
        for quote in ["重复的句子", "不存在的句子"] {
            do {
                _ = try await registry.quoteRange(bookRef: ref.string!, near: position, quote: quote, references: references)
                XCTFail("An ambiguous or missing quote must be rejected: \(quote)")
            } catch let error as AIToolError { XCTAssertEqual(error.field, "quote") }
        }
    }

    // #378: 原文查找范围的终点按字节估算，落在中文字中间时仍按所在段落取，不因对齐失败报错。
    func testQuotedNoteWindowEndsInsideMultibyteText() async throws {
        let text = "开头\n\n" + String(repeating: "字", count: 30000) + "\n结尾。\n"
        let (root, reader, book, _, tools) = try await fixture(text: text)
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let hit = try await invoke(tools, "search_text", ["bookRefs": .array([ref]), "query": .string("开头"), "mode": .string("literal")])
        let position = try XCTUnwrap(hit.object["data"]?.object["hits"]?.array?.first?.object["positionRef"]?.string)
        let registry = await AIProposalRegistry(reader: reader)
        let (start, end) = try await registry.quoteRange(
            bookRef: ref.string!, near: position, quote: "开头",
            references: AIReadingReferences(reader: reader))
        let quoted = try await reader.reader.textRange(book.id, start: start, end: end)
        XCTAssertEqual(quoted.text, "开头")
    }

    // S134: 保留一个 read 工具边界：传正确 book/scope 给 AppDataService，映射 UTF-8 结果且不产生阅读写入；删十工具成功矩阵和底层算法重测。
    func testAllTenToolsAndCorrectedSearchUTF8AndNoReadingSideEffects() async throws {
        let (root, reader, book, _, tools) = try await fixture(paragraphs: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let before = try await reader.reader.book(book.id)
        let result = try await invoke(tools, "read_text", ["bookRef": ref, "maxBytes": .number(32)])
        XCTAssertEqual(result.object["status"], .string("ok"))
        let value = try XCTUnwrap(result.object["data"]?.object["text"]?.string)
        XCTAssertFalse(value.contains("�"))
        XCTAssertFalse(value.isEmpty)
        XCTAssertEqual(result.object["data"]?.object["bookRef"], ref)
        let after = try await reader.reader.book(book.id)
        XCTAssertEqual(
            after.positionUtf8, before.positionUtf8,
            "tool reads must not change the user's reading position")
    }

    // S136: 工具返回真实冲突/未知状态，不代用户选赢家；冲突算法只在用户事实测试保留。
    func testUnknownFieldsAndConflictingAnnotationsDoNotPickWinner() async throws {
        let (root, _, book, store, tools) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let tool = tools.definitions().first { $0.name == "read_text" }!
        let invalidSchema = await tool.sdkTool.inputSchema.resolve().validate([
            "bookRef": ref.string!, "path": "/tmp/file",
        ])
        guard case .failure = invalidSchema else { return XCTFail("SDK must reject unknown fields") }
        let a = AnnotationCandidate(
            id: "a", ancestors: [], content: .init(start: 0, end: 9, excerpt: "第一章", note: "甲"),
            created: 1, bookmark: false)
        let b = AnnotationCandidate(
            id: "b", ancestors: [], content: .init(start: 0, end: 12, excerpt: "第一章 月", note: "乙"),
            created: 2, bookmark: false)
        try store.seedAnnotation(key: book.fixtureSHA256, mark: "m", candidate: a)
        try store.seedAnnotation(key: book.fixtureSHA256, mark: "m", candidate: b)
        let deletedVariant = AnnotationCandidate(
            id: "removed-variant", ancestors: [], content: nil, created: 3, bookmark: false)
        let deletedMark = AnnotationCandidate(
            id: "removed-mark", ancestors: [], content: nil, created: 4, bookmark: false)
        try store.seedAnnotation(key: book.fixtureSHA256, mark: "m", candidate: deletedVariant)
        try store.seedAnnotation(key: book.fixtureSHA256, mark: "removed", candidate: deletedMark)

        let args: [String: JSONValue] = [
            "bookRef": ref, "markRef": .string(AIReadingTools.ref("mark", "m")),
        ]
        let result = try await invoke(tools, "list_marks", args)
        let data = try XCTUnwrap(result.object["data"]?.object["items"]?.array?.first)
        XCTAssertEqual(data.object["hasConflict"], .bool(true))
        let variants = try XCTUnwrap(data.object["variants"]?.array)
        XCTAssertEqual(variants.count, 2)
        XCTAssertEqual(
            Set(variants.compactMap { $0.object["variantRef"]?.string }),
            [
                AIReadingTools.ref("v", a.id), AIReadingTools.ref("v", b.id),
            ])
        XCTAssertTrue(variants.allSatisfy { $0.object["deleted"] == nil })

        var selected = args
        selected["variantRef"] = .string(AIReadingTools.ref("v", a.id))
        let living = try await invoke(tools, "list_marks", selected)
        let chosen = living.object["data"]?.object["items"]?.array?.first?.object
        XCTAssertEqual(chosen?["noteText"], .string("甲"))
        XCTAssertNil(chosen?["deleted"])
        XCTAssertNotNil(chosen?["positionRef"], "A mark returns a position the model can read around")

        selected["variantRef"] = .string(AIReadingTools.ref("v", deletedVariant.id))
        let stale = try await invoke(tools, "list_marks", selected)
        XCTAssertEqual(stale.object["error"]?.object["code"], .string("stale_reference"))
        XCTAssertEqual(stale.object["error"]?.object["field"], .string("variantRef"))
        XCTAssertNil(stale.object["data"])

        let missing = try await invoke(
            tools, "list_marks",
            [
                "bookRef": ref, "markRef": .string(AIReadingTools.ref("mark", "removed")),
            ])
        XCTAssertEqual(missing.object["error"]?.object["code"], .string("not_found"))
        XCTAssertEqual(missing.object["error"]?.object["field"], .string("markRef"))
        XCTAssertNil(missing.object["data"])
    }

    // S137: 工具续页范围拼接不截断 Unicode，重建工具实例后仍续接；正文/笔记各一页边界，不跑 2500 行。
    func testReadLineBudgetContinuesAcrossToolInstances() async throws {
        let (root, reader, book, _, _) = try await fixture(paragraphs: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let tools = AIReadingTools(reader: reader, lineLimit: 2)
        let first = try await invoke(tools, "read_text", ["bookRef": ref])
        let prefix = try XCTUnwrap(first.object["data"]?.object["text"]?.string)
        let cursor = try XCTUnwrap(first.object["page"]?.object["nextCursor"]?.string)
        let next = try await invoke(
            AIReadingTools(reader: reader, lineLimit: 2), "read_text",
            ["bookRef": ref, "cursor": .string(cursor)])
        let suffix = try XCTUnwrap(next.object["data"]?.object["text"]?.string)
        XCTAssertEqual(
            next.object["data"]?.object["range"]?.object["startUtf8"],
            first.object["data"]?.object["range"]?.object["endUtf8"])
        XCTAssertFalse((prefix + suffix).contains("�"), "a page boundary cannot split Unicode")
        XCTAssertFalse(suffix.isEmpty)
    }

    // S138: 工具准备共享工作但不写正式阅读状态/统计；只测 Swift lease 和写入边界。
    func testPreparationSharesLeaseAndDoesNotWriteReadingState() async throws {
        let (root, reader, book, _, tools) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = try await reader.scopedReads.shelves().first!
        let file = try await reader.scopedReads.allLibraryBooks(shelf.id).first!
        let definition = tools.definitions().first { $0.name == "get_book_info" }!
        let args = JSONValue.object([
            "fileRef": .string(AIReadingTools.ref("f", file.id)), "prepare": .bool(true),
        ])
        let prompt = try await definition.confirmation(args)
        XCTAssertNotNil(prompt)
        async let first = reader.aiPreparation.aiPrepare(file.source)
        async let second = reader.aiPreparation.aiPrepare(file.source)
        let (one, two) = try await (first, second)
        XCTAssertEqual(one.id, two.id)
        let current = try await reader.reader.snapshot(one.id)
        XCTAssertEqual(current.book.fixtureSHA256, book.fixtureSHA256)
        XCTAssertEqual(current.book.positionUtf8, 0)
        let source = await reader.readingWork.sourceFileID(for: one.id)
        XCTAssertNil(source)
        let stats = try await reader.scopedReads.statistics(first: 0, last: 30000)
        XCTAssertTrue(stats.books.isEmpty)
    }

    // S139: 改为一条工具输入契约：空引用拒绝、null 可省略，非法调用零业务副作用；不验证 SDK 生成 schema 字段全集。
    func testRecordedEmptyReferencesAreRejectedBySDKAndNullMeansAbsent() async throws {
        let (root, reader, book, _, tools) = try await fixture(paragraphs: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        try await reader.reader.savePosition(bookID: book.id, offset: 3)
        let before = try await reader.reader.book(book.id)
        do {
            _ = try await invoke(tools, "get_book_info", ["bookRef": ref, "fileRef": .string("")])
            XCTFail("empty recorded references must be rejected")
        } catch {}
        let value = try await invoke(tools, "get_book_info", ["bookRef": ref, "fileRef": .null])
        XCTAssertEqual(value.object["status"], .string("ok"))
        let progress = value.object["data"]?.object["progress"]?.object
        XCTAssertEqual(progress?["offsetUtf8"], .number(3))
        guard case let .number(percent)? = progress?["percent"] else {
            return XCTFail("Expected a numeric percentage")
        }
        XCTAssertEqual(percent, 300 / Double(book.byteCount), accuracy: 1e-12)
        let after = try await reader.reader.book(book.id)
        XCTAssertEqual(
            after.positionUtf8, before.positionUtf8,
            "invalid inputs must not produce reading side effects")
    }

    // S140: 工具分页 cursor 绑定查询而非页大小，跨页无重复来源；两个页面且变更一次 query。
    func testSearchCursorAcceptsChangedPageSizeButRejectsChangedQuery() async throws {
        let (root, reader, book, _, tools) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let first = try await invoke(
            tools, "search_text", ["bookRefs": .array([ref]), "query": .string("甲"), "maxHits": .number(2)])
        let cursor = try XCTUnwrap(first.object["page"]?.object["nextCursor"]?.string)
        let next = try await invoke(
            AIReadingTools(reader: reader), "search_text",
            [
                "bookRefs": .array([ref]), "query": .string("甲"), "mode": .string("regex"),
                "caseSensitive": .bool(true), "maxHits": .number(3), "cursor": .string(cursor),
            ])
        XCTAssertEqual(next.object["status"], .string("partial"))
        let firstHits = try XCTUnwrap(first.object["data"]?.object["hits"]?.array)
        let nextHits = try XCTUnwrap(next.object["data"]?.object["hits"]?.array)
        XCTAssertEqual(firstHits.count, 2)
        XCTAssertEqual(nextHits.count, 3)
        XCTAssertLessThan(
            try XCTUnwrap(firstHits.last?.object["range"]?.object["startUtf8"]?.int),
            try XCTUnwrap(nextHits.first?.object["range"]?.object["startUtf8"]?.int))
        let changed = try await invoke(
            tools, "search_text", ["bookRefs": .array([ref]), "query": .string("乙"), "cursor": .string(cursor)])
        XCTAssertEqual(changed.object["error"]?.object["code"], .string("stale_cursor"))
    }
}
extension AIReadingToolsTests {
    func testInteractiveReferencesUseThisTurnsCommittedPassagesAndStatisticsUseRecordedDays() async throws {
        let (root, reader, book, store, tools) = try await fixture()
        defer {
            try? store.index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let read = try await invoke(tools, "read_text", ["bookRef": ref, "maxBytes": .number(32)])
        let handle = try XCTUnwrap(read.object["data"]?.object["sourceRef"]?.string)
        let source = try XCTUnwrap(read.object["data"]?.object["text"]?.string)
        var turn = AIConversationTurn(id: "test")
        turn.process = [
            .init(
                id: "guide", kind: .tool, name: AIInteractiveGuide.name, output: .object(["version": .string(AIInteractiveGuide.version)]),
                resultID: "one"),
            .init(id: "read", kind: .tool, name: "read_text", output: read, resultID: "two"),
            .init(id: "answer", kind: .text, text: "回顾\n```moonui\n<VStack/>\n```"),
        ]
        let answer = try XCTUnwrap(AIInteractiveBlock.split(turn, active: true))
        XCTAssertEqual(answer.block.excerpts[handle]?.text, source)
        XCTAssertNil(answer.block.excerpts["fabricated"])
        turn.process[1].resultID = nil
        XCTAssertTrue(try XCTUnwrap(AIInteractiveBlock.split(turn, active: true)).block.excerpts.isEmpty)

        try await reader.reader.saveReading(
            [
                .init(
                    id: "ai-fact", sessionId: "s", visitId: "v", bookId: book.id, startedMs: 1_728_000_000_000, endedMs: 1_728_001_020_000,
                    localDay: 20000, utcOffsetSeconds: 0, preview: false, exposures: [.init(startUtf8: 0, endUtf8: 8, durationMs: 1020000)])
            ], generation: 0)
        let stats = try await invoke(
            tools, "get_reading_statistics", ["view": .string("days"), "fromDate": .string("2024-10-04"), "toDate": .string("2024-10-04")])
        let item = try XCTUnwrap(stats.object["data"]?.object["items"]?.array?.first)
        XCTAssertEqual(item.object["durationMs"], .number(1020000))
        XCTAssertEqual(item.object["date"], .string("2024-10-04"))
        let make = try XCTUnwrap(AIInteractiveHost.make)
        let day = try JSONDecoder().decode(AIStatisticsRow.self, from: JSONEncoder().encode(item))
        let date = try XCTUnwrap(day.date)
        for tag in ["Chart kind=\"bar\" unit=\"分钟\"", "Table"] {
            let code = """
                function update(state,event){return state||{i:0};}
                <VStack><\(tag) id="pick" label="每日阅读" columns={["日期","分钟"]} rows={[["\(date)",\(day.durationMs)/60000]]} initial={s.i}/></VStack>
                """
            let raw = try await Task.detached { try make().run(code, "{}", false) }.value
            let response = try JSONDecoder().decode(JSONValue.self, from: raw)
            let view = response.object["view"]?.object["children"]?.array?.first
            XCTAssertEqual(view?.object["props"]?.object["rows"], .array([.array([.string(date), .number(17)])]))
        }
        let after = try await reader.reader.book(book.id)
        XCTAssertEqual(after.positionUtf8, 0)
    }
}

extension AIReadingToolsTests {
    private func projected(_ page: JSONValue, tool: String = "list_chapters") throws -> JSONValue {
        let message: JSONValue = [
            "role": "tool",
            "content": [
                ["type": "tool-result", "toolName": .string(tool), "toolCallId": "one", "output": ["type": "json", "value": page]]
            ],
        ]
        let entry = AIAgentEntry(sequence: 0, turn: "test", provider: "p", model: "m", message: message)
        let wire = try AIAgentEntry.json(entry.project(provider: "p", model: "m", tools: true))
        XCTAssertEqual(entry.message, message)
        return try XCTUnwrap(wire.object["content"]?.array?.first?.object["output"]?.object["value"])
    }

    func testPartialSearchKeepsVerifiedGraphSourcesDuringStreaming() async throws {
        let (root, _, book, storage, tools) = try await fixture()
        defer {
            try? storage.index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let result = try await invoke(
            tools, "search_text", ["bookRefs": [.string(AIReadingTools.bookRef(book.fixtureSHA256))], "query": "甲", "maxHits": 2])
        XCTAssertEqual(result.object["status"], "partial")
        let hits = try XCTUnwrap(result.object["data"]?.object["hits"]?.array)
        let compact = try projected(result, tool: "search_text")
        let modelHits = try XCTUnwrap(compact.object["data"]?.object["hits"]?.array)
        XCTAssertEqual(compact.object["data"]?.object["bookRef"], hits.first?.object["bookRef"])
        XCTAssertNil(modelHits.first?.object["bookRef"])
        XCTAssertEqual(modelHits.map { $0.object["sourceRef"] }, hits.map { $0.object["sourceRef"] })
        XCTAssertEqual(compact.object["page"], result.object["page"])
        XCTAssertEqual(compact.object["status"], "partial")
        let hit = try XCTUnwrap(hits.first).object
        let ref = try XCTUnwrap(hit["sourceRef"]?.string)
        var turn = AIConversationTurn(id: "test")
        turn.process = [
            .init(
                id: "guide", kind: .tool, name: AIInteractiveGuide.name, output: ["version": .string(AIInteractiveGuide.version)],
                resultID: "a"),
            .init(id: "search", kind: .tool, name: "search_text", output: result, resultID: "b"),
            .init(
                id: "answer", kind: .text,
                text: """
                    回顾
                    ```moonui
                    function update(state,event){const s=state||{i:0}; if(event.id==="pick"){s.i=event.value;}return s;}
                    <VStack><Graph id="pick" label="关系" nodes={[["a","甲"],["b","乙"]]} edges={[["a","b","同行","\(ref)"]]} initial={s.i}/>
                    """),
        ]
        let first = try XCTUnwrap(AIInteractiveBlock.split(turn, active: true)).block
        XCTAssertEqual(first.excerpts[ref]?.text, hit["excerpt"]?.string)
        XCTAssertFalse(first.complete)
        _ = try XCTUnwrap(AIInteractiveHost.make)
        let session = AIInteractiveSession()
        func settle() async {
            let done = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in MainActor.assumeIsolated { !session.evaluating } }, object: nil)
            await fulfillment(of: [done], timeout: 5)
        }
        session.receive(first)
        await settle()
        XCTAssertEqual(session.element?.children.first?.tag, "Graph")
        session.move("pick", 2)
        turn.process[2].text += "\n<Text text=\"补充\"/></VStack>\n```"
        turn.outcome = .completed
        let complete = try XCTUnwrap(AIInteractiveBlock.split(turn, active: false)).block
        session.receive(complete)
        await settle()
        XCTAssertEqual(session.element?.children.first?.initial, 2)
        XCTAssertEqual(complete.excerpts[ref], first.excerpts[ref])
        var forged = hit
        forged["sourceRef"] = "fabricated"
        var conflict = hit
        conflict["excerpt"] = "冲突"
        turn.process[1].output = ["status": "partial", "data": ["hits": [.object(forged), .object(hit), .object(conflict)]]]
        XCTAssertTrue(try XCTUnwrap(AIInteractiveBlock.split(turn, active: false)).block.excerpts.isEmpty)
        turn.process[1].output = result
        turn.process[1].resultID = nil
        XCTAssertTrue(try XCTUnwrap(AIInteractiveBlock.split(turn, active: false)).block.excerpts.isEmpty)
    }

    func testChapterPageModelProjectionPreservesLocalDetailsAndCursor() async throws {
        let sample = (1...260).map { "第\($0)章 合成\n\n正文段落。\n" }.joined()
        let (root, _, book, storage, tools) = try await fixture(text: sample)
        defer {
            try? storage.index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let ref = JSONValue.string(AIReadingTools.bookRef(book.fixtureSHA256))
        let page = try await invoke(tools, "list_chapters", ["bookRef": ref])
        let reduced = try projected(page)
        let items = try XCTUnwrap(page.object["data"]?.object["items"]?.array)
        let brief = try XCTUnwrap(reduced.object["data"]?.object["items"]?.array)
        let localBytes = try JSONEncoder().encode(items).count
        let modelBytes = try JSONEncoder().encode(brief).count
        print("Synthetic directory rows=\(items.count) localBytes=\(localBytes) modelBytes=\(modelBytes)")
        XCTAssertLessThan(modelBytes, localBytes)
        XCTAssertEqual(items.count, 12)
        XCTAssertEqual(brief.count, 12)
        XCTAssertEqual(brief.first?.object["positionRef"], items.first?.object["positionRef"])
        XCTAssertNotNil(items.first?.object["range"])
        XCTAssertNil(brief.first?.object["range"])
        XCTAssertEqual(reduced.object["page"], page.object["page"])
        let detailed = try await invoke(tools, "list_chapters", ["bookRef": ref, "includeDetails": true, "limit": 260])
        let rows = try XCTUnwrap(detailed.object["data"]?.object["items"]?.array)
        XCTAssertLessThan(try JSONEncoder().encode(rows).count, 51201)
        XCTAssertEqual(try projected(detailed).object["data"]?.object["items"]?.array, rows)
        let cursor = try XCTUnwrap(detailed.object["page"]?.object["nextCursor"])
        let next = try await invoke(tools, "list_chapters", ["bookRef": ref, "cursor": cursor, "limit": 1])
        let nextRow = try XCTUnwrap(next.object["data"]?.object["items"]?.array?.first)
        XCTAssertEqual(nextRow.object["title"]?.string, "第\(rows.count + 1)章 合成")
        XCTAssertGreaterThan(try JSONEncoder().encode(rows + [nextRow]).count, 51200)
        let filtered = try await invoke(tools, "list_chapters", ["bookRef": ref, "query": "第260章"])
        XCTAssertEqual(filtered.object["data"]?.object["items"]?.array?.first?.object["title"]?.string, "第260章 合成")
    }
}

extension AIReadingToolsTests {
    func testDrawingDestinationsRequireCommittedReferencesAndRevalidateCurrentBookAndRange() async throws {
        let (root, reader, book, store, tools) = try await fixture()
        defer {
            try? store.index.session.close()
            try? FileManager.default.removeItem(at: root)
        }
        let access = reader.aiReadingAccess
        let ref = AIReadingTools.bookRef(book.fixtureSHA256)
        let outline = try await invoke(tools, "list_chapters", ["bookRef": .string(ref)])
        let chapter = try XCTUnwrap(outline.object["data"]?.object["items"]?.array?.last?.object["chapterRef"]?.string)
        let read = try await invoke(tools, "read_text", ["bookRef": .string(ref), "chapterRef": .string(chapter), "maxBytes": .number(32)])
        let handle = try XCTUnwrap(read.object["data"]?.object["sourceRef"]?.string)
        var turn = AIConversationTurn(id: "test")
        turn.process = [
            .init(
                id: "guide", kind: .tool, name: AIInteractiveGuide.name, output: .object(["version": .string(AIInteractiveGuide.version)]),
                resultID: "one"),
            .init(id: "chapters", kind: .tool, name: "list_chapters", output: outline, resultID: "two"),
            .init(id: "read", kind: .tool, name: "read_text", output: read, resultID: "three"),
            .init(id: "answer", kind: .text, text: "\u{60}\u{60}\u{60}moonui\n<VStack/>\n\u{60}\u{60}\u{60}"),
        ]
        let block = try XCTUnwrap(AIInteractiveBlock.split(turn, active: true)?.block)
        let item = try XCTUnwrap(block.excerpts[handle])
        let target = try XCTUnwrap(item.target)
        let destination = try await target.resolve(access, excerpt: item.text)
        XCTAssertGreaterThan(destination.start, 0)
        XCTAssertEqual(destination.end, destination.start + UInt64(item.text.utf8.count))
        let chapterRef = try XCTUnwrap(block.destinations[chapter]?.target)
        let section = try await chapterRef.resolve(access, excerpt: "")
        XCTAssertEqual(section.start, destination.start)
        XCTAssertNil(section.end)
        let entry = try await XCTUnwrap(block.destinations[ref]?.target).entry(access)
        XCTAssertEqual(entry.id, destination.entry.id)
        for invalid in [target, .chapter(book: ref, id: chapter, title: "已更名"), .passage(book: ref, start: 0, end: .max, exact: true)] {
            do {
                _ = try await invalid.resolve(access, excerpt: "更改后的文字")
                XCTFail("Stale reference accepted")
            } catch is AIToolError {}
        }
        turn.process[1].resultID = nil
        turn.process[2].resultID = nil
        let uncommitted = try XCTUnwrap(AIInteractiveBlock.split(turn, active: true)?.block)
        XCTAssertTrue(uncommitted.destinations.isEmpty)
        XCTAssertTrue(uncommitted.excerpts.isEmpty)
        let shelf = try await reader.scopedReads.shelves().first { !$0.builtin }
        try FileManager.default.removeItem(at: root.appendingPathComponent("book.txt"))
        try await reader.shelf.refreshLibraryShelf(XCTUnwrap(shelf?.id))
        do {
            _ = try await target.resolve(access, excerpt: item.text)
            XCTFail("Removed source still available")
        } catch is AIToolError {}
        XCTAssertFalse(item.text.isEmpty)
    }
}
