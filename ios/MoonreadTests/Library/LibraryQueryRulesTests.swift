import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadSearchText
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadLibrary

final class LibraryQueryRulesTests: XCTestCase {
    func testWorkflowLabelsResolveFromTheirShippedTablesInAllThreeLanguages() throws {
        let cases = [
            ("Localizable", "书架", "書架", "Library"),
            ("MetadataExchange", "请重新预览并确认。", "請重新預覽並確認。", "Open a new preview and confirm the import."),
            ("DataManagement", "清除小说信息", "清除小說資訊", "Clear Book Information"),
            ("DataManagement", "清理缓存", "清除快取", "Clear Cache"),
            ("FullIndex", "建立索引", "建立索引", "Build Index"),
            ("ShelfRecovery", "你之前添加过这些书架", "你之前加入過這些書架", "Shelves you added before"),
        ]
        for language in ["zh-Hans", "zh-Hant", "en"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for (table, source, traditional, english) in cases {
                XCTAssertNotNil(bundle.url(forResource: table, withExtension: "strings"))
                let expected = language == "zh-Hans" ? source : language == "zh-Hant" ? traditional : english
                let fallback = language == "zh-Hans" ? source : "<missing translation>"
                XCTAssertEqual(
                    bundle.localizedString(forKey: source, value: fallback, table: table),
                    expected, "\(language) / \(table) / \(source)")
            }
        }
    }

    func testEnglishCountResourcesSelectSingularAndIndependentPluralArguments() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let english = try XCTUnwrap(Bundle(path: path))
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(String(localized: "\(UInt64(0)) 本小说", bundle: english, locale: locale), "0 books")
        XCTAssertEqual(String(localized: "\(UInt64(1)) 本小说", bundle: english, locale: locale), "1 book")
        XCTAssertEqual(String(localized: "\(UInt64(2)) 本小说", bundle: english, locale: locale), "2 books")
        XCTAssertEqual(String(localized: "\(UInt64(1)) 个阅读日", bundle: english, locale: locale), "1 reading day")
        XCTAssertEqual(String(localized: "\(UInt64(2)) 个阅读日", bundle: english, locale: locale), "2 reading days")
        XCTAssertEqual(String(localized: "\(Int64(1)) 个阅读日 · \(Int64(2)) 本书", bundle: english, locale: locale), "1 reading day · 2 books")
        XCTAssertEqual(String(localized: "\(UInt64(1)) 字 · \(UInt64(2)) 章", bundle: english, locale: locale), "1 character · 2 chapters")
        XCTAssertEqual(String(localized: "\(UInt64(2)) 字 · \(UInt64(1)) 章", bundle: english, locale: locale), "2 characters · 1 chapter")
        XCTAssertEqual(String(localized: "\(Int64(1)) 本", table: "DataManagement", bundle: english, locale: locale), "1 book")
        XCTAssertEqual(String(localized: "清除 \(Int64(1)) 本", table: "DataManagement", bundle: english, locale: locale), "Clear 1 Book")
        XCTAssertEqual(String(localized: "清除 \(Int64(2)) 本", table: "DataManagement", bundle: english, locale: locale), "Clear 2 Books")
        XCTAssertEqual(String(localized: "删除 \(Int64(2)) 本", table: "DataManagement", bundle: english, locale: locale), "Delete 2 books")
        XCTAssertEqual(
            String(localized: "\(Int64(1)) 项需要处理", table: "DataManagement", bundle: english, locale: locale), "1 item needs attention")
        XCTAssertEqual(
            String(localized: "包含 \(Int64(1)) 本小说的阅读数据，其中 \(Int64(1)) 本在书架上", table: "DataManagement", bundle: english, locale: locale),
            "Reading data for 1 book; 1 on shelves.")
        XCTAssertEqual(
            String(localized: "已清理 \(Int64(1)) 本缓存，保留 \(Int64(2)) 本", table: "DataManagement", bundle: english, locale: locale),
            "Cleared cache for 1 book; kept 2")
        XCTAssertEqual(
            String(localized: "已索引 \(Int64(0)) / \(Int64(1)) 本", table: "FullIndex", bundle: english, locale: locale), "Indexed 0 / 1 book")
        XCTAssertEqual(
            String(localized: "已索引 \(Int64(1)) / \(Int64(2)) 本", table: "FullIndex", bundle: english, locale: locale), "Indexed 1 / 2 books"
        )
        XCTAssertEqual(
            String(localized: "有 \(Int64(1)) 本未索引", table: "ShelfRecovery", bundle: english, locale: locale), "1 book not indexed")
        XCTAssertEqual(String(localized: "导入备份", table: "DataManagement", bundle: english, locale: locale), "Import")

        // Settings/cache table ownership and missing labels must resolve from the shipped bundles.
        let labels: [(String, String, String, String)] = [
            ("DataManagement", "数据管理", "Data Management", "資料管理"),
            ("DataManagement", "清理缓存", "Clear Cache", "清除快取"),
            ("Localizable", "标签关系", "Tag Matching", "標籤關係"),
            ("Localizable", "格式", "Format", "格式"),
            (
                "Localizable", "使用此配色的应用槽位将恢复纸色，阅读槽位将恢复跟随应用。",
                "App slots using this palette will revert to Paper; reading slots will return to Follow App.",
                "使用此配色的應用程式槽位將恢復紙色，閱讀槽位將恢復跟隨應用程式。"
            ),
            ("Localizable", "回到正文", "Return to Reading", "回到正文"),
            ("Localizable", "导入", "Import", "匯入"),
            ("Localizable", "好", "OK", "好"),
            ("Localizable", "下载", "Download", "下載"),
            ("Localizable", "展开", "Expand", "展開"),
            ("Localizable", "字号", "Font Size", "字級"),
            ("Localizable", "行距", "Line Spacing", "行距"),
            ("Localizable", "段间距", "Paragraph Spacing", "段落間距"),
            ("Localizable", "左右边距", "Side Margins", "左右邊界"),
            ("Localizable", "最大行宽", "Maximum Line Width", "最大行寬"),
            ("Localizable", "打开 ${target}", "Open ${target}", "開啟 ${target}"),
            ("Localizable", "显示 ${book}", "Show ${book}", "顯示 ${book}"),
            ("Localizable", "查看 ${period} 的阅读统计", "View reading statistics for ${period}", "查看 ${period} 的閱讀統計"),
        ]
        for (language, identifier) in [("en", "en_US"), ("zh-Hant", "zh_TW")] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for (table, key, en, hant) in labels {
                let expected = language == "en" ? en : hant
                XCTAssertEqual(
                    String(localized: String.LocalizationValue(key), table: table, bundle: bundle, locale: Locale(identifier: identifier)),
                    expected, "\(language) / \(table) / \(key)")
            }
        }
    }

}
