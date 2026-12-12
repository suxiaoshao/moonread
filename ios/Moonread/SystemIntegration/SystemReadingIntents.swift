import AppIntents
import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "继续阅读"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let message: String
        do {
            guard let recent = try await AppDataService.shared.scopedReads.recentLibrary(1).first else {
                try SystemReadingIntentDelivery.submit(.resume)
                return .result(dialog: "\(SystemReadingRouteError.noRecent.errorDescription!)")
            }
            let title: String
            if let id = try recent.systemReadingIdentity {
                title = try await AppDataService.shared.publication.resolveSystemReadingBook(id).title
            } else {
                title = recent.title
            }
            message = String(localized: "正在打开《\(title)》。")
        } catch { message = ReaderMessages.error(error) }
        try SystemReadingIntentDelivery.submit(.resume)
        return .result(dialog: "\(message)")
    }
}

struct OpenMyBookshelfIntent: AppIntent {
    static let title: LocalizedStringResource = "我的书架"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        try SystemReadingIntentDelivery.submit(.library)
        return .result()
    }
}
struct SearchSystemBooksIntent: AppIntent {
    static let title: LocalizedStringResource = "搜索小说"
    static let openAppWhenRun = true
    @Parameter(title: "关键词") var query: String?
    @MainActor func perform() async throws -> some IntentResult {
        try SystemReadingIntentDelivery.submit(.search(query ?? ""))
        return .result()
    }
}

enum SystemStatisticsPeriod: String, AppEnum {
    case today, week
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "统计时段")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.today: "今天", .week: "本周"]
    func bounds(now: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Int64> {
        StatisticsDates.systemReadingBounds(week: self == .week, now: now, calendar: calendar)
    }
}
/// Visual shortcut opens the overview; the separate query intent keeps Siri answers.
struct OpenReadingStatisticsIntent: AppIntent {
    static let title: LocalizedStringResource = "阅读统计"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        try SystemReadingIntentDelivery.submit(.statistics)
        return .result()
    }
}
struct ReadingStatisticsIntent: AppIntent {
    static let title: LocalizedStringResource = "查看阅读统计"
    @Parameter(title: "时段", default: .today) var period: SystemStatisticsPeriod
    static var parameterSummary: some ParameterSummary { Summary("查看 \(\.$period) 的阅读统计") }
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let service = AppDataService.shared
        // A partially understood projection must never be reported as zero reading.
        let bounds = period.bounds()
        let read = try await service.scopedReads.statisticsDayRead(first: bounds.lowerBound, last: bounds.upperBound)
        if let message = read.compatibilityNotice { throw SystemStatisticsError(message: message) }
        let duration = StatisticsDates.duration(try ReadingDayRows.sumMilliseconds(read.value.lazy.map(\.durationMs)))
        let answer =
            period == .today
            ? String(localized: "今天读了 \(duration)。", table: "SystemReading")
            : String(localized: "本周读了 \(duration)。", table: "SystemReading")
        return .result(value: answer, dialog: "\(answer)")
    }
}
private struct SystemStatisticsError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct MoonreadShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ContinueReadingIntent(), phrases: ["用\(.applicationName)继续阅读"], shortTitle: "继续阅读", systemImageName: "book.fill")
        AppShortcut(
            intent: OpenMyBookshelfIntent(), phrases: ["打开\(.applicationName)我的书架"], shortTitle: "我的书架", systemImageName: "books.vertical")
        AppShortcut(
            intent: SearchSystemBooksIntent(), phrases: ["用\(.applicationName)搜索小说"], shortTitle: "搜索小说", systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: OpenReadingStatisticsIntent(), phrases: ["查看\(.applicationName)阅读统计"], shortTitle: "阅读统计",
            systemImageName: "chart.bar.xaxis")
        AppShortcut(
            intent: OpenSystemBookIntent(), phrases: ["用\(.applicationName)打开\(\.$target)"], shortTitle: "打开小说",
            systemImageName: "book.closed")
    }
}

extension SystemReadingRouter {
    func receiveIntent() {
        guard let request = SystemReadingIntentDelivery.take() else { return }
        do {
            switch request {
            case .resume: submit(.continueReading)
            case .statistics: submit(.showStatistics)
            case .library: submit(.showLibrary)
            case .search(let query): submit(.searchBooks(query))
            case .book(let id): submit(.openBook(try SystemReadingBookID(rawValue: id)))
            }
        } catch { /* Malformed entity IDs never become paths or file imports. */  }
    }
}
