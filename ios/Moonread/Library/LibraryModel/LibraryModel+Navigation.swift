import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadReader
import SwiftUI
import UniformTypeIdentifiers

/// Browsing pages carry their navigation owner through both layouts.
@MainActor
struct LibraryBrowsingHost {
    var push: ((LibraryRoute) -> Void)?
    var isCurrent: () -> Bool = { true }
    var allowsFileBrowsing = true
    var isOpenBook: (LibraryEntry) -> Bool = { _ in false }
    var returnToOpenBook: () -> Void = {}

    static var main: Self { .init(push: nil) }

    func open(_ entry: LibraryEntry, in model: LibraryModel) {
        guard isCurrent() else { return }
        if !entry.directory && isOpenBook(entry) { returnToOpenBook() } else { model.open(entry, push: push, isCurrent: isCurrent) }
    }

    func navigate(_ route: LibraryRoute, in model: LibraryModel) {
        guard isCurrent() else { return }
        if let push { push(route) } else { model.shell.path.append(route) }
    }
}

extension LibraryModel {
    func openIndexFailure(_ id: String) {
        Task {
            do { open(try await service.scopedReads.libraryEntry(id)) } catch { self.error = ReaderMessages.error(error) }
        }
    }
    func open(
        _ entry: LibraryEntry, tap: TimeInterval = ProcessInfo.processInfo.systemUptime,
        push: ((LibraryRoute) -> Void)? = nil, isCurrent: @escaping () -> Bool = { true }
    ) {
        guard isCurrent() else { return }
        cancelRecentOpening()
        coldLaunchReading.cancel(in: self)
        if entry.directory {
            if let push { push(.folder(entry.location)) } else { shell.path.append(.folder(entry.location)) }
            return
        }
        guard systemReading.cancelForLibraryOpen() else { return }
        if push == nil, case .reader(let previous) = shell.path.last,
            case .source(let source) = previous.target, source.id == entry.id,
            previous.expectedContentSHA == nil
        {
            return
        }

        publishReader(entry, tap: tap, push: push)
    }

    func publishReader(
        _ entry: LibraryEntry, tap: TimeInterval = ProcessInfo.processInfo.systemUptime,
        expectedSHA: String? = nil, lease: ReadingLease? = nil, push: ((LibraryRoute) -> Void)? = nil
    ) {
        let request = OpeningRequest(
            target: .source(entry.source), tap: tap, expectedContentSHA: expectedSHA, metadataHint: entry.metadata,
            coverHint: entry.bookRow?.cardMetadata.map { .init(sha: entry.readingIdentity?.formalSHA256, card: $0) })
        if let lease { shell.prepareReaderDestination(request.id, lease: lease) }
        let route = LibraryRoute.reader(request)
        if let push {
            push(route)
        }
        // A second tap queued during the push supersedes its destination,
        // rather than stacking two readers. Destinations own their own tasks.
        else if shell.path.last?.isReader == true {
            shell.path[shell.path.count - 1] = route
        } else {
            shell.path.append(route)
        }
    }
    /// #287: capture the exact visible copy and identity before any await.
    func openRecent(_ entry: LibraryEntry) {
        guard let sha = entry.readingIdentity?.formalSHA256 else {
            open(entry)
            return
        }
        guard systemReading.cancelForLibraryOpen() else { return }
        cancelRecentOpening()
        coldLaunchReading.cancel(in: self)
        let origin = shell.libraryPath
        let tap = ProcessInfo.processInfo.systemUptime
        let request = recentOpening.begin()
        recentOpeningTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if recentOpening.request == request {
                    recentOpening.finish(request)
                    recentOpeningTask = nil
                }
            }
            do {
                let lease = try await service.reader.prepareContinuation(entry.source, expectedSHA: sha)
                guard recentOpeningIsCurrent(request, from: origin) else { return }
                publishReader(entry, tap: tap, expectedSHA: sha, lease: lease)
            } catch is CancellationError {} catch {
                guard recentOpeningIsCurrent(request, from: origin) else { return }
                self.error = ReaderMessages.openingError(error)
            }
        }
    }

    private func recentOpeningIsCurrent(_ request: UUID, from path: [LibraryRoute]) -> Bool {
        !Task.isCancelled && !changingUserScope && recentOpening.request == request
            && shell.selectedTab == .library && shell.libraryPath == path
    }

    func cancelRecentOpening() {
        recentOpeningTask?.cancel()
        recentOpeningTask = nil
        if let request = recentOpening.request { recentOpening.finish(request) }
    }

    func hideRecent(_ entry: LibraryEntry) async {
        guard let id = entry.readingKey else { return }
        do { try await service.writes.hideRecent(id) } catch { self.error = ReaderMessages.error(error) }
    }
}
