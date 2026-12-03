@preconcurrency import AppIntents
import Foundation
import MoonreadCoreBindings
import WidgetKit

extension SystemPublicationCoordinator {
    /// Independent, bounded platform consumers. After a suspension each
    /// chain uses the latest published envelope, rather than queueing one
    /// task and holding one catalogue for every revision.
    func systemReadingSnapshotPublished(_ snapshot: SystemReadingSnapshot) {
        guard libraryDirectoryOverride == nil, launchEnvironment.uiTestSession == nil, systemSnapshotIsCurrent(snapshot) else { return }
        if systemPublication.spotlightTask == nil {
            systemPublication.spotlightTask = Task { [weak self] in await self?.submitLatestSystemSpotlight() }
        }
        if systemPublication.exposureTask == nil {
            systemPublication.exposureTask = Task { [weak self] in await self?.submitLatestSystemExposure() }
        }
    }

    private func submitLatestSystemSpotlight() async {
        defer { systemPublication.spotlightTask = nil }
        var submitted: UUID?
        while let snapshot = systemPublication.catalog?.displaySnapshot, snapshot.generation != submitted, !Task.isCancelled {
            submitted = snapshot.generation
            do { try await reconcileSystemSpotlight(snapshot) } catch {
                if systemSnapshotIsCurrent(snapshot) {
                    reportSystemSpotlightProgress(String(localized: "系统搜索提交失败，请重试。"))
                    recordSystemExposureError(error)
                }
            }
        }
    }

    private func submitLatestSystemExposure() async {
        defer { systemPublication.exposureTask = nil }
        var submitted: UUID?
        while let snapshot = systemPublication.catalog?.displaySnapshot, snapshot.generation != submitted, !Task.isCancelled {
            submitted = snapshot.generation
            guard await requestSystemWidgetReload(snapshot) else { continue }
            // Siri revoke remains ordered, independent of Spotlight.
            await reconcileSystemReadingDonations(snapshot)
            await donatePendingSystemReading(snapshot)
        }
    }

    @discardableResult
    func requestSystemWidgetReload(
        _ snapshot: SystemReadingSnapshot,
        using reload: @MainActor @Sendable ([String]) -> Void = { kinds in
            for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        }
    ) async -> Bool {
        guard systemSnapshotIsCurrent(snapshot) else { return false }
        let kinds = SystemReadingWidgetModel.reloadKinds(from: systemPublication.widgetReloadSnapshot, to: snapshot)
            .filter { $0 != SystemReadingWidgetModel.statisticsKind }
        if !kinds.isEmpty {
            await reload(kinds)
            // A skipped publication never advances this comparison baseline.
            // Record requests, not assumptions about WidgetKit's later display.
            systemPublication.widgetReloadSnapshot = snapshot
        }
        return true
    }

    func systemSnapshotIsCurrent(_ snapshot: SystemReadingSnapshot) -> Bool {
        systemPublication.catalog?.scope == snapshot.storeScope && systemPublication.catalog?.publishedGeneration == snapshot.generation
    }
    private func recordSystemExposureError(_ error: Error) {
        systemPublication.readingLastError = Self.systemReadingRefreshMessage(error)
        NotificationCenter.default.post(name: .systemReadingCatalogChanged, object: nil)
    }
    func clearLegacyDonations() async throws {
        try await IntentDonationManager.shared.deleteDonations(matching: .intentType(OpenSystemBookIntent.self))
    }
    private func reconcileSystemReadingDonations(_ snapshot: SystemReadingSnapshot) async {
        guard systemPublication.catalog?.scope == snapshot.storeScope else { return }
        do {
            guard let index = try reads.scope.readAdmission(requiresUsers: false)?.index else { throw CancellationError() }
            var state = try index.systemSubmission("siri")
            if state.scope != snapshot.storeScope {
                try await IntentDonationManager.shared.deleteDonations(matching: .intentType(OpenSystemBookIntent.self))
                state = .init(scope: snapshot.storeScope)
                try index.saveSystemSubmission("siri", state: state)
            }
            let allowed = Set(snapshot.books.filter(\.allowsAutomaticExposure).map(\.id))
            for id in state.ids where !allowed.contains(id) {
                try await IntentDonationManager.shared.deleteDonations(
                    matching: .entityIdentifier(EntityIdentifier(for: SystemBookEntity.self, identifier: id)))
                state.ids.removeAll { $0 == id }
                try index.saveSystemSubmission("siri", state: state)
            }
        } catch {
            // IDs remain recorded until a revoke succeeds; next foreground/publication retries.
            // Optional system suggestions never block reading or modify user facts.
            recordSystemExposureError(error)
        }
    }
    func systemReadingBegan(_ bookID: String) {
        guard libraryDirectoryOverride == nil, launchEnvironment.uiTestSession == nil, systemPublication.catalog?.accountPending == false,
            let index = (try? reads.scope.readAdmission(requiresUsers: false))?.index,
            case .formal(let sha) = try? index.resolveBookIdentity(bookId: bookID).key
        else { return }
        // Only the latest actually opened book needs a suggestion. A reader
        // never waits for a catalogue, thumbnail or platform callback.
        systemPublication.catalog?.pendingDonation = SystemReadingLink.bookIDPrefix + sha
        scheduleSystemReadingCatalog()
    }

    private func donatePendingSystemReading(_ snapshot: SystemReadingSnapshot) async {
        guard systemSnapshotIsCurrent(snapshot), systemPublication.catalog?.accountPending == false,
            let target = systemPublication.catalog?.pendingDonation
        else { return }
        systemPublication.catalog?.pendingDonation = nil
        guard let book = snapshot.books.first(where: { $0.id == target && $0.allowsAutomaticExposure }) else { return }
        await donateSystemReading(book, scope: snapshot.storeScope)
    }

    private func donateSystemReading(_ book: SystemReadingSnapshot.Book, scope: String) async {
        let policy = systemExposurePolicy()
        guard policy.systemSearchEnabled, systemPublication.catalog?.scope == scope, systemPublication.catalog?.accountPending == false,
            let snapshot = systemPublication.catalog?.displaySnapshot, snapshot.exposurePolicy == policy,
            snapshot.books.contains(where: { $0.id == book.id && $0.allowsAutomaticExposure })
        else { return }
        do {
            guard let index = try reads.scope.readAdmission(requiresUsers: false)?.index else { throw CancellationError() }
            var state = try index.systemSubmission("siri")
            guard state.scope == scope else { return }  // A failed old-scope revocation must finish first.
            // Record before awaiting the system, so an interrupted donation can still be revoked.
            if !state.ids.contains(book.id) {
                state.ids.append(book.id)
                try index.saveSystemSubmission("siri", state: state)
            }
            _ = try await IntentDonationManager.shared.donate(intent: OpenSystemBookIntent(target: .init(book: book)))
            if systemPublication.catalog?.scope != scope || systemPublication.catalog?.accountPending == true
                || systemExposurePolicy() != policy
            {
                try await IntentDonationManager.shared.deleteDonations(
                    matching: .entityIdentifier(EntityIdentifier(for: SystemBookEntity.self, identifier: book.id)))
            }
        } catch { recordSystemExposureError(error) }
    }
}
