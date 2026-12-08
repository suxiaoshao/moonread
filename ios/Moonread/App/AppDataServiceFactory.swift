import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadLibrary
import MoonreadReader

enum AppDataServiceFactory {
    static func make(launchEnvironment: LaunchEnvironment) -> AppDataService {
        #if DEBUG
            if launchEnvironment.has(.storeScreenshots), let session = launchEnvironment.uiTestSession?.uuidString {
                let suite = "Moonread.StoreShots." + session
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "Moonread-StoreShots-" + session, isDirectory: true)
                let service = AppDataService(libraryDirectory: root, sourceDefaultsSuite: suite, launchEnvironment: launchEnvironment)
                guard let capture = service.storeShotCapture else { preconditionFailure("Missing screenshot capture configuration") }
                UserDefaults(suiteName: "Moonread.AI.UITest-" + session)!.set(
                    StoreShotScene.scene(for: capture) == .recap, forKey: "Moonread.ai.enabled.v1")
                UserDefaults.standard.set(ReadingSettingsTab.typography.rawValue, forKey: "readingSettingsTab")
                var snapshot = defaultThemeSnapshot()
                let dark = capture.appearance == "dark"
                snapshot.preferences.appMode = dark ? .dark : .light
                if dark {
                    snapshot.preferences.appDark = .palette(id: capture.appPalette)
                } else {
                    snapshot.preferences.appLight = .palette(id: capture.appPalette)
                }
                guard let reader = snapshot.palettes.first(where: { $0.id == capture.readerPalette }) else {
                    preconditionFailure("Unknown screenshot reader palette")
                }
                snapshot.preferences.readerMode = reader.appearance == .dark ? .dark : .light
                if reader.appearance == .dark {
                    snapshot.preferences.readerDark = .palette(id: reader.id)
                } else {
                    snapshot.preferences.readerLight = .palette(id: reader.id)
                }
                do {
                    let supported = builtinReaderTextures().contains { $0.paletteId == capture.readerPalette }
                    if supported {
                        snapshot.preferences = try setReaderPaletteTexture(
                            preferences: snapshot.preferences, paletteId: capture.readerPalette, enabled: capture.readerTextureEnabled)
                    } else {
                        precondition(!capture.readerTextureEnabled, "Unsupported screenshot texture palette")
                    }
                    _ = try encodeThemeSnapshot(value: snapshot)
                } catch { preconditionFailure("Invalid screenshot theme configuration: \(error)") }
                UserDefaults(suiteName: suite)!.set(
                    try! encodeThemePreferences(value: snapshot.preferences), forKey: "Moonread.themePreferences")
                UserDefaults.standard.set(try! encodeThemeSnapshot(value: snapshot), forKey: "Moonread.appearanceCache." + session)
                return service
            }
            if let session = launchEnvironment.uiTestSession?.uuidString, let fixture = launchEnvironment.readerSettingsFixture,
                let value = try? decodeReaderSettings(json: fixture), let settings = try? encodeReaderSettings(value: value)
            {
                let suite = "Moonread.ReaderSettings.UITest." + session
                let defaults = UserDefaults(suiteName: suite)!
                if defaults.string(forKey: "Moonread.readerSettings") == nil {
                    defaults.set(settings, forKey: "Moonread.readerSettings")
                }
                return AppDataService(sourceDefaultsSuite: suite, launchEnvironment: launchEnvironment)
            }
            if let session = launchEnvironment.uiTestSession?.uuidString {
                let defaults = UserDefaults.standard
                let key = "Moonread.uiTest.readingSettingsSession.v1"
                if defaults.string(forKey: key) != session {
                    // A new test starts at the product defaults. Relaunches within the
                    // same UUID retain changes so persistence remains testable.
                    defaults.removeObject(forKey: "Moonread.readerSettings")
                    defaults.removeObject(forKey: "readingSettingsTab")
                    defaults.set(session, forKey: key)
                }
            }
            if launchEnvironment.has(.libraryTrash), launchEnvironment.session != nil, let session = launchEnvironment.sessionArgument {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("Moonread-Library-" + session)
                return AppDataService(
                    launchEnvironment: launchEnvironment,
                    libraryDeletion: { url, permanently in
                        // Deterministic A-line UI fixture only. Ordinary launches and
                        // provider/system-integration checks always use real trashItem.
                        guard !permanently, url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
                            !url.pathComponents.contains(".Trash")
                        else { throw LibraryFileError.invalidDestination }
                        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
                        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(
                            at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
                    })
            }
        #endif
        #if READER_OPEN_DIAGNOSTICS
            if launchEnvironment.readerOpen.benchmark, let session = launchEnvironment.readerOpen.session?.uuidString {
                let suite = "Moonread.ReaderOpen." + session
                if let settings = UserDefaults.standard.string(forKey: "Moonread.readerSettings") {
                    UserDefaults(suiteName: suite)?.set(settings, forKey: "Moonread.readerSettings")
                }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "Moonread-ReaderOpen-" + session, isDirectory: true)
                return AppDataService(libraryDirectory: directory, sourceDefaultsSuite: suite, launchEnvironment: launchEnvironment)
            }
        #endif
        return AppDataService(
            launchEnvironment: launchEnvironment, readingCloudEnvironment: CloudConfiguration.readingEnvironment ?? .production)
    }
}
