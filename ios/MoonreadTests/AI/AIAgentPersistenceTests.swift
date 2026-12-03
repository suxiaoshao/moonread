import AISDKProvider
import AISDKProviderUtils
import Litext
import MarkdownView
import MoonreadCoreBindings
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadAI

final class AIAgentPersistenceAgentRuntimeTests: AgentRuntimeFixture {
    func testBookListThumbnailCommitsLocallyAndNeverReplaysToModel() async throws {
        let owner = UUID().uuidString
        let repository = try await makeRepository(owner)
        let store = AIAgentStore(repository: repository)
        let ref = AIReference.make("f", "fixture")
        let bytes = imageBytes()
        let model = AgentModel([
            [
                .streamStart(warnings: []),
                .toolCall(.init(toolCallId: "books", toolName: "show_books", input: "{\"refs\":[\"\(ref)\"]}")),
                .finish(finishReason: .init(unified: .toolCalls), usage: .init(), providerMetadata: nil),
            ], text("完成"),
        ])
        let definition = AIAgentTool(
            name: "show_books", description: "Book list fixture", input: AIShowBookListInput.self,
            executeBookList: { input in
                let attachment = try await AIImageStore.shared.save(bytes, owner: owner)
                let item = AIShownBooksResult.Item(ref: input.refs[0], title: "Fixture", author: nil)
                return (
                    .init(data: .init(items: [item])),
                    [.init(book: item, needsDownload: false, progress: 0.37, coverSeed: nil, thumbnail: attachment.id)]
                )
            })
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(id: owner, store: store, tools: [definition], resolve: { configuration })
        try await runtime.enqueue("展示")
        await runtime.wait()
        XCTAssertEqual(runtime.head.status, .completed)
        let entries = try await store.all(owner)
        let results = entries.flatMap { AICommittedResultDecoder.results($0, sessionID: owner) }
        guard case .bookList(let books) = try XCTUnwrap(results.first).body else { return XCTFail("Expected a committed book list") }
        let item = try XCTUnwrap(books.first)
        let thumbnail = try XCTUnwrap(item.thumbnail)
        XCTAssertEqual(item.book.ref, ref)
        let read = try await repository.assetBytes(thumbnail, sessionID: owner)
        XCTAssertEqual(read, bytes)
        let requests = await model.requests
        let replay = String(decoding: try JSONEncoder().encode(try XCTUnwrap(requests.last).prompt), as: UTF8.self)
        XCTAssertTrue(replay.contains(ref))
        XCTAssertFalse(replay.contains(thumbnail))
        XCTAssertFalse(replay.contains("0.37"))
        try await repository.delete(owner)
        await AIImageStore.shared.forget(owner)
    }

    // S006: 一次工具回合提交成对调用/结果并可重载；只用假模型，不重跑四协议 wire 循环。
    func testToolLoopPersistsPairsAndCanReload() async throws {
        let repository = try await makeRepository("one")
        let counter = AgentCounter()
        let store = AIAgentStore(repository: repository)
        let model = AgentModel([call(), text("答案")])
        let configuration = config(model)
        let runtime = try await AIAgentRuntime(
            id: "one", store: store, tools: [tool(counter: counter)], resolve: { configuration })
        try await runtime.enqueue("问题")
        await runtime.wait()
        XCTAssertEqual(runtime.head.status, .completed)
        let count = await counter.count
        XCTAssertEqual(count, 1)
        let requests = await model.count
        XCTAssertEqual(requests, 2)
        let history = try await runtime.history()
        XCTAssertEqual(history.count, 4)
        let encoded = String(decoding: try JSONEncoder().encode(history), as: UTF8.self)
        XCTAssertTrue(encoded.contains("tool-call"))
        XCTAssertTrue(encoded.contains("tool-result"))
        XCTAssertTrue(encoded.contains("答案"))
        let reload = try await AIAgentRuntime(
            id: "one", store: store, tools: [], resolve: { configuration })
        XCTAssertFalse(reload.isRunning)
        let storedHistory2 = try await reload.history()
        XCTAssertEqual(storedHistory2.count, 4)
    }

    // S019: 重启只修复中断记录，不自动执行已落盘的待办工具或发送；分页断言移入 S171。
    func testRestartRepairsDurablePendingCallWithoutExecuting() async throws {
        let repository = try await makeRepository("crash")
        let store = AIAgentStore(repository: repository)
        var head = AIAgentHead()
        head.status = .waitingConfirmation
        head.pendingCalls = [.init(id: "c", name: "lookup", input: .object([:]))]
        try await store.commit("crash", head: head)
        let configuration = config(AgentModel([text("unused")]))
        let runtime = try await AIAgentRuntime(
            id: "crash", store: store, tools: [], resolve: { configuration })
        XCTAssertEqual(runtime.head.status, .interrupted)
        XCTAssertTrue(runtime.head.pendingCalls.isEmpty)
        let storedHistory6 = try await runtime.history()
        XCTAssertEqual(storedHistory6.count, 2)
    }

    // S036: 运行中转为普通会话不重放工具，原队列和附件仍归原会话；这是实际重复写入风险。
    func testListingKeepsRuntimeQueueToolCallAndCommittedImageWithoutReplay() async throws {
        let id = UUID().uuidString
        let repository = try await makeRepository(id)
        let store = AIAgentStore(repository: repository)
        let gate = SessionToolGate()
        let counter = AgentCounter()
        let model = AgentModel([call(), text("finished")])
        let configuration = config(model)
        let bytes = imageBytes()
        let tool = AIAgentTool(
            name: "lookup", description: "held image tool", input: AgentEmptyInput.self,
            execute: { _ in
                await counter.increment()
                await gate.park()
                return AIToolResponse(
                    data: SessionImageOutput(attachment: try await AIImageStore.shared.save(bytes, owner: id))
                )
            })
        let runtime = try await AIAgentRuntime(
            id: id, store: store, tools: [tool], resolve: { configuration })
        try await runtime.enqueue("first")
        await gate.whenStarted()
        let started = await gate.started
        XCTAssertTrue(started)
        XCTAssertTrue(runtime.isRunning)
        let originalIDs = try await store.all(id).map(\.id)
        try await runtime.enqueue("next", mode: .followUp)
        try await repository.list(id)
        let listed = try await repository.session(id)
        let queued = try await store.head(id)
        XCTAssertTrue(listed.listed)
        XCTAssertNil(listed.origin)
        XCTAssertEqual(queued.queue.first?.text, "next")
        XCTAssertEqual(queued.pendingCalls.first?.id, "call")
        await gate.release()
        await runtime.wait()
        let executions = await counter.count
        let requests = await model.count
        XCTAssertEqual(executions, 1)
        XCTAssertEqual(requests, 3)
        XCTAssertEqual(runtime.head.status, .completed)
        let entries = try await store.all(id)
        XCTAssertEqual(Array(entries.prefix(originalIDs.count).map(\.id)), originalIDs)
        XCTAssertEqual(entries.filter { $0.userText == "next" }.count, 1)
        let output = try XCTUnwrap(
            AIConversationTurn.project(entries, head: runtime.head, running: false).flatMap(\.process)
                .first { $0.kind == .tool }?.output)
        let imageRef = try XCTUnwrap(
            output.object["data"]?.object["attachment"]?.object["attachmentRef"]?.string)
        let actual = try await repository.assetBytes(imageRef, sessionID: id)
        XCTAssertEqual(actual, bytes)
        try await repository.delete(id)
        await AIImageStore.shared.forget(id)
    }
}

final class AIAgentPersistenceBookAITests: BookAIFixture {
    // S106: 普通与阅读会话首发入队时用首问作临时标题，后续入队保留标题，快捷任务沿用原名。
    func testFirstSendTitleSharesQueueListing() async throws {
        let repository = try await AIRepository.open(inMemory: true)
        let owner = UUID().uuidString
        try await repository.create(.init(id: owner, title: String(localized: "新对话"), listed: false))
        let first = "先聊月亮，再聊阅读"
        var head = AIAgentHead()
        head.queue = [.init(text: first, mode: .steering)]
        try await repository.commit(owner, head: head, listed: true)
        let sent = try await repository.session(owner)
        let queued = try await repository.head(owner)
        XCTAssertEqual(sent.title, first)
        XCTAssertTrue(sent.listed)
        XCTAssertEqual(queued.queue.first?.text, first)
        head.queue.append(.init(text: "后来改聊统计", mode: .followUp))
        try await repository.commit(owner, head: head, listed: true)
        let later = try await repository.session(owner)
        XCTAssertEqual(later.title, first)
        let contextual = AISessionValue(
            title: "当前小说", context: .init(contentSHA: String(repeating: "a", count: 64), title: "当前小说"),
            listed: false)
        let task = AISessionValue(title: "文件夹整理", kind: .organization, listed: false)
        let question = "这一章发生了什么？"
        for (original, expectedTitle) in [(contextual, question), (task, task.title)] {
            try await repository.create(original)
            var input = AIAgentHead()
            input.queue = [.init(text: question, mode: .steering)]
            try await repository.commit(original.id, head: input, listed: true)
            let saved = try await repository.session(original.id)
            XCTAssertEqual(saved.title, expectedTitle)
            XCTAssertEqual(saved.context, original.context)
        }
    }

    // S111: 删除 AI 会话清理所属资产但不得删除已应用的书籍元数据/封面。
    func testDeletingSessionKeepsAppliedBookMetadataAndCover() async throws {
        let (root, reader, book, _, _) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try await AIRepository.open(inMemory: true)
        let suite = "AIFollowUp-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AIAvailability.defaultsKey)
        let service = TestAI.service(
            repository: repository, defaults: defaults, storefront: .fixed("USA"), reader: reader)
        await service.load()
        XCTAssertTrue(service.availability.isAvailable)
        let made = await service.create(context: .init(contentSHA: book.fixtureSHA256))
        let session = try XCTUnwrap(made)
        let asset = try await AIImageStore.shared.prepareInput(pixels(), owner: session.id)
        try await service.addReadingAttachment(
            session.id,
            attachment: .init(
                kind: .image, origin: "fixture", title: "Image", attachmentRef: asset.attachment.id),
            staged: asset)
        let base = try await reader.metadata.details(sha: book.fixtureSHA256).metadata
        let cover = try await reader.metadata.makeCover(asset.bytes)
        var applied = base
        applied.author = "Saved author"
        applied.cover = cover
        try await reader.metadata.saveMetadata(base: base, edited: applied)
        try await service.deleteSession(session.id)
        XCTAssertNil(service.conversation(session.id))
        do {
            _ = try await repository.session(session.id)
            XCTFail("Owner retained after successful deletion")
        } catch {}
        do {
            _ = try await repository.assetBytes(asset.attachment.id, sessionID: session.id)
            XCTFail("Deleted session asset remains readable")
        } catch {}
        let current = try await reader.metadata.details(sha: book.fixtureSHA256).metadata
        XCTAssertEqual(current.author, "Saved author")
        let savedCover = try XCTUnwrap(current.cover)
        XCTAssertEqual(savedCover.sha256, cover.sha256)
        let appliedBytes = try await reader.metadata.coverBytes(savedCover)
        XCTAssertFalse(
            appliedBytes.isEmpty, "Deleting the AI session does not remove the independent business cover"
        )
    }
}

final class AIAgentPersistenceConversationTests: ConversationFixture {
    func testDeepSeekFirstTitleUsesLowWhileRepliesKeepHigh() async throws {
        let preset = try XCTUnwrap(AIProviderPreset.all.first { $0.id == "deepseek" }).connection()
        let directory =
            #"{"data":[{"id":"deepseek-flash","name":"DeepSeek-V4.1-Flash","context_length":32000,"max_output_tokens":8192,"input_modalities":["text"],"output_modalities":["text"],"effort":{"supported_levels":["low","high","max"],"default_level":"high"}}]}"#
        let page = try AIModelDirectoryDecoder.page(Data(directory.utf8), policy: .policy(preset), provider: "deepseek")
        let discovered = try XCTUnwrap(page.models.first)
        let saved = try JSONDecoder().decode(AIModelOption.self, from: JSONEncoder().encode(discovered))

        for model in [saved, discovered] {
            let (service, repository, supplied, suite) = try await fixture("deepseek-conversation-title", connection: preset)
            defer { cleanup(supplied, suite: suite) }
            var connection = supplied
            connection.models = [model]
            connection.modelID = model.id
            service.providers.connections = [connection]
            let conversation = try await created(service)
            let selected = await service.applyModelSelection(
                .init(connectionID: connection.id, modelID: model.id, thinking: "high"),
                to: .session(conversation.id))
            XCTAssertTrue(selected)
            service.updateDraft(conversation.id, text: "阅读批注如何按主题归类？")
            service.send(conversation.id)
            await wait { conversation.title == "阅读笔记归类" && !conversation.running }
            let stored = try await repository.session(conversation.id)
            XCTAssertEqual(stored.title, "阅读笔记归类")
            XCTAssertEqual(conversation.head.selection?.thinking, "high")

            service.updateDraft(conversation.id, text: "能举一个合成例子吗？")
            service.send(conversation.id, mode: .followUp)
            await wait { conversation.turns.count == 2 && !conversation.running }
            XCTAssertEqual(conversation.title, "阅读笔记归类")

            let requests = try AITestURLProtocol.state.requestBodies.map {
                try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
            }
            XCTAssertEqual(requests.map { $0["reasoning_effort"] as? String }, ["high", "low", "high"])
            XCTAssertEqual(AITestURLProtocol.state.counts.0, 3)
            let title = try XCTUnwrap(requests.dropFirst().first)
            XCTAssertEqual((title["thinking"] as? [String: String])?["type"], "enabled")
            XCTAssertEqual(title["max_tokens"] as? Int, 4096)
            let messages = try XCTUnwrap(title["messages"] as? [[String: Any]])
            let instruction = messages.first?["content"] as? String
            XCTAssertTrue(instruction?.contains("为读者日后在列表中找到这段对话拟一个主题名") == true)
            XCTAssertTrue((title["tools"] as? [Any] ?? []).isEmpty)
        }
    }

    func testCompletedFirstReplyRequestsATitleThroughTheExistingConnection() async throws {
        let (service, repository, connection, suite) = try await fixture()
        defer { cleanup(connection, suite: suite) }
        let conversation = try await created(service, context: .init(contentSHA: "synthetic", title: "关联书名夹具"))
        XCTAssertEqual(conversation.title, AIConversationTitle.untitled)
        XCTAssertFalse(conversation.hasSentMessage)
        let question = "离线首问"
        service.updateDraft(conversation.id, text: question)
        service.send(conversation.id)
        await wait { conversation.hasSentMessage && !conversation.allowsAutomaticTitle && !conversation.running }
        let stored = try await repository.session(conversation.id)
        let answer = try XCTUnwrap(conversation.turns.last?.answer)
        XCTAssertEqual(stored.title, AIConversationTitle.generated(answer))
        XCTAssertEqual(conversation.title, stored.title)
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 2)
        let data = try XCTUnwrap(AITestURLProtocol.state.requestBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let input = try XCTUnwrap(body["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 1)
        XCTAssertEqual(input.first?["role"] as? String, "user")
        XCTAssertTrue((body["tools"] as? [Any] ?? []).isEmpty)
        let content = try XCTUnwrap(input.first?["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let fields = try JSONDecoder().decode([String: String].self, from: Data(text.utf8))
        XCTAssertEqual(fields, ["question": question, "answer": answer])
        XCTAssertTrue(service.sharing.requests.isEmpty)
    }

    // S166: 未发送会话与附件选择保持内存草稿，不产生持久会话和自动发送。
    func testUnsentConversationsStayInMemoryIncludingSelectionAndAttachments() async throws {
        let (service, repository, connection, suite) = try await fixture()
        defer { cleanup(connection, suite: suite) }
        let first = try await created(service, draft: true)
        service.updateDraft(first.id, text: "未发送")
        let attachment = AIReadingAttachment(
            kind: .book, origin: "test", bookRef: "book:fixture", title: "书籍")
        try await service.addReadingAttachment(first.id, attachment: attachment)
        let selected = await service.applyModelSelection(
            .init(connectionID: connection.id, modelID: "fixture-model"), to: .session(first.id))
        XCTAssertTrue(selected)
        let second = try await created(service)
        let rows = try await repository.sessions()
        XCTAssertTrue(rows.isEmpty)
        XCTAssertEqual(first.draft, "未发送")
        XCTAssertEqual(first.readingDraft.count, 1)
        XCTAssertFalse(first.persisted)
        XCTAssertFalse(second.persisted)
        let restarted = TestAI.service(
            repository: repository, defaults: UserDefaults(suiteName: suite)!)
        await restarted.load()
        XCTAssertTrue(restarted.sessions.isEmpty)
        try await service.deleteSession(first.id)
        XCTAssertNil(service.conversation(first.id))
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 0)
    }

    // S170: 任务转普通会话后跟进时间持久化，重开仍可按本应用活动时间定位。
    func testTransferredTaskFollowUpPersistsActivityTimeAcrossReopen() async throws {
        let (service, repository, connection, suite) = try await fixture("text-wait")
        defer { cleanup(connection, suite: suite) }
        var initial = AISessionValue(
            title: "Task", origin: .init(fileRef: "f:fixture"), kind: .metadata, listed: false)
        initial.updated = Date(timeIntervalSince1970: 1)
        try await service.installFixtureSession(initial, entries: [])
        _ = try await service.transferTask(initial.id)
        let task = try XCTUnwrap(service.conversation(initial.id))
        service.updateDraft(task.id, text: "后续消息")
        service.send(task.id, mode: .followUp)
        let submission = try XCTUnwrap(task.sendTask)
        await submission.value
        let stored = try await repository.session(task.id)
        XCTAssertNotNil(stored.kind)
        XCTAssertTrue(stored.listed)
        XCTAssertGreaterThan(stored.updated, initial.updated)
        await wait { !task.partialText.isEmpty }
        service.stop(task.id)
        await wait { !task.running }
        let reopened = TestAI.service(repository: repository, defaults: UserDefaults(suiteName: suite)!)
        await reopened.load()
        XCTAssertEqual(reopened.conversation(task.id)?.updated, stored.updated)
    }

    // S182: 用户停止流式回答后已收到内容保留，重开同一会话不重发。
    func testStreamingSaveStopAndSameConversationReopen() async throws {
        let (service, repository, connection, suite) = try await fixture("text-wait")
        defer { cleanup(connection, suite: suite) }
        let context = AIContext(contentSHA: "sha-A", title: "甲", chapter: "第一章")
        let conversation = try await created(service, context: context)
        service.updateDraft(conversation.id, text: "解释这段话")
        service.send(conversation.id)
        await wait { conversation.turns.last?.answer.isEmpty == false }
        XCTAssertTrue(conversation.running)
        XCTAssertTrue(service.conversation(conversation.id) === conversation)
        XCTAssertEqual(AITestURLProtocol.state.counts.0, 1)
        service.stop(conversation.id)
        await wait { !conversation.running }
        XCTAssertEqual(conversation.turns.last?.outcome, .stopped)
        XCTAssertEqual(conversation.turns.last?.answer, "你好，**月读**。")
        let reopened = TestAI.service(repository: repository, defaults: UserDefaults(suiteName: suite)!)
        await reopened.load()
        XCTAssertEqual(reopened.conversation(conversation.id)?.context, context)
        XCTAssertEqual(reopened.conversation(conversation.id)?.turns.last?.outcome, .stopped)
        XCTAssertEqual(reopened.conversation(conversation.id)?.turns.last?.answer, "你好，**月读**。")
    }

    // S188: 删除运行中会话后的晚到消息不得重建已删除记录。
    func testDeleteRunningConversationDoesNotRecreateMessages() async throws {
        let (service, repository, connection, suite) = try await fixture("text-wait")
        defer { cleanup(connection, suite: suite) }
        let conversation = try await created(service)
        service.updateDraft(conversation.id, text: "删除测试")
        service.send(conversation.id)
        await wait { conversation.turns.last?.answer.isEmpty == false }
        try await service.deleteSession(conversation.id)
        XCTAssertNil(service.conversation(conversation.id))
        do {
            _ = try await AIAgentStore(repository: repository).page(conversation.id)
            XCTFail("Deleted owner must not be recreated")
        } catch {}
        let asyncValue5 = try await repository.sessions().isEmpty
        XCTAssertTrue(asyncValue5)
    }
}
