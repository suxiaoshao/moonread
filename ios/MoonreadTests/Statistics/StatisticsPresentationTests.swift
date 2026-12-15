import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import MoonreadLibrary
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadData
@testable import MoonreadStatistics

final class StatisticsColumnTests: XCTestCase {
    func testDateAndChartShareLaneAndNarrowDivisionUsesOnlyWiderSide() {
        for day in [false, true] {
            let division = CGRect(x: 455.5, y: 0, width: 40, height: 669)
            let columns = StatisticsColumns(width: 867, day: day, division: division)
            let result = columns.frames { _, _ in 100 }
            XCTAssertEqual(result[0].maxX, division.minX)
            XCTAssertEqual(result[1].maxX, division.minX)
            XCTAssertEqual(result[2].minX, division.maxX)
            XCTAssertGreaterThan(result[1].minY, result[0].maxY)
            for fold in [division, division.offsetBy(dx: -275, dy: 0)] {
                let narrow = StatisticsColumns(width: 680, day: day, division: fold).frames { _, _ in 70 }
                XCTAssertTrue(narrow.allSatisfy { !$0.intersects(fold) && $0.width >= 400 })
                XCTAssertGreaterThan(narrow[2].minY, narrow[1].maxY)
            }
        }
    }
    func testOrdinaryWindowsKeepReadingOrderAndColumnBreakpoint() {
        let phone = StatisticsColumns(width: 390, day: false, division: nil).frames { _, _ in 80 }
        XCTAssertEqual(phone.map(\.minY), [0, 108, 204])
        let wide = StatisticsColumns(width: 1200, day: false, division: nil).frames { _, _ in 80 }
        XCTAssertEqual(wide[0].width, 380)
        XCTAssertEqual(wide[1].minY, 0)
        XCTAssertEqual(wide[2].minX, wide[1].minX)
    }
}

final class StatisticsPresentationTests: ReaderIntegrationFixture {

    @MainActor
    func testFileOnlyStatisticsRouteRecoversAfterPreparingForMetadataEditing() async throws {
        let (root, service, _, suite) = try introductionFixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let file = root.appendingPathComponent("library/synthetic.txt")
        try Data("第一章 合成章节\n用于统计身份回归的原创正文。\n".utf8).write(to: file)
        _ = try await service.shelf.scanLibraryShelf("builtin")
        let entries = try await service.scopedReads.libraryEntries(.init(shelfID: "builtin"))
        let entry = try XCTUnwrap(entries.first { !$0.directory })
        let route = StatisticsRoute(target: .file(fileId: entry.id), title: "Synthetic")
        XCTAssertNil(entry.readingKey)
        XCTAssertNil(entry.bookId)
        let information = BookInformationModel(service: service)
        let model = StatisticsModel(source: service.statisticsDataSource())
        let month = StatisticsWindow(period: .month, date: Date(timeIntervalSince1970: 1_800_000_000))
        await information.load(route.informationTarget)
        XCTAssertNil(information.error)
        let scope = model.scope(month, target: .book(route.target))
        let other = StatisticsRoute(target: .file(fileId: "other-file"), title: route.title)
        XCTAssertNotEqual(scope, model.scope(month, target: .book(other.target)))
        let observation = Task { await model.observe(scope) }
        defer { observation.cancel() }
        await awaitState { model.state(scope).content?.waitingForIdentity == true }
        XCTAssertTrue(model.state(scope).content?.waitingForIdentity == true)

        information.prepareEditing(route.informationTarget)
        await awaitState { (information.draft != nil && model.state(scope).key != nil) || information.error != nil }
        XCTAssertNil(information.error)
        XCTAssertNotNil(information.draft)
        let sha = try XCTUnwrap(information.contentSHA(for: route.informationTarget))
        XCTAssertTrue(information.chapters.isEmpty, "Statistics must not wait for the separate chapter load")
        await model.load(month, target: .book(route.target))
        XCTAssertEqual(model.scope(month, target: .book(route.target)), scope, "Preparation does not replace the original file target")
        XCTAssertNotNil(model.state(month, target: .book(route.target)).overview)
        XCTAssertNil(model.state(month, target: .book(route.target)).error)
        XCTAssertEqual(model.state(month, target: .book(route.target)).key, .formal(sha256: sha))
        let year = StatisticsWindow(period: .year, date: month.date)
        await model.load(year, target: .book(route.target))
        XCTAssertNotNil(model.state(year, target: .book(route.target)).overview)
        XCTAssertNil(model.state(year, target: .book(route.target)).error)
        XCTAssertNil(information.contentSHA(for: other.informationTarget))
        await information.finishPreparationForDataDeletion()
    }
    @MainActor
    private func rangeContent(_ total: UInt64) -> StatisticsModel.Content {
        .init(
            payload: .overview(
                .init(totalDurationMs: total, books: [], days: [], preferences: .init(enabled: true, generation: 0)), .notRequested))
    }

    @MainActor
    func testStatisticsInFlightRangesAreSharedAndInvalidatedCompletionsStayDiscarded() async {
        let started = expectation(description: "two distinct ranges started")
        started.expectedFulfillmentCount = 2
        let restarted = expectation(description: "invalidated range restarted")
        var reads = 0
        var gates: [StatisticsModel.Scope: [CheckedContinuation<StatisticsModel.Content, Error>]] = [:]
        let model = StatisticsModel(
            source: AppDataService.shared.statisticsDataSource(notifications: NotificationCenter()),
            fetch: { scope in
                reads += 1
                return try await withCheckedThrowingContinuation { continuation in
                    gates[scope, default: []].append(continuation)
                    if reads <= 2 { started.fulfill() } else if reads == 3 { restarted.fulfill() }
                }
            })
        let date = ISO8601DateFormatter().date(from: "2026-10-05T12:00:00Z")!
        let month = StatisticsWindow(period: .month, date: date)
        let year = StatisticsWindow(period: .year, date: date)
        let a = model.request(month, target: nil)!
        let sameA = model.request(month, target: nil)!
        let b = model.request(year, target: nil)!
        XCTAssertTrue(model.state(month, target: nil).loading)
        XCTAssertTrue(model.state(year, target: nil).loading)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(reads, 2, "The duplicate month request shares its running query")
        let monthScope = model.scope(month, target: nil), yearScope = model.scope(year, target: nil)
        gates[monthScope]![0].resume(returning: rangeContent(100))
        await a.value
        await sameA.value
        XCTAssertEqual(model.state(month, target: nil).overview?.totalDurationMs, 100)
        XCTAssertTrue(model.state(year, target: nil).loading)
        XCTAssertNil(model.state(year, target: nil).overview, "No month numbers under the year range")
        model.restartObservation()
        let newB = model.request(year, target: nil)!
        await fulfillment(of: [restarted], timeout: 2)
        // A backend which finishes despite cancellation cannot restore invalid data.
        gates[yearScope]![0].resume(returning: rangeContent(200))
        await b.value
        XCTAssertNil(model.state(year, target: nil).overview)
        XCTAssertTrue(model.state(year, target: nil).loading)
        gates[yearScope]![1].resume(returning: rangeContent(300))
        await newB.value
        XCTAssertEqual(model.state(year, target: nil).overview?.totalDurationMs, 300)
        XCTAssertFalse(model.state(year, target: nil).loading)
        await model.load(year, target: nil)
        XCTAssertEqual(reads, 3)
        model.restartObservation()
        let cancelled = model.request(year, target: nil)!
        for _ in 0..<200 where gates[yearScope]!.count < 3 { await Task.yield() }
        guard gates[yearScope]!.count == 3 else { return XCTFail("Cancellation read did not start") }
        model.cancel()
        gates[yearScope]![2].resume(returning: rangeContent(999))
        await cancelled.value
        XCTAssertEqual(model.state(year, target: nil).overview?.totalDurationMs, 300)
        XCTAssertFalse(model.state(year, target: nil).loading)
    }

    // S361: 本应用展示窗口按阅读地点公历日构造，固定跨月/跨年两个输入；删除统计值重算，补零仅在当前 Swift 展示 owner 测。
    @MainActor
    func testStatisticsDayUsesGregorianDateAtReadingLocation() {
        let utc = ISO8601DateFormatter().date(from: "2026-10-01T02:00:00Z")!
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let day = StatisticsDates.day(utc, calendar: calendar)
        let parts = StatisticsDates.civilCalendar.dateComponents(
            [.year, .month, .day], from: StatisticsDates.date(day))
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 9)
        XCTAssertEqual(parts.day, 30)
        XCTAssertEqual(StatisticsDates.duration(59_000), String(localized: "不足 1 分钟"))
        do {

            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
            calendar.firstWeekday = 2
            func civil(_ y: Int, _ m: Int, _ d: Int) -> Int64 {
                StatisticsDates.civilDay(
                    StatisticsDates.civilCalendar.date(from: DateComponents(year: y, month: m, day: d))!)
            }
            let today = civil(2026, 10, 5)
            // Seven local days ending with today, independent of the week's start.
            XCTAssertEqual(
                StatisticsWindow(period: .recent).bounds(today: today, calendar: calendar),
                civil(2026, 9, 29)...today)
            XCTAssertFalse(StatisticsWindow(period: .recent).canAdvance(today: today))
            // Calendar months and years follow the local calendar, including the evening of the last day.
            let evening = ISO8601DateFormatter().date(from: "2026-09-30T15:30:00Z")!  // 23:30 in Shanghai
            var month = StatisticsWindow(period: .month, date: evening)
            XCTAssertEqual(
                month.bounds(today: today, calendar: calendar), civil(2026, 9, 1)...civil(2026, 9, 30))
            XCTAssertTrue(month.canAdvance(today: today))
            month.shift(1, calendar: calendar)
            XCTAssertEqual(
                month.bounds(today: today, calendar: calendar), civil(2026, 10, 1)...civil(2026, 10, 31))
            XCTAssertFalse(month.canAdvance(today: today))
            let year = StatisticsWindow(period: .year, date: evening)
            XCTAssertEqual(
                year.bounds(today: today, calendar: calendar), civil(2026, 1, 1)...civil(2026, 12, 31))
            var recent = StatisticsWindow(period: .recent, date: evening)
            recent.shift(-1, calendar: calendar)
            XCTAssertEqual(recent, .recent, "The recent window has no historical date to step through")

        }
        do {

            func civil(_ y: Int, _ m: Int, _ d: Int) -> Int64 {
                StatisticsDates.civilDay(
                    StatisticsDates.civilCalendar.date(from: DateComponents(year: y, month: m, day: d))!)
            }
            let today = civil(2026, 10, 5)
            let days = [
                StatisticsDay(day: civil(2026, 10, 1), durationMs: 60_000, bookCount: 1),
                StatisticsDay(day: today, durationMs: 120_000, bookCount: 2),
                StatisticsDay(day: civil(2026, 2, 28), durationMs: 30_000, bookCount: 1),
                StatisticsDay(day: civil(2024, 6, 1), durationMs: 10_000, bookCount: 1),
            ]
            let week = StatisticsBuckets.days(days, range: (today - 6)...today)
            XCTAssertEqual(week.count, 7)
            XCTAssertEqual(
                week.map(\.durationMs), [0, 0, 60_000, 0, 0, 0, 120_000],
                "Days without reading stay visible as zero")
            let months = StatisticsBuckets.months(
                days, year: civil(2026, 1, 1)...civil(2026, 12, 31), today: today)
            XCTAssertEqual(months.count, 10, "Months after the current one have not happened")
            XCTAssertEqual(months[1].first, civil(2026, 2, 1))
            XCTAssertEqual(months[1].last, civil(2026, 2, 28))
            XCTAssertEqual(months[1].durationMs, 30_000)
            XCTAssertEqual(months[9].durationMs, 180_000)
            let years = StatisticsBuckets.years(days, today: today)
            XCTAssertEqual(
                years.map(\.durationMs), [10_000, 0, 210_000],
                "Every year from the first reading through now")
            XCTAssertTrue(StatisticsBuckets.years([StatisticsDay](), today: today).isEmpty)
            let currentYear = days.filter { $0.day >= civil(2026, 1, 1) }
            let rhythm = StatisticsRhythm(
                period: .all, bounds: 0...today, days: currentYear, today: today, book: nil,
                theme: ThemeSurface.initial.statisticsAppearance
            ) { _ in }
            XCTAssertTrue(rhythm.hasContent, "An all-time range with a single year still has a chart")
            XCTAssertEqual(
                StatisticsDates.axisSteps(72), [0, 30, 60, 90], "Gridlines stay on round minutes")
            XCTAssertEqual(StatisticsDates.axisSteps(148), [0, 60, 120, 180])

        }
    }
}

final class StatisticsFixedReadTests: XCTestCase {
    func testTimelineUsesSettledDurationAndOriginalAdjacencyAcrossTypes() throws {
        let key = String(repeating: "a", count: 64)
        func row(kind: String, start: Int64, end: Int64, duration: UInt64, offset: Int = 0) throws -> StatisticsTimelineRow {
            try .init(
                .init(
                    kind: kind, recordID: "same", readingKey: key, bodyID: nil, sessionID: "shared", title: "Synthetic",
                    localDay: 1, utcOffsetSeconds: offset, preview: false, startedMs: start, endedMs: end,
                    durationMs: duration, firstExposureStart: 0))
        }
        let legacy = try row(kind: "fact", start: 100, end: 200, duration: 80)
        let adjacent = try row(kind: "segment", start: 202, end: 240, duration: 23)
        let joined = try StatisticsSpan.merge([legacy, adjacent])
        XCTAssertEqual(joined.spans.map(\.milliseconds), [103])
        XCTAssertEqual(joined.spans.first?.id.kind, .fact)
        XCTAssertEqual(joined.durationMs, 103)
        let differentZone = try row(kind: "segment", start: 202, end: 240, duration: 23, offset: 3600)
        let separated = try StatisticsSpan.merge([legacy, differentZone])
        XCTAssertEqual(Set(separated.spans.map(\.id)).count, 2, "The same string ID in two families is not a UI collision")
        XCTAssertEqual(try StatisticsSpan.merge([legacy, row(kind: "segment", start: 203, end: 240, duration: 23)]).spans.count, 2)
        XCTAssertThrowsError(try StatisticsSpan.merge([legacy, row(kind: "segment", start: 202, end: 240, duration: UInt64.max)]))
    }
}
