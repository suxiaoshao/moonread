import XCTest

#if targetEnvironment(simulator)
    import Darwin
#endif

private enum TestDataLocationError: Error {
    case simulatorLayout, installedApp, appLibrary, appSupport, appTemporary, registry, appStillRunning
}
private struct TestDataPathError: Error {
    let location: TestDataLocationError
    let operation: String
    let code: Int32
}

/// Owns data directories for the lifetime of a test case, across App relaunches.
@MainActor final class UITestDataCleanup {
    static func diagnostic(_ error: Error) -> String {
        if let location = error as? TestDataLocationError { return String(describing: location) }
        if let path = error as? TestDataPathError { return "\(path.location) \(path.operation) \(path.code)" }
        let failure = error as NSError
        return "\(failure.domain) \(failure.code)"
    }
    func prepare(in app: XCUIApplication, screenshot: Bool = false) throws -> String {
        let id = UUID()
        #if targetEnvironment(simulator)
            let registry = try TestDataRegistry.installedApp()
            if leases.isEmpty, app.state == .notRunning { try registry.reap() }
            leases.append(try registry.reserve(id, kind: screenshot ? .screenshot : .uiTest))
        #endif
        return id.uuidString
    }

    func finish(in app: XCUIApplication) throws {
        #if targetEnvironment(simulator)
            guard !leases.isEmpty else { return }
            defer { leases.removeAll() }
            guard app.wait(for: .notRunning, timeout: 5) else { throw TestDataLocationError.appStillRunning }
            for lease in leases { try lease.close() }
            // XCTest can refresh the App's installed container between launches.
            try TestDataRegistry.installedApp().reap()
        #endif
    }

    #if targetEnvironment(simulator)
        private var leases: [FileHandle] = []
    #endif
}

#if targetEnvironment(simulator)
    private struct TestDataRegistry {
        enum Kind: String { case uiTest, screenshot }

        let support: URL
        let temporary: URL
        private var ledger: URL { support.appendingPathComponent(".moonread-ui-test-sessions-v1", isDirectory: true) }

        static func installedApp() throws -> Self {
            // App and runner are sibling data containers on the same simulator.
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath()
            let parent = home.deletingLastPathComponent()
            guard UUID(uuidString: home.lastPathComponent) != nil,
                Array(parent.pathComponents.suffix(3)) == ["Containers", "Data", "Application"]
            else { throw TestDataLocationError.simulatorLayout }
            let candidates = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).filter { candidate in
                guard candidate != home, UUID(uuidString: candidate.lastPathComponent) != nil, isDirectDirectory(candidate)
                else { return false }
                let metadata = candidate.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                guard (try? metadata.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                    let data = try? Data(contentsOf: metadata),
                    let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { return false }
                return info["MCMMetadataIdentifier"] as? String == "dev.moonread.Moonread"
            }
            guard candidates.count == 1, let container = candidates.first else { throw TestDataLocationError.installedApp }
            let library = container.appendingPathComponent("Library", isDirectory: true)
            let support = library.appendingPathComponent("Application Support", isDirectory: true)
            let temporary = container.appendingPathComponent("tmp", isDirectory: true)
            guard isDirectDirectory(library) else { throw TestDataLocationError.appLibrary }
            guard isDirectDirectory(temporary) else { throw TestDataLocationError.appTemporary }
            try ensureDirectory(support, problem: .appSupport)
            return Self(support: support, temporary: temporary)
        }

        func reserve(_ id: UUID, kind: Kind) throws -> FileHandle {
            try checkRoots()
            for directory in directories(id, kind: kind) {
                // Never take ownership of an existing directory, file or dangling symlink.
                guard try !Self.exists(directory) else { throw CocoaError(.fileWriteFileExists) }
            }
            // Record ownership before launch and leave the fixture directories to the App.
            let marker = ledger.appendingPathComponent(id.uuidString)
            let fd = open(marker.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { throw Self.posixError() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Self.posixError() }
            try handle.write(contentsOf: Data(kind.rawValue.utf8))
            return handle
        }

        func reap() throws {
            try checkRoots()
            let files = FileManager.default
            for marker in try files.contentsOfDirectory(at: ledger, includingPropertiesForKeys: nil) {
                let name = marker.lastPathComponent
                guard let id = UUID(uuidString: name), name == id.uuidString, let (handle, kind) = try Self.endedLease(marker)
                else { continue }
                try withExtendedLifetime(handle) {
                    var protectedPath = false
                    for directory in directories(id, kind: kind) where try Self.exists(directory) {
                        guard Self.isDirectDirectory(directory) else {
                            protectedPath = true
                            continue
                        }
                        try files.removeItem(at: directory)
                    }
                    if !protectedPath { try files.removeItem(at: marker) }
                }
            }
        }

        private func directories(_ id: UUID, kind: Kind) -> [URL] {
            let suffix = id.uuidString
            var prefixes = ["Moonread-Library-", "Moonread-Smoke-External-", "Moonread-SystemReading-"]
            if kind == .screenshot { prefixes.append("Moonread-StoreShots-") }
            return [support.appendingPathComponent("Moonread-UITests-" + suffix, isDirectory: true)]
                + prefixes.map { temporary.appendingPathComponent($0 + suffix, isDirectory: true) }
        }

        private func checkRoots() throws {
            try Self.requireDirectory(support, location: .appSupport)
            try Self.requireDirectory(temporary, location: .appTemporary)
            try Self.ensureDirectory(ledger, problem: .registry)
        }

        private static func endedLease(_ marker: URL) throws -> (FileHandle, Kind)? {
            let fd = open(marker.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                (1...16).contains(info.st_size), flock(fd, LOCK_EX | LOCK_NB) == 0,
                let data = try handle.read(upToCount: Int(info.st_size)),
                let kind = Kind(rawValue: String(decoding: data, as: UTF8.self))
            else { return nil }
            return (handle, kind)
        }

        private static func ensureDirectory(_ url: URL, problem: TestDataLocationError) throws {
            guard mkdir(url.path, S_IRWXU) == 0 || errno == EEXIST else { throw posixError() }
            try requireDirectory(url, location: problem)
        }

        private static func exists(_ url: URL) throws -> Bool {
            var info = stat()
            if lstat(url.path, &info) == 0 { return true }
            if errno == ENOENT { return false }
            throw posixError()
        }

        private static func isDirectDirectory(_ url: URL) -> Bool {
            (try? requireDirectory(url, location: .installedApp)) != nil
        }

        private static func requireDirectory(_ url: URL, location: TestDataLocationError) throws {
            let path = url.path
            var info = stat()
            guard lstat(path, &info) == 0 else { throw TestDataPathError(location: location, operation: "stat", code: errno) }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw TestDataPathError(location: location, operation: "type", code: 0) }
            guard let canonical = realpath(path, nil) else {
                throw TestDataPathError(location: location, operation: "canonicalize", code: errno)
            }
            defer { free(canonical) }
            guard String(cString: canonical) == path else { throw TestDataPathError(location: location, operation: "alias", code: 0) }
        }

        private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    final class UITestDataCleanupTests: XCTestCase {
        func testReapsEndedSessionsAndPreservesUnownedPaths() throws {
            let files = FileManager.default
            let sandbox = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            try files.createDirectory(at: sandbox, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: sandbox) }
            let support = sandbox.appendingPathComponent("Support")
            let temporary = sandbox.appendingPathComponent("tmp")
            let documents = sandbox.appendingPathComponent("Documents")
            for directory in [support, temporary, documents] {
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let registry = TestDataRegistry(support: support, temporary: temporary)
            let ended = UUID(), live = UUID(), symlink = UUID(), legacy = UUID()
            let endedLease = try registry.reserve(ended, kind: .screenshot)
            let liveLease = try registry.reserve(live, kind: .uiTest)
            let symlinkLease = try registry.reserve(symlink, kind: .uiTest)
            let endedPaths = [
                support.appendingPathComponent("Moonread-UITests-" + ended.uuidString),
                temporary.appendingPathComponent("Moonread-Library-" + ended.uuidString),
                temporary.appendingPathComponent("Moonread-Smoke-External-" + ended.uuidString),
                temporary.appendingPathComponent("Moonread-SystemReading-" + ended.uuidString),
                temporary.appendingPathComponent("Moonread-StoreShots-" + ended.uuidString),
            ]
            let stillActive = support.appendingPathComponent("Moonread-UITests-" + live.uuidString)
            let historical = temporary.appendingPathComponent("Moonread-Library-" + legacy.uuidString)
            let outOfScope = documents.appendingPathComponent("Moonread-UITests-" + ended.uuidString)
            for directory in endedPaths + [stillActive, historical, outOfScope] {
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let link = temporary.appendingPathComponent("Moonread-Library-" + symlink.uuidString)
            try files.createSymbolicLink(at: link, withDestinationURL: documents)
            XCTAssertThrowsError(try registry.reserve(legacy, kind: .uiTest))

            // Releasing the lease without finish simulates the OS closing the runner's files on interruption.
            try endedLease.close()
            try symlinkLease.close()
            try withExtendedLifetime(liveLease) { try registry.reap() }
            for directory in endedPaths { XCTAssertFalse(files.fileExists(atPath: directory.path)) }
            for directory in [stillActive, historical, outOfScope, link] {
                XCTAssertTrue(files.fileExists(atPath: directory.path))
            }
            try liveLease.close()
            try registry.reap()
            XCTAssertFalse(files.fileExists(atPath: stillActive.path))
        }
    }
#endif
