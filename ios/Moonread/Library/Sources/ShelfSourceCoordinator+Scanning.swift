import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import MoonreadLibrary

extension ShelfSourceCoordinator {
    func refreshLibrary() async throws {
        if libraryDirectoryOverride == nil, testSession == nil { try await prepareLibrary() }
        for shelf in try await reads.admission(requiresUsers: false).index.libraryShelves() {
            try Task.checkCancellation()
            do { try await scanLibraryShelf(shelf.id) } catch is CancellationError { throw CancellationError() } catch
            { /* Each shelf keeps its own error and remains retryable. */  }
        }
    }

    /// Publish the shelf before scanning. Enumeration must not occupy this
    /// actor: cached entries and the newly opened page remain available.
    @discardableResult
    func scanLibraryShelf(_ id: String) async throws -> Bool {
        try await fileMutations.acquireCancellable()
        let request = UUID()
        libraryScans[id] = request
        let task = Task { try await self.performLibraryScan(id, request: request) }
        libraryScanTasks[id] = (request, task)
        fileMutations.release()
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func prepareIndexScan(_ id: String) async throws {
        let admission = try await reads.admission(requiresUsers: false)
        // A scan can be superseded or finish after the bookmark resolves elsewhere.
        for _ in 0..<3 {
            try Task.checkCancellation()
            if let scan = libraryScanTasks[id], libraryScans[id] == scan.id {
                do {
                    if try await scan.task.value, indexScanIsCurrent(id, index: admission.index) { return }
                } catch is CancellationError { try Task.checkCancellation() }
            } else if try await scanLibraryShelf(id), indexScanIsCurrent(id, index: admission.index) {
                return
            }
        }
        try Task.checkCancellation()
        throw LibraryFileError.fileWorkBusy
    }

    private func performLibraryScan(_ id: String, request: UUID) async throws -> Bool {
        defer {
            if libraryScans[id] == request { libraryScans[id] = nil }
            if libraryScanTasks[id]?.id == request { libraryScanTasks[id] = nil }
        }
        let admission = try await reads.admission(requiresUsers: false)
        let core = admission.index
        do {
            let shelf = try core.libraryShelf(id), root = try resolveShelf(shelf, index: core)
            let cloudItems = shelf.builtin && root == cloudLibraryRoot ? cloudDocumentItems : []
            let lane = BlockingWork.serial("moonread.library-scan", qos: .userInitiated)
            let access = ProtectedFileAccess()
            let scan = Task.detached(executorPreference: lane, priority: .userInitiated) { [self] in
                try Task.checkCancellation()
                #if DEBUG
                    if launchEnvironment.has(.slowScan) {
                        try await Task.sleep(for: .seconds(6))
                    }
                #endif
                return try scanLibraryDirectory(root, cloudItems: cloudItems, access: access)
            }
            let items = try await withTaskCancellationHandler {
                let result = await scan.result
                try Task.checkCancellation()
                return try result.get()
            } onCancel: {
                scan.cancel()
                access.cancel()
            }
            try await fileMutations.acquireCancellable()
            defer { fileMutations.release() }
            try Task.checkCancellation()
            guard libraryScans[id] == request else { return false }
            try scope.validate(admission)
            try applyLibraryScan(id, root: root, scan: items, index: core)
            await reads.facade.service?.restoration.requestSchedule()
            return true
        } catch is CancellationError { throw CancellationError() } catch {
            try await fileMutations.acquireCancellable()
            defer { fileMutations.release() }
            if libraryScans[id] == request {
                indexScanFiles[id] = nil
                indexScanRoots[id] = nil
                indexScanRevisions[id] = nil
                try scope.validate(admission)
                try core.setLibraryShelfError(shelfId: id, message: ReaderMessages.error(error))
            }
            throw error
        }
    }

    func refreshLibraryShelf(_ id: String) async throws {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        try await refreshLibraryShelfAdmitted(id)
    }

    // File mutations call this while already holding fileMutations.
    func refreshLibraryShelfAdmitted(_ id: String) async throws {
        let request = UUID()
        libraryScans[id] = request
        let admission = try await reads.admission(requiresUsers: false)
        let index = admission.index
        let shelf = try index.libraryShelf(id), root = try resolveShelf(shelf, index: index)
        let cloudItems = shelf.builtin && root == cloudLibraryRoot ? cloudDocumentItems : []
        let lane = BlockingWork.serial("moonread.library-refresh", qos: .userInitiated)
        let scan = try await lane.perform { try self.scanLibraryDirectory(root, cloudItems: cloudItems) }
        try scope.validate(admission)
        guard libraryScans[id] == request else { throw ReaderError.SourceChanged }
        try applyLibraryScan(id, root: root, scan: scan, index: index)
        await reads.facade.service?.restoration.requestSchedule()
    }

    nonisolated private func scanLibraryDirectory(
        _ root: URL, cloudItems: [CloudDocumentItem] = [], access: ProtectedFileAccess = ProtectedFileAccess()
    ) throws -> LibraryScanSnapshot {
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        if let libraryScan { return try LibraryScanSnapshot(items: libraryScan(root, cloudItems)) }
        return try access.read(at: root) { directory in try Self.libraryDirectoryScan(directory, cloudItems: cloudItems) }
    }

    /// The caller already holds a coordination claim (handoff publication).
    nonisolated static func libraryDirectoryItems(_ directory: URL, cloudItems: [CloudDocumentItem] = []) throws -> [ScannedLibraryItem] {
        let scan = try libraryDirectoryScan(directory, cloudItems: cloudItems)
        // Publication/handoff callers need a complete source inventory.
        guard scan.failedPaths.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return scan.items
    }
    nonisolated static func libraryDirectoryScan(_ directory: URL, cloudItems: [CloudDocumentItem] = []) throws -> LibraryScanSnapshot {
        try Task.checkCancellation()
        // FileManager can enumerate /private/var paths even when the
        // coordinated root uses /var. Compare the same filesystem spelling.
        let directory = directory.resolvingSymlinksInPath()
        let prefix = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey,
            .fileSizeKey, .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
        ]
        guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw LibraryFileError.missingShelf }
        var failedPaths: [String] = [], failures: [String] = []
        func record(_ url: URL, _ error: Error) {
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : ""
            failedPaths.append(relative)
            failures.append(url.lastPathComponent + ": " + error.localizedDescription)
        }
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, error in
                    record(url, error)
                    return true
                })
        else {
            throw CocoaError(.fileReadNoPermission)
        }
        var result: [ScannedLibraryItem] = []
        var staleCloudPaths = Set<Data>()
        var unknownCloudPaths = Set<Data>()
        var incompletePaths = Set<Data>()
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            let value: URLResourceValues
            do { value = try file.resourceValues(forKeys: keys) } catch {
                record(file, error)
                enumerator.skipDescendants()
                continue
            }
            if value.isSymbolicLink == true || value.isPackage == true {
                enumerator.skipDescendants()
                continue
            }
            let folder = value.isDirectory == true
            guard folder || (value.isRegularFile == true && file.pathExtension.lowercased() == "txt") else { continue }
            let path = file.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { throw LibraryFileError.invalidDestination }
            let relative = String(path.dropFirst(prefix.count))
            let availability = SourceCopyAvailability(value)
            if !folder {
                if value.fileSize == nil || value.contentModificationDate == nil { incompletePaths.insert(Data(relative.utf8)) }
                if availability == .stale { staleCloudPaths.insert(Data(relative.utf8)) }
                if availability == .unknown { unknownCloudPaths.insert(Data(relative.utf8)) }
            }
            result.append(
                ScannedLibraryItem(
                    relativePath: relative, directory: folder,
                    size: UInt64(max(0, value.fileSize ?? 0)),
                    modified: Int64((value.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000),
                    needsDownload: !folder && availability != .current))
        }
        var paths = Set(result.map(\.relativePath))
        for item in cloudItems {
            try Task.checkCancellation()
            let path = item.url.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            let relativeBytes = Data(relative.utf8)
            guard !relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { continue }
            if paths.insert(relative).inserted {
                result.append(
                    ScannedLibraryItem(
                        relativePath: relative, directory: false,
                        size: item.size, modified: item.modified, needsDownload: item.needsDownload))
                if item.stale { staleCloudPaths.insert(relativeBytes) }
            } else if item.stale && unknownCloudPaths.contains(relativeBytes) {
                staleCloudPaths.insert(relativeBytes)
            }
            var parent = (relative as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                if paths.insert(parent).inserted {
                    result.append(
                        ScannedLibraryItem(
                            relativePath: parent, directory: true,
                            size: 0, modified: item.modified, needsDownload: false))
                }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return LibraryScanSnapshot(
            items: result, failedPaths: failedPaths, failures: failures, staleCloudPaths: staleCloudPaths, incompletePaths: incompletePaths)
    }

    func applyLibraryScan(_ id: String, root: URL, scan: LibraryScanSnapshot, index: ReaderIndex) throws {
        try index.scanLibraryShelfPartial(
            shelfId: id, items: scan.items, failedPaths: scan.failedPaths, staleCloudPaths: scan.staleCloudPaths,
            incompletePaths: scan.incompletePaths)
        if !scan.failures.isEmpty { try index.setLibraryShelfError(shelfId: id, message: scan.failures.joined(separator: "\n")) }
        observeLibraryRoot(id, root: root)
        // Incomplete local stats are not versions. A cloud placeholder can be selected
        // explicitly, but passive work never requests its download.
        publishIndexScan(
            id, root: root, items: scan.items.filter { $0.needsDownload || !scan.incompletePaths.contains(Data($0.relativePath.utf8)) })
    }

    func applyLibraryScan(_ id: String, root: URL, scan: LibraryScanSnapshot) async throws {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let index = try await reads.admission(requiresUsers: false).index
        try applyLibraryScan(id, root: root, scan: scan, index: index)
        await reads.facade.service?.restoration.requestSchedule()
    }

    func applyLibraryScan(_ id: String, root: URL, items: [ScannedLibraryItem], observe: Bool = true) async throws {
        try await fileMutations.acquireCancellable()
        defer { fileMutations.release() }
        let index = try await reads.admission(requiresUsers: false).index
        try index.scanLibraryShelf(shelfId: id, items: items)
        if observe { observeLibraryRoot(id, root: root) }
        publishIndexScan(id, root: root, items: items)
        await reads.facade.service?.restoration.schedule()
    }

    func indexScanIsCurrent(_ id: String, index: ReaderIndex) -> Bool {
        guard let shelf = try? index.libraryShelf(id), let root = try? resolveShelf(shelf, index: index) else { return false }
        return indexScanRoots[id] == root.standardizedFileURL
    }
    func publishIndexScan(_ id: String, root: URL, items: [ScannedLibraryItem]) {
        let revision = UUID(), files = Set(items.filter { !$0.directory }.map(\.relativePath))
        indexScanFiles[id] = files
        indexScanRoots[id] = root.standardizedFileURL
        indexScanRevisions[id] = revision
        events.publish(shelfID: id)
        NotificationCenter.default.post(
            name: .libraryIndexScanCommitted, object: LibraryIndexScan(shelfID: id, revision: revision, files: files))
    }

    func observeLibraryRoot(_ id: String, root: URL) {
        if libraryObservers[id]?.presentedItemURL != root {
            libraryObservers[id]?.stop()
            libraryObservers[id] = LibraryDirectoryObserver(url: root)
        }
    }
}
