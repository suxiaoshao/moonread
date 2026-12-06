import Foundation
import ImageIO
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import UIKit
import UniformTypeIdentifiers
import WidgetKit

struct SystemReadingDerivedCover: Sendable {
    let reference: SystemReadingSnapshot.CoverThumbnail
    let data: Data
    static func encode(_ image: CGImage, sha: String, pixels: Int) -> Self? {
        guard image.width <= pixels, image.height <= pixels, pixels <= 384 else { return nil }
        let alpha = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, (alpha ? UTType.png : .jpeg).identifier as CFString, 1, nil) else {
            return nil
        }
        // Encoding decoded pixels rather than source properties strips EXIF/GPS.
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(output), data.length <= SystemReadingSnapshotFile.maximumCoverBytes else { return nil }
        return .init(
            reference: .init(
                fileName: "cover-\(sha)-r1-\(pixels).\(alpha ? "png" : "jpg")", revision: "r1-" + sha,
                pixelWidth: image.width, pixelHeight: image.height), data: data as Data)
    }
}

extension SystemReadingSnapshotFile {
    static let coverBudget = 32 * 1024 * 1024
    func publishCover(_ value: SystemReadingDerivedCover) throws {
        guard let target = coverURL(value.reference), value.data.count <= Self.maximumCoverBytes else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(
            at: coversDirectory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        if !FileManager.default.fileExists(atPath: target.path) {
            try value.data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
    func cleanupCovers(current: Set<String>, previous: Set<String>) {
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: coversDirectory, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)
        else { return }
        var keep = current
        var used = urls.filter { keep.contains($0.lastPathComponent) }.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where previous.contains(url.lastPathComponent) && !keep.contains(url.lastPathComponent) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Self.coverBudget
            if used + size <= Self.coverBudget {
                keep.insert(url.lastPathComponent)
                used += size
            }
        }
        for url in urls where url.lastPathComponent.hasPrefix("cover-") && !keep.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

extension SystemPublicationCoordinator {
    func systemDerivedCover(_ cover: BookCoverAsset) async -> SystemReadingDerivedCover? {
        for pixels in [384, 274, 192] {
            guard !Task.isCancelled else { return nil }
            guard let image = try? await metadata.coverImage(cover, pixels: pixels, exactSize: true),
                let cgImage = image.cgImage
            else { continue }
            let value = await Task.detached(executorPreference: BlockingWork.background, priority: .utility) {
                SystemReadingDerivedCover.encode(cgImage, sha: cover.sha256, pixels: pixels)
            }.value
            if let value, value.data.count <= 128 * 1024 || pixels == 192 { return value }
        }
        return nil
    }
    /// Configuration lookup is independent of publication: a slow/failed system
    /// request cannot prevent the App from publishing a usable catalogue.
    func refreshSystemWidgetConfigurations() {
        guard libraryDirectoryOverride == nil, launchEnvironment.uiTestSession == nil, let scope = systemPublication.catalog?.scope else {
            return
        }
        Task { [weak self] in
            let ids: [String]? = await Self.configuredSystemWidgetBooks()
            guard let ids else { return }
            await self?.acceptSystemWidgetConfigurations(ids, scope: scope)
        }
    }
    @MainActor private static func configuredSystemWidgetBooks() async -> [String]? {
        guard let values = try? await WidgetCenter.shared.currentConfigurations() else { return nil }
        return values.compactMap { info in
            let configuration = info.widgetConfigurationIntent(of: ReadingWidgetConfiguration.self)
            return configuration?.content == .book ? configuration?.book?.id : nil
        }
    }
    private func acceptSystemWidgetConfigurations(_ ids: [String], scope: String) {
        guard systemPublication.catalog?.scope == scope, systemPublication.catalog?.configuredBooks != ids else { return }
        systemPublication.catalog?.configuredBooks = ids
        scheduleSystemReadingCatalog()
    }
    func refreshSystemWidgetCalendarIfNeeded() {
        if systemPublication.catalog?.statisticsSnapshot?.statistics?.isCurrent(at: Date()) != true {
            scheduleSystemWidgetStatistics(immediate: true)
        }
    }

    func publishSystemWidgetStatistics(_ snapshot: SystemReadingStatisticsSnapshot, file: SystemReadingSnapshotFile) throws {
        guard let current = systemPublication.catalog, current.scope == snapshot.storeScope else { return }
        let previous = current.statisticsSnapshot
        let changed =
            previous == nil || previous?.appearance != snapshot.appearance
            || !SystemReadingWidgetModel.statisticsDisplayEqual(previous?.statistics, snapshot.statistics)
        // generatedAt alone isn't a display change, and needn't rewrite this file.
        guard changed else { return }
        try file.publishStatistics(snapshot)
        systemPublication.catalog?.statisticsSnapshot = snapshot
        requestSystemStatisticsWidgetReload(scope: snapshot.storeScope)
    }

    func requestSystemStatisticsWidgetReload(scope: String) {
        guard libraryDirectoryOverride == nil, launchEnvironment.uiTestSession == nil else { return }
        Task { @MainActor [weak self] in
            guard await self?.systemStatisticsScopeIsCurrent(scope) == true else { return }
            WidgetCenter.shared.reloadTimelines(ofKind: SystemReadingWidgetModel.statisticsKind)
        }
    }

    private func systemStatisticsScopeIsCurrent(_ scope: String) -> Bool { systemPublication.catalog?.scope == scope }
    func systemWidgetAppearance() async -> SystemReadingSnapshot.Appearance? {
        guard let value = try? await reads.facade.requireService().themeData.themes() else { return nil }
        let preferredDark: Bool? =
            switch value.preferences.appMode {
            case .system: nil
            case .light: false
            case .dark: true
            }
        guard let light = try? resolveThemes(value: value, system: .light, highContrast: false).app,
            let dark = try? resolveThemes(value: value, system: .dark, highContrast: false).app
        else { return nil }
        return await MainActor.run {
            func tokens(_ plan: ResolvedTheme) -> SystemReadingSnapshot.Appearance.Tokens {
                let theme = ThemeSurface(plan: plan)
                return .init(
                    canvas: theme.canvas.opaqueRGB, paper: theme.paper.opaqueRGB, ink: theme.ink.opaqueRGB,
                    secondary: theme.secondary.opaqueRGB, accent: theme.accent.opaqueRGB,
                    accentSurface: theme.accentSurface.opaqueRGB, onAccent: theme.onAccent.opaqueRGB, border: theme.border.opaqueRGB)
            }
            return .init(
                light: light.colors == nil ? nil : tokens(light), dark: dark.colors == nil ? nil : tokens(dark),
                preferredDark: preferredDark)
        }
    }
    func systemWidgetStatistics(now: Date = Date(), calendar: Calendar = .current) async throws -> SystemReadingSnapshot.Statistics {
        try Task.checkCancellation()
        let today = StatisticsDates.day(now, calendar: calendar)
        let until = calendar.dateInterval(of: .day, for: now)?.end ?? now
        let enabled = try await reads.facade.requireService().reader.statisticsPreferences().enabled
        func result(_ status: String, summary: StatisticsWidgetSummary? = nil) -> SystemReadingSnapshot.Statistics {
            .init(
                status: status, generatedAt: now, localDay: today, validUntil: until,
                timeZoneID: calendar.timeZone.identifier, calendarID: String(describing: calendar.identifier),
                firstWeekday: calendar.firstWeekday, recordingEnabled: enabled,
                todayDurationMs: summary?.todayDurationMs, weekDurationMs: summary?.weekDurationMs,
                currentStreakDays: summary?.currentStreakDays,
                days: summary?.days.map { .init(localDay: $0.day, durationMs: $0.durationMs) })
        }
        do {
            let week = StatisticsDates.systemReadingBounds(week: true, now: now, calendar: calendar)
            guard let summary = try await reads.fixedWidgetStatistics(today: today, weekStart: week.lowerBound) else {
                return result("incomplete")
            }
            return result(!enabled && !summary.hasReadingHistory ? "notEnabled" : "ready", summary: summary)
        } catch let error as UserSyncCompatibilityError where error.reason == .newerFormat {
            try Task.checkCancellation()
            return result("incomplete")
        } catch is CancellationError { throw CancellationError() } catch {
            try Task.checkCancellation()
            return result("unavailable")
        }
    }
}
