import CryptoKit
import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadReader

final class ReaderSettingsReaderIntegrationTests: ReaderIntegrationFixture {
    func testReaderCacheKeepsReleasedValuesAndPersistsOnlyEditedMarginGroups() throws {
        let suite = "MarginUpgrade.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "Moonread.readerSettings"
        // v1.13 fields, before the information row and page margins were introduced.
        let old =
            #"{"mode":"Pages","page_turn_effect":"Slide","font_size":24,"line_spacing":10,"auto_reading_speed":10,"font":"System","imported_font":null,"paragraph_spacing":9,"indent":"Original","horizontal_margin":20,"maximum_line_width":720,"keep_awake":true,"brightness":0.4,"orientation":"Portrait"}"#
        defaults.set(old, forKey: key)
        let cache = ReaderSettingsCache(defaults: defaults)
        var settings = try cache.get()
        XCTAssertTrue(settings.showReadingInfo)
        XCTAssertEqual(settings.horizontalMargin, 20)
        settings.fontSize = 26
        try cache.persist(settings)
        let upgraded = try ReaderSettingsCache(defaults: defaults).get()
        XCTAssertEqual(upgraded.fontSize, 26)
        XCTAssertNil(upgraded.portraitMargins)
        XCTAssertNil(upgraded.landscapeMargins)
        XCTAssertNil(upgraded.largeMargins)
        settings.portraitMargins = PageMarginOverrides(withInfo: nil, withoutInfo: 0, bottom: nil)
        settings.landscapeMargins = PageMarginOverrides(withInfo: 0, withoutInfo: 96, bottom: 48)
        settings.largeMargins = PageMarginOverrides(withInfo: 16, withoutInfo: 0, bottom: 4)
        try cache.persist(settings)
        XCTAssertEqual(try ReaderSettingsCache(defaults: defaults).get(), settings)
        settings = ReadingPageMargins.unobstructed.resetting(settings)
        XCTAssertNil(settings.portraitMargins)
        XCTAssertEqual(settings.landscapeMargins?.withoutInfo, 96)
        XCTAssertEqual(settings.largeMargins?.bottom, 4)
        try cache.persist(settings)
        XCTAssertEqual(try ReaderSettingsCache(defaults: defaults).get(), settings)
    }
    // S343: 书内和设置页共用当前偏好；交错与连续编辑保留最后一次，持久化仍经过 Rust 校验。
    @MainActor func testSettingsMemoryCopyTracksValidatedPersistence() async throws {
        let (root, service, _, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = ReaderSettingsStore(service: service)
        try store.load()
        let session = ReaderSession(service: service, settingsStore: store)
        session.update(fontSize: 23)
        XCTAssertEqual(store.binding.wrappedValue.fontSize, 23)
        var settings = store.binding.wrappedValue
        settings.lineSpacing = 9
        settings.autoReadingSpeed = 12
        store.binding.wrappedValue = settings
        XCTAssertEqual(session.settings?.fontSize, 23)
        XCTAssertEqual(session.settings?.lineSpacing, 9)
        XCTAssertEqual(session.settings?.autoReadingSpeed, 12)
        for size in 24...28 { session.update(fontSize: Double(size)) }
        settings.fontSize = 28
        await store.flush()
        XCTAssertEqual(store.value, settings)
        XCTAssertEqual(session.settings, settings)
        XCTAssertEqual(try service.settings(), settings)
        XCTAssertEqual(
            try decodeReaderSettings(
                json: UserDefaults(suiteName: suite)!.string(forKey: "Moonread.readerSettings")!), settings)
    }

    @MainActor func testImportedFontSelectionDeletionAndMissingResourceKeepDurableChoice() async throws {
        let (root, service, _, _, _, _, suite) = try singleBookFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let fonts = root.appendingPathComponent("Fonts")
        try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
        let face = ReaderFontFace(postscriptName: "Sample-Regular", displayName: "Sample")
        let resource = try makeReaderFontResource(
            sha256: String(repeating: "a", count: 64), extension: "ttc", sourceName: "sample.ttc", faces: [face])
        let file = fonts.appendingPathComponent(resource.relativePath)
        let manifest = fonts.appendingPathComponent("manifest.json")
        try Data("private font fixture".utf8).write(to: file)
        try Data(encodeReaderFontManifest(resources: [resource]).utf8).write(to: manifest)
        var fails = false
        let store = ReaderSettingsStore(
            service: service,
            persist: { next in
                if fails { throw CocoaError(.fileWriteOutOfSpace) }
                try await service.saveSettings(next)
            })
        try store.load()
        let ref = ImportedReaderFont(resourceSha256: resource.sha256, face: face.postscriptName)
        try await store.selectFont(.imported(id: ref, fallback: .system))
        XCTAssertEqual(try service.settings().importedFont, ref)
        XCTAssertEqual(store.value?.importedFont, ref)
        let selected = try XCTUnwrap(store.value)
        let failedDownload = ReaderBuiltinFonts(
            lookup: { _, _ in nil },
            match: { names in
                XCTAssertEqual(names, ["STYuanti-SC-Regular"])
                return AsyncThrowingStream { $0.finish(throwing: URLError(.notConnectedToInternet)) }
            })
        do {
            try await store.selectBuiltinFont(.rounded, fonts: failedDownload)
            XCTFail("Download failure must retain the choice")
        } catch {}
        XCTAssertEqual(store.value, selected)
        XCTAssertEqual(try service.settings(), selected)

        let started = expectation(description: "System font matching started")
        var continuation: AsyncThrowingStream<Double, Error>.Continuation?
        let pendingDownload = ReaderBuiltinFonts(
            lookup: { _, _ in nil },
            match: { names in
                XCTAssertEqual(names, ["STSongti-SC-Regular"])
                return AsyncThrowingStream {
                    continuation = $0
                    started.fulfill()
                }
            })
        let downloading = Task { try await store.selectBuiltinFont(.serif, fonts: pendingDownload) }
        await fulfillment(of: [started], timeout: 2)
        downloading.cancel()
        continuation?.finish()
        do {
            try await downloading.value
            XCTFail("Leaving the picker must not apply a late choice")
        } catch {}
        XCTAssertEqual(store.value, selected)
        XCTAssertEqual(try service.settings(), selected)
        XCTAssertFalse(selected.hasSameLayout(as: defaultReaderSettings()))

        // Resource availability is a platform fact, never a preference rewrite.
        let missing = ReaderFontLibrary(root: fonts, register: { _ in throw CocoaError(.fileReadNoSuchFile) }, unregister: { _ in })
        missing.loadIfNeeded()
        XCTAssertFalse(missing.isAvailable(ref))
        XCTAssertEqual(
            ReadingTypography.font(selected, library: missing).fontName, ReadingTypography.font(defaultReaderSettings()).fontName)
        XCTAssertEqual(try service.settings().importedFont, ref)

        let library = ReaderFontLibrary(root: fonts, register: { _ in }, unregister: { _ in })
        library.loadIfNeeded()
        fails = true
        do {
            try await library.remove(resource, settings: store)
            XCTFail("Save must precede resource deletion")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(library.isAvailable(ref))
        XCTAssertEqual(store.value?.importedFont, ref)
        XCTAssertEqual(try decodeReaderFontManifest(json: String(contentsOf: manifest, encoding: .utf8)), [resource])
        fails = false
        let inUse = ReaderFontLibrary(root: fonts, register: { _ in }, unregister: { _ in throw CocoaError(.fileWriteNoPermission) })
        inUse.loadIfNeeded()
        do {
            try await inUse.remove(resource, settings: store)
            XCTFail("Unregister failure must retain the file")
        } catch {}
        XCTAssertNil(store.value?.importedFont)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(inUse.isAvailable(ref))
        try await store.selectFont(.imported(id: ref, fallback: .system))
        try await library.remove(resource, settings: store)
        XCTAssertNil(store.value?.importedFont)
        XCTAssertEqual(store.value?.font, .system)
        XCTAssertNil(try service.settings().importedFont)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(try decodeReaderFontManifest(json: String(contentsOf: manifest, encoding: .utf8)).isEmpty)
    }

    // S418: 设置连续编辑只发布最终已保存值，保存失败回退最后成功值；不锁 coalescing 写次数。
    @MainActor
    func testThemePreferenceFailureRollsBackToLastSavedEdit() async {
        let writer = ThemePreferenceWriterProbe()
        let store = ThemeStore(persistPreferences: writer.save)
        writer.snapshot = store.snapshot
        let firstWrite = expectation(description: "First write")
        let nextWrite = expectation(description: "Queued write")
        writer.started = { count in
            if count == 1 { firstWrite.fulfill() }
            if count == 2 { nextWrite.fulfill() }
        }
        store.update {
            $0.reduceMotion.toggle()
            $0 = try! setReaderPaletteTexture(preferences: $0, paletteId: "apricot-light", enabled: false)
        }
        let saved = store.snapshot.preferences
        await fulfillment(of: [firstWrite], timeout: 2)
        store.update {
            $0.readerMode = $0.readerMode == .dark ? .light : .dark
            $0 = try! setReaderPaletteTexture(preferences: $0, paletteId: "apricot-dark", enabled: false)
        }
        let newer = store.snapshot.preferences
        writer.succeed()
        await fulfillment(of: [nextWrite], timeout: 2)
        XCTAssertEqual(store.snapshot.preferences, newer)
        writer.fail()
        await store.flushPreferences()
        XCTAssertEqual(store.snapshot.preferences, saved)
        XCTAssertEqual(store.snapshot.preferences.readerPaletteTextures, saved.readerPaletteTextures)
        XCTAssertNotNil(store.error)
        XCTAssertFalse(store.saving)
    }
}

final class ReaderSettingsUserDataTests: UserDataFixture {
    // S484: 共享配色保存不带设备选择偏好，删除当前配色只让本机选择回退；Rust 编解码和 Swift 写入边界分开。
    @MainActor func testPaletteStorageDoesNotCaptureDevicePreferences() async throws {
        let (root, service, _, store) = try await editorFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var template = defaultThemeSnapshot().palettes[0]
        template.name = "Independent"
        template.colors.ink = template.colors.paper
        XCTAssertFalse(themeColorsReadable(c: template.colors))
        XCTAssertNil(validateThemePaletteDraft(name: template.name, colors: template.colors))
        let palette = try await service.themeData.savePalette(template, creating: true)
        let json = try encodeThemePalette(value: palette)
        let stored = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertNil(stored["preferences"])
        XCTAssertNil(stored["palettes"])
        var preferences = defaultThemeSnapshot().preferences
        XCTAssertEqual(ThemeDataAccess.paletteDeletionImpact(palette.id, in: preferences), .init(appSlots: false, readerSlots: false))
        XCTAssertNil(ThemeDataAccess.paletteDeletionImpact(palette.id, in: preferences).message)
        preferences.appLight = .palette(id: palette.id)
        XCTAssertEqual(ThemeDataAccess.paletteDeletionImpact(palette.id, in: preferences), .init(appSlots: true, readerSlots: false))
        var directlySelected = preferences
        directlySelected.readerLight = .palette(id: palette.id)
        XCTAssertEqual(ThemeDataAccess.paletteDeletionImpact(palette.id, in: directlySelected), .init(appSlots: true, readerSlots: true))
        directlySelected.appLight = .system
        XCTAssertEqual(ThemeDataAccess.paletteDeletionImpact(palette.id, in: directlySelected), .init(appSlots: false, readerSlots: true))
        preferences = try setReaderPaletteTexture(preferences: preferences, paletteId: "apricot-light", enabled: false)
        let selected = try await service.themeData.saveThemes(preferences)
        XCTAssertEqual(selected.preferences.appLight, .palette(id: palette.id))
        let reloaded = try await service.themeData.themes()
        XCTAssertEqual(reloaded.preferences.readerPaletteTextures, preferences.readerPaletteTextures)
        let deleted = try await service.themeData.deletePalette(palette.id)
        XCTAssertEqual(deleted.preferences.appLight, defaultThemeSnapshot().preferences.appLight)
        XCTAssertFalse(deleted.palettes.contains { $0.id == palette.id })
        XCTAssertEqual(deleted.preferences.readerPaletteTextures, preferences.readerPaletteTextures)
        var full = defaultThemeSnapshot()
        var values: [String: String] = [:]
        for index in 0..<64 {
            var custom = palette
            custom.id = "custom-limit-\(index)"
            full.palettes.append(custom)
            values["palette/" + custom.id] = try encodeThemePalette(value: custom)
        }
        XCTAssertEqual(ThemeDataAccess.paletteSaveIssue(in: full), .customLimit)
        let existing = try XCTUnwrap(full.palettes.last)
        XCTAssertNil(ThemeDataAccess.paletteSaveIssue(in: full, editing: existing), "The limit blocks creation, never editing")
        for (key, value) in values { try store.seedValue(key, value: value) }
        do {
            _ = try await service.themeData.savePalette(template, creating: true)
            XCTFail("Enforce current storage capacity")
        } catch PaletteSaveIssue.customLimit {}
        var renamed = existing
        renamed.name = "Edited at capacity"
        _ = try await service.themeData.savePalette(renamed, creating: false)
        _ = try await service.themeData.deletePalette(existing.id)
        do {
            _ = try await service.themeData.savePalette(renamed, creating: false)
            XCTFail("Missing edit targets must not become new palettes")
        } catch PaletteSaveIssue.missingTarget {}
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Review-\(root.lastPathComponent)"))
        let key = "Moonread.themePreferences"
        var future = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(try encodeThemePreferences(value: preferences).utf8)) as? [String: Any])
        future["reader_palette_textures"] = ["version": 2, "enabled_by_palette": [:]]
        let futureJSON = String(decoding: try JSONSerialization.data(withJSONObject: future), as: UTF8.self)
        for invalid in ["{", futureJSON] {
            defaults.set(invalid, forKey: key)
            do {
                _ = try await service.themeData.saveThemes(preferences)
                XCTFail("Unreadable preferences must block overwrite")
            } catch {}
            XCTAssertEqual(defaults.string(forKey: key), invalid)
        }
    }
}
