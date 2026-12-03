import Combine
import Foundation
import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import MoonreadReader
import UIKit

/// A device-local destination hint. The reader still owns the saved position.
@MainActor
final class ColdLaunchReading {
    struct Record: Codable, Equatable, Sendable {
        let source: ReaderResumeSource
        let environment: DataScope.Environment
    }

    private let file: URL
    private let environment: DataScope.Environment
    private var pending: Record?
    private var task: Task<Void, Never>?
    private var openingID: UUID?
    private var preparedSource: ReadingLease?
    private var currentReader: (id: UUID, source: ReaderResumeSource)?
    private var lifecycleNotifications: [AnyCancellable] = []

    init(service: AppDataService) {
        environment = service.readingCloudEnvironment
        file = URL.applicationSupportDirectory.appending(path: service.userDirectoryName, directoryHint: .isDirectory)
            .appending(path: "cold-launch-reading-v1.json")
        if let data = try? Data(contentsOf: file) {
            pending = try? JSONDecoder().decode(Record.self, from: data)
            try? FileManager.default.removeItem(at: file)
        }
        // Save before suspension without waiting for a SwiftUI view update.
        lifecycleNotifications = [
            MainActorNotifications.observe(
                UIScene.didEnterBackgroundNotification, transform: { ($0.object as? UIScene).map(ObjectIdentifier.init) }
            ) { [weak self] scene in
                guard
                    !UIApplication.shared.connectedScenes.contains(where: {
                        ObjectIdentifier($0) != scene
                            && ($0.activationState == .foregroundActive || $0.activationState == .foregroundInactive)
                    })
                else { return }
                self?.saveBackgroundRecord()
            },
            MainActorNotifications.observe(UIScene.willEnterForegroundNotification) { [weak self] in self?.removeSavedRecord() },
        ]
    }

    func update(reader id: UUID, source: ReaderResumeSource?) {
        guard let source else {
            if currentReader?.id == id { clearRecord() }
            return
        }
        if openingID == id { openingID = nil }
        currentReader = (id, source)
    }

    private func saveBackgroundRecord() {
        guard let currentReader else { return }
        do {
            try JSONEncoder().encode(Record(source: currentReader.source, environment: environment)).write(to: file, options: .atomic)
            var url = file
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try url.setResourceValues(attributes)
        } catch { try? FileManager.default.removeItem(at: file) }
    }

    private func removeSavedRecord() {
        try? FileManager.default.removeItem(at: file)
    }

    func clearRecord() {
        currentReader = nil
        removeSavedRecord()
    }

    func cancel(in library: LibraryModel) {
        pending = nil
        task?.cancel()
        task = nil
        preparedSource = nil
        if let openingID {
            self.openingID = nil
            library.shell.removeReaderDestination(openingID)
        }
    }

    func start(in library: LibraryModel) {
        guard let record = pending else { return }
        pending = nil
        guard canOpen(in: library) else { return }
        task = Task { [weak self, weak library] in
            guard let self, let library else { return }
            defer { task = nil }
            do {
                let (entry, lease) = try await library.service.reader.prepareColdLaunchReading(record)
                guard !Task.isCancelled, canOpen(in: library) else { return }
                let request = OpeningRequest(target: .source(entry.source), expectedContentSHA: record.source.sha)
                openingID = request.id
                preparedSource = lease
                library.shell.libraryPath = [.reader(request)]
            } catch { /* The home screen remains the destination. */  }
        }
    }

    func takeSource(for id: UUID?) -> ReadingLease? {
        guard let id, id == openingID else { return nil }
        defer { preparedSource = nil }
        return preparedSource
    }

    func openingFailed(_ id: UUID, in library: LibraryModel) {
        if id == openingID { cancel(in: library) }
    }

    private func canOpen(in library: LibraryModel) -> Bool {
        library.systemReading.sceneActive && library.systemReading.pending == nil && library.shell.selectedTab == .library
            && library.shell.libraryPath.isEmpty && library.canAcceptFileWork && !library.scanningSharedInbox && library.sheet == nil
            && library.indexPrompt == nil && !library.filePickerPresented && library.error == nil
    }
}
