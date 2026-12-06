import Darwin
import Foundation

/// Rebuildable, local-only display data. No path, bookmark, offset, token or text.
struct SystemReadingSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1
    let schemaVersion: Int
    let generation: UUID
    let storeScope: String
    let generatedAt: Date
    let books: [Book]
    let recentIDs: [String]
    let exposurePolicy: ExposurePolicy
    let appearance: Appearance?
    let statistics: Statistics?

    struct ExposurePolicy: Codable, Equatable, Sendable {
        let systemSearchEnabled: Bool
        let excludedShelfIDs: [String]
        static let initial = Self(systemSearchEnabled: true, excludedShelfIDs: [])
    }
    enum Availability: String, Codable, Sendable { case available, downloadRequired, reconnectRequired }
    struct Book: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let author: String?
        let tags: [String]
        let availability: Availability
        let sourceCount: UInt64
        let naturalOrdinal: UInt64
        /// Percentage, 0...100; never used as a navigation position.
        let progress: Double?
        let chapterLabel: String?
        let recentRank: UInt32?
        let allowsAutomaticExposure: Bool
        var coverThumbnail: CoverThumbnail? = nil
        func withAutomaticExposure(_ allowed: Bool) -> Self {
            .init(
                id: id, title: title, author: author, tags: tags, availability: availability, sourceCount: sourceCount,
                naturalOrdinal: naturalOrdinal, progress: progress, chapterLabel: chapterLabel, recentRank: recentRank,
                allowsAutomaticExposure: allowed, coverThumbnail: coverThumbnail)
        }
    }
    func restrictingAutomaticExposure(to policy: ExposurePolicy) -> Self {
        .init(
            storeScope: storeScope, books: books.map { $0.withAutomaticExposure(false) }, recentIDs: recentIDs,
            exposurePolicy: policy, appearance: appearance, statistics: statistics)
    }
    init(
        generation: UUID = UUID(), storeScope: String, generatedAt: Date = Date(), books: [Book] = [],
        recentIDs: [String] = [], exposurePolicy: ExposurePolicy = .initial, appearance: Appearance? = nil, statistics: Statistics? = nil
    ) {
        schemaVersion = Self.currentVersion
        self.generation = generation
        self.storeScope = storeScope
        self.generatedAt = generatedAt
        self.books = books
        self.recentIDs = recentIDs
        self.exposurePolicy = exposurePolicy
        self.appearance = appearance
        self.statistics = statistics
    }
}

/// The App is the only writer. Readers never initialize an App service or database.
struct SystemReadingSnapshotFile: Sendable {
    static let groupIdentifier = "group.dev.moonread.Moonread"
    static let maximumBytes = 8 * 1024 * 1024
    let directory: URL
    var url: URL { directory.appendingPathComponent("catalog.json") }
    static func shared() throws -> Self {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else {
            throw CocoaError(.fileNoSuchFile)
        }
        #if DEBUG && targetEnvironment(simulator)
            // Only synthetic simulator photography may override the widget reader.
            // Never overwrite the ordinary catalog or touch a real device's data.
            let fixture = Self(directory: root.appendingPathComponent("StoreScreenshots", isDirectory: true))
            if FileManager.default.fileExists(atPath: fixture.url.path) { return fixture }
        #endif
        return Self(directory: root.appendingPathComponent("SystemReading/v1", isDirectory: true))
    }
    func read() throws -> SystemReadingSnapshot {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= Self.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        let snapshot = try JSONDecoder().decode(SystemReadingSnapshot.self, from: data)
        guard snapshot.schemaVersion == SystemReadingSnapshot.currentVersion else { throw CocoaError(.coderReadCorrupt) }
        let ids = Set(snapshot.books.map(\.id))
        guard ids.count == snapshot.books.count, snapshot.recentIDs.allSatisfy(ids.contains) else { throw CocoaError(.coderReadCorrupt) }
        return snapshot
    }
    #if !MOONREAD_WIDGET
        func publish(_ snapshot: SystemReadingSnapshot) throws { try publishEncoded(Self.encode(snapshot)) }
        static func encode(_ snapshot: SystemReadingSnapshot) throws -> Data {
            for book in snapshot.books {
                guard book.title.utf8.count <= 1024, (book.author?.utf8.count ?? 0) <= 1024,
                    book.tags.reduce(0, { $0 + $1.utf8.count }) <= 4096
                else { throw CocoaError(.fileWriteFileExists) }
            }
            let data = try JSONEncoder().encode(snapshot)
            guard data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
            return data
        }
        func publishEncoded(_ data: Data) throws {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            // Foundation writes a sibling temporary file and renames atomically; the
            // same protection applies to the newly published inode, not only its parent.
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        /// All large work is done before a scope-authorized atomic publication.
        func stage(_ snapshot: SystemReadingSnapshot) throws -> URL {
            let data = try Self.encode(snapshot)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            let staging = directory.appendingPathComponent(".catalog-" + UUID().uuidString)
            do {
                try data.write(to: staging, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return staging
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }

        func publishStaged(_ staging: URL) throws {
            guard staging.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
                staging.lastPathComponent.hasPrefix(".catalog-")
            else { throw CocoaError(.fileWriteInvalidFileName) }
            guard rename(staging.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    #endif
}

/// A separate, rebuildable Widget file. Statistics refreshes never read or
/// replace the book catalogue. Both files are retired when the owner changes.
struct SystemReadingStatisticsSnapshot: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let storeScope: String
    let appearance: SystemReadingSnapshot.Appearance?
    let statistics: SystemReadingSnapshot.Statistics?

    init(
        storeScope: String, appearance: SystemReadingSnapshot.Appearance? = nil,
        statistics: SystemReadingSnapshot.Statistics? = nil
    ) {
        schemaVersion = 1
        self.storeScope = storeScope
        self.appearance = appearance
        self.statistics = statistics
    }
}

extension SystemReadingSnapshotFile {
    private static var maximumStatisticsBytes: Int { 64 * 1024 }
    var statisticsURL: URL { directory.appendingPathComponent("statistics.json") }

    func readStatistics() throws -> SystemReadingStatisticsSnapshot {
        let size = try statisticsURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= Self.maximumStatisticsBytes else { throw CocoaError(.fileReadTooLarge) }
        let data = try Data(contentsOf: statisticsURL)
        guard data.count <= Self.maximumStatisticsBytes else { throw CocoaError(.fileReadTooLarge) }
        let value = try JSONDecoder().decode(SystemReadingStatisticsSnapshot.self, from: data)
        guard value.schemaVersion == 1 else { throw CocoaError(.coderReadCorrupt) }
        return value
    }

    #if !MOONREAD_WIDGET
        func publishStatistics(_ value: SystemReadingStatisticsSnapshot) throws {
            let bytes = try JSONEncoder().encode(value)
            guard bytes.count <= Self.maximumStatisticsBytes else { throw CocoaError(.fileWriteOutOfSpace) }
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            try bytes.write(to: statisticsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    #endif
}
