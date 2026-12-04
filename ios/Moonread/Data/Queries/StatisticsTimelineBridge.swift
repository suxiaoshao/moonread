import MoonreadData
import MoonreadStatistics

extension StatisticsSpan {
    static func merge(_ rows: [StatisticsTimelineRow]) throws -> StatisticsTimeline {
        try merge(
            rows.lazy.map { row in
                Self(
                    id: .init(kind: row.id.kind == .fact ? .fact : .segment, recordID: row.id.recordID), sessionID: row.sessionId,
                    key: row.contentKey, title: row.title, day: row.localDay,
                    offset: row.utcOffsetSeconds, preview: row.preview, start: row.startedMs,
                    end: row.endedMs, milliseconds: row.durationMs)
            }, sum: { try ReadingDayRows.sumMilliseconds($0) })
    }
}
