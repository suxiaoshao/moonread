import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadLibrary

#if DEBUG
    enum ReaderSmokeFixture {
        static func enabled(in launchEnvironment: LaunchEnvironment) -> Bool {
            launchEnvironment.uiTestSession != nil && launchEnvironment.has(.smoke)
        }
        static let paragraph = "星灯照着归途，月光落在书页上。这是用于应用测试的合成文字。\n"
        static var text: String {
            "第一章 星灯\n" + String(repeating: paragraph, count: 14)
                + "第二話 归途\n" + String(repeating: paragraph, count: 14)
                + "終章\n" + paragraph
        }

        static var volumes: String {
            (1...4).map { volume in
                "第\(volume)卷 分卷\n"
                    + (1...40).map { number in
                        let index = (volume - 1) * 40 + number
                        return "第\(index)章 Section\(index)\n" + String(repeating: paragraph, count: 6)
                    }.joined()
            }.joined()
        }

        static var pageTurnText: String {
            (1...8).map { chapter in
                "第\(chapter)章 月光\n"
                    + (1...25).map { line in
                        "第\(chapter)章第\(line)段。" + paragraph
                    }.joined()
            }.joined()
        }
    }
#endif

#if DEBUG
    extension AppDataService {
        /// Incoming fixtures use the new authority, never the released files.
        func writeFixtureValue(_ logical: String, value: String, device: String) throws {
            guard testSession != nil else { throw ReaderError.InvalidSettings }
            let index = try relationalUserIndex(), now = userValueClock
            try index.session.writeUsers(index.lease) { db in
                if logical.hasPrefix("position/") {
                    let position = try UserSyncJSON.decode(PositionValue.self, value, as: UserSyncJSON.position)
                    try ReadingPositionRows.mergeBackup(
                        db, book: position.content_key,
                        incoming: .init(value: position, updated: now, token: UUID().uuidString, device: device))
                } else {
                    try UserValueRows.put(db, key: .init(logical), value: value, device: device, now: now)
                }
            }
        }
        /// The cloud scenarios exercise publication timing only, without a real account.
        func prepareOnboardingCloudFixture() async throws {
            guard testSession != nil else { throw LibraryFileError.invalidDestination }
            if launchEnvironment.has(.onboardingExisting) {
                let url = try await self.shelf.builtinLibraryURL().appendingPathComponent("云端合成小说.txt")
                try "第一章 合成\n这份文字仅用于发现状态测试。".write(to: url, atomically: true, encoding: .utf8)
            }
            try await self.shelf.scanLibraryShelf("builtin")
        }

        /// Original text and a delivered-position stand-in in the isolated UI session.
        /// No real cloud account, external files, or prior local books are used.
        func createRecentRestorationFixture() async throws {
            guard testSession != nil else { return }
            let root = try await self.shelf.builtinLibraryURL(), file = root.appendingPathComponent("原创最近阅读恢复.txt")
            guard !FileManager.default.fileExists(atPath: file.path) else { return }
            let heading = "第一章 回到书页\n"
            let paragraph = "这是一段原创合成文字，用来验证恢复最近阅读后可以回到原来的位置，不需要先逐本打开文件。\n"
            let text = heading + String(repeating: paragraph, count: 80)
            try Data(text.utf8).write(to: file)
            let identity = try SourceIdentityProbe().identify(filePath: file.path, decoding: "auto")
            let hint = PositionSourceHint(
                source_kind: .managedLocal, relative_path: file.lastPathComponent,
                file_name: file.lastPathComponent, byte_size: UInt64(text.utf8.count), decoding: "auto")
            let position = PositionValue(
                content_key: identity.contentSha256,
                offset: UInt64(heading.utf8.count + paragraph.utf8.count * 12), source_hint: hint)
            try writeFixtureValue("position/" + identity.contentSha256, value: UserSyncJSON.encode(position), device: "ui-fixture")
            try await self.shelf.refreshLibraryShelf("builtin")
        }

        func createAITaskLibraryFixture() async throws {
            guard testSession != nil else { return }
            let root = try await self.shelf.builtinLibraryURL()
            for (name, text) in [("AI 待整理甲.txt", "第一章\n离线整理示例甲"), ("AI 待整理乙.txt", "第一章\n离线整理示例乙"), ("AI 已有名称.txt", "第一章\n同名冲突示例")] {
                let url = root.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: url.path) { try text.write(to: url, atomically: true, encoding: .utf8) }
            }
            try await self.shelf.refreshLibraryShelf("builtin")
        }

        func createShelfRecoveryFixture() async throws {
            guard let testSession, launchEnvironment.has(.shelfRecovery) else { return }
            let marker = "Moonread.shelfRecovery.fixture." + testSession
            guard !sourceDefaults.bool(forKey: marker) else { return }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-Recovery-" + testSession)
                .appendingPathComponent("复原书架")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("复原样本.txt")
            try ("第一話 星光来信\n" + String(repeating: "窗前的灯照着回家的路，这是原创的恢复验证正文。\n", count: 60)).write(
                to: file, atomically: true, encoding: .utf8)
            let identity = try SourceIdentityProbe().identify(filePath: file.path, decoding: "auto")
            let index = try relationalUserIndex()
            try index.session.writeUsers(index.lease) { db in
                try UserValueRows.put(
                    db, key: .init("shelf-reference/" + testSession),
                    value: UserSyncJSON.encode(ShelfReferenceValue(name: "复原书架", locationDescription: "file-provider")),
                    device: "recovery-fixture", now: userValueClock)
            }
            let position = PositionValue(content_key: identity.contentSha256, offset: identity.utf8Bytes / 2, source_hint: nil)
            try writeFixtureValue("position/" + identity.contentSha256, value: UserSyncJSON.encode(position), device: "recovery-fixture")
            try writeFixtureValue(
                "metadata/" + identity.contentSha256 + "/tag-restored", value: UserSyncJSON.encode("复原标签"), device: "recovery-fixture")
            sourceDefaults.set(true, forKey: marker)
        }
        func shelfRecoveryFixtureURL(_ reference: String) -> URL? {
            guard let testSession, testSession == reference, launchEnvironment.has(.shelfRecovery) else {
                return nil
            }
            return FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-Recovery-" + testSession).appendingPathComponent(
                "复原书架")
        }

        func createSmokeFixture() async throws {
            guard let testSession else { return }
            let marker = "Moonread.smoke.seed.v1." + testSession
            guard !sourceDefaults.bool(forKey: marker) else { return }
            let root = try await self.shelf.builtinLibraryURL(), core = try indexStore()
            try FileManager.default.createDirectory(at: root.appendingPathComponent("目标"), withIntermediateDirectories: true)
            let text: String
            if launchEnvironment.has(.inlineChapters) {
                text =
                    "卷一 起程\n第一章 黎明\n" + ReaderSmokeFixture.paragraph
                    + "第二章 泊岸\n" + String(repeating: ReaderSmokeFixture.paragraph, count: 3)
                    + "卷二 第一章 归途\n" + String(repeating: ReaderSmokeFixture.paragraph, count: 4)
                    + "卷二 第二章 灯塔\n" + String(repeating: ReaderSmokeFixture.paragraph, count: 80)
                    + "卷三 Harbor\n" + String(repeating: ReaderSmokeFixture.paragraph, count: 4)
            } else if launchEnvironment.has(.chapterVolumes) {
                text = ReaderSmokeFixture.volumes
            } else {
                text = launchEnvironment.readerSettingsFixture == nil ? ReaderSmokeFixture.text : ReaderSmokeFixture.pageTurnText
            }
            try text.write(to: root.appendingPathComponent("月读 · 排版示例.txt"), atomically: true, encoding: .utf8)
            try ("第一章 同名\n" + String(repeating: "保留原来的目标内容。\n", count: 80)).write(
                to: root.appendingPathComponent("同名.txt"), atomically: true, encoding: .utf8)
            if launchEnvironment.has(.encoding) {
                let text = "Chapter 1\n" + String(repeating: "An original encoding fixture.\n", count: 8)
                let bytes = text.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }
                try Data(bytes).write(to: root.appendingPathComponent("编码恢复样本.txt"))
            }
            try await self.shelf.refreshLibraryShelf("builtin")
            let file = try core.sourceFileSnapshots(fileId: nil).first { $0.relativePath == "月读 · 排版示例.txt" && $0.shelfId == "builtin" }
            if let file {
                let identity = try SourceIdentityProbe().identify(
                    filePath: root.appendingPathComponent(file.relativePath).path, decoding: file.decoding)
                _ = try core.publishSourceIdentity(file: file, identity: identity)
                let base = try await metadata.details(sha: identity.contentSha256).metadata
                var edited = base
                edited.tags = ["星灯"]
                try await metadata.saveMetadata(base: base, edited: edited)
                if launchEnvironment.has(.managedMetadata) {
                    for (letter, author) in [("a", "示例甲"), ("b", "示例乙")] {
                        let orphan = BookMetadata(
                            sha: String(repeating: letter, count: 64), author: "", synopsis: "", tags: [], cover: nil, status: .unread)
                        var data = orphan
                        data.author = author
                        data.synopsis = "未关联书架文件的合成样例。"
                        data.tags = ["示例"]
                        data.status = .paused
                        try await metadata.saveMetadata(base: orphan, edited: data)
                    }
                }
                if launchEnvironment.has(.dataManagement) {
                    let chapter = ChapterValue(content_key: identity.contentSha256, offset: 0, title: "备份目录", level: 1, excluded: false)
                    try writeFixtureValue(
                        "chapter/" + identity.contentSha256 + "/0", value: UserSyncJSON.encode(chapter), device: "data-management-fixture")
                }
                if launchEnvironment.has(.smokeRestored)
                    || launchEnvironment.has(.dataManagement)
                {
                    let position = PositionValue(
                        content_key: identity.contentSha256,
                        offset: launchEnvironment.has(.dataManagement) ? identity.utf8Bytes / 2 : 120,
                        source_hint: nil)
                    try writeFixtureValue(
                        "position/" + identity.contentSha256, value: UserSyncJSON.encode(position), device: "smoke-fixture")
                }
            }
            let external = FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-Smoke-External-" + testSession)
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
            try "第一章 复制\n保留来源文件。".write(to: external.appendingPathComponent("复制.txt"), atomically: true, encoding: .utf8)
            try ("第一章 冲突\n" + String(repeating: "不要替换已有目标。\n", count: 80)).write(
                to: external.appendingPathComponent("同名.txt"), atomically: true, encoding: .utf8)
            let shelf = try await self.shelf.registerLibraryShelf(external)
            try await self.shelf.refreshLibraryShelf(shelf)
            sourceDefaults.set(true, forKey: marker)
        }

        func createReaderFixture() async throws {
            guard testSession != nil else { return }
            let core = try indexStore(), root = try await self.shelf.builtinLibraryURL()
            if launchEnvironment.has(.encoding) {
                let text = "Chapter 1\n" + String(repeating: "An original sample for manual encoding recovery.\n", count: 80)
                let bigEndian = launchEnvironment.has(.encodingBe)
                let bytes = text.utf16.flatMap { unit in
                    bigEndian ? [UInt8(unit >> 8), UInt8(unit & 255)] : [UInt8(unit & 255), UInt8(unit >> 8)]
                }
                try Data(bytes).write(to: root.appendingPathComponent("编码恢复样本.txt"))
                try await self.shelf.refreshLibraryShelf("builtin")
                return
            }
            if launchEnvironment.has(.blankLineProjection) {
                let gap = String(repeating: " \t　\n", count: 15000)
                let prose = "用于验证真正翻阅的合成正文，正文前后的长空白不应形成空屏或空页。\n"
                let text =
                    gap + "前段标记。\n" + String(repeating: prose, count: 9) + gap + "后段标记。\n" + String(repeating: prose, count: 32) + gap
                let file = root.appendingPathComponent("空行投影合成.txt")
                try Data(text.utf8).write(to: file)
                var settings = defaultReaderSettings()
                if launchEnvironment.has(.blankLinePages) { settings.mode = .pages }
                try await saveSettings(settings)
                try await self.shelf.refreshLibraryShelf("builtin")
                guard
                    let entry = try await scopedReads.libraryEntries(LibraryLocation(shelfID: "builtin")).first(where: {
                        $0.name == file.lastPathComponent
                    })
                else { throw ReaderError.NotFound }
                // Prepare through the real source pipeline, including the raw-SHA
                // reuse cache, before seeding a genuinely resumable position.
                let prepared = try await aiPreparation.aiPrepare(entry.source)
                if launchEnvironment.has(.blankLineNoCover) {
                    try await reader.savePosition(bookID: prepared.id, offset: UInt64(gap.utf8.count))
                    let saved = try await reader.snapshot(prepared.id)
                    print("BLANK_FIXTURE_PREPARED", saved.preparation, "hasStarted", saved.hasStarted, "position", saved.book.positionUtf8)
                }
                withExtendedLifetime(prepared) {}
                return
            }
            let file = root.appendingPathComponent("月读 · 排版示例.txt")
            if !FileManager.default.fileExists(atPath: file.path) {
                try ReaderIndex.sampleText().write(to: file, atomically: true, encoding: .utf8)
            }
            try await self.shelf.refreshLibraryShelf("builtin")
            guard
                let entry = try await scopedReads.libraryEntries(LibraryLocation(shelfID: "builtin")).first(where: {
                    $0.name == file.lastPathComponent
                }
                )
            else {
                throw CocoaError(.fileNoSuchFile)
            }
            let prepared = try await aiPreparation.aiPrepare(entry.source)
            let book = try await reader.snapshot(prepared.id).book
            defer { withExtendedLifetime(prepared) {} }
            let conflictFixture = "Moonread.conflictFixture." + (testSession ?? "")
            if launchEnvironment.has(.annotationConflict), !sourceDefaults.bool(forKey: conflictFixture) {
                let range = try core.paragraphRange(bookId: book.id, offsetUtf8: 0)
                let original = try await reader.prepareAnnotation(book.id, start: range.startUtf8, end: range.endUtf8)
                _ = try await reader.saveNote(original, text: "原批注")
                let baseline = try await reader.prepareAnnotation(book.id, start: range.startUtf8, end: range.endUtf8)
                _ = try await reader.saveNote(baseline, text: "设备甲的评论")
                if launchEnvironment.has(.annotationDeleteConflict) {
                    let index = try relationalUserIndex(), key = try index.resolveBookIdentity(bookId: book.id).key.storageKey
                    try index.session.writeUsers(index.lease) { db in
                        let heads = baseline.baselines[baseline.id] ?? []
                        _ = try AnnotationRows.append(
                            db, key: key, markID: baseline.id, baseline: heads,
                            content: nil, bookmark: false)
                    }
                } else {
                    _ = try await reader.saveNote(baseline, text: "设备乙的评论")
                }
                sourceDefaults.set(true, forKey: conflictFixture)
            }
        }

        func createContinuationFixture() async throws {
            guard let testSession else { return }
            let marker = "Moonread.syncContinuationFixture." + testSession
            guard !sourceDefaults.bool(forKey: marker),
                let entry = try await scopedReads.libraryEntries(LibraryLocation(shelfID: "builtin")).first(where: {
                    $0.name == "月读 · 排版示例.txt"
                })
            else { return }
            // Seed the actual synthetic file's identity, never an unrelated sample.
            let prepared = try await aiPreparation.aiPrepare(entry.source)
            let actual = try await reader.snapshot(prepared.id).book
            let local = try await reader.location(prepared.id, percentage: 10)
            try await reader.savePosition(bookID: prepared.id, offset: local.offsetUtf8)
            let target = try await reader.location(prepared.id, percentage: 75)
            let value = PositionValue(content_key: actual.readingKey.storageKey, offset: target.offsetUtf8)
            try writeFixtureValue("position/" + actual.readingKey.storageKey, value: UserSyncJSON.encode(value), device: "synthetic-remote")
            sourceDefaults.set(true, forKey: marker)
            withExtendedLifetime(prepared) {}
        }

        /// A synthetic catalogue of about 10,000-character chapters with short generic titles and
        /// one long title. Coverage comes from actually reading it in the UI test.
        func createChapterCatalogueFixture() async throws {
            guard testSession != nil else { return }
            let file = try await self.shelf.builtinLibraryURL().appendingPathComponent("目录样例.txt")
            guard !FileManager.default.fileExists(atPath: file.path) else { return }
            var text = ""
            let line = "月光落在书页上，风轻轻吹过窗边，远处传来一声犬吠。"
            for index in 1...40 {
                text += (index == 6 ? "第\(index)章 一个很长的通用测试章节标题，用来检查较窄屏幕上换行显示的效果" : "第\(index)章 通用标题\(index)") + "\n"
                for _ in 0..<(400 + index % 5 * 20) { text += line + "\n" }
            }
            try text.write(to: file, atomically: true, encoding: .utf8)
            try await self.shelf.refreshLibraryShelf("builtin")
        }

        func createLibraryFixture() async throws {
            guard let testSession else { return }
            let root = try await self.shelf.builtinLibraryURL()
            let external = FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-External-\(testSession)/本地小说")
            for directory in [root.appendingPathComponent("奇幻/东方"), external] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let names = ["夜航", "山海之间", "长街来信"]
            for (index, name) in names.enumerated() {
                let parent = index == 1 ? root.appendingPathComponent("奇幻/东方") : root
                let file = parent.appendingPathComponent(name + ".txt")
                if !FileManager.default.fileExists(atPath: file.path) {
                    try "第一章 \(name)\n\n\(String(repeating: "这是用于书架验证的原创示例文字。窗外的月光洒在书页上，风轻轻吹过窗边。\n\n", count: 100))".write(
                        to: file, atomically: true, encoding: .utf8)
                }
            }
            let outside = external.appendingPathComponent("山中来信.txt")
            if !FileManager.default.fileExists(atPath: outside.path) {
                try "第一章 来信\n\n这是一段原创测试正文。".write(to: outside, atomically: true, encoding: .utf8)
            }
            if launchEnvironment.has(.bookshelfBatch) {
                let folder = external.appendingPathComponent("待整理")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (name, parent) in [("春风", external), ("夜航", external), ("长街来信", external), ("不应递归复制", folder)] {
                    try "第一章\n批量复制验证：\(name)".write(to: parent.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
                }
            }
            let externalID = try await self.shelf.registerLibraryShelf(external)
            try await self.shelf.refreshLibraryShelf(externalID)
            try await self.shelf.refreshLibraryShelf("builtin")
            for entry in try await scopedReads.allLibraryBooks("builtin") {
                let prepared = try await aiPreparation.aiPrepare(entry.source)
                let book = try await reader.snapshot(prepared.id).book
                try await reader.writePosition(book.id, offset: min(160, book.byteCount))
                withExtendedLifetime(prepared) {}
            }
        }
    }
#endif
