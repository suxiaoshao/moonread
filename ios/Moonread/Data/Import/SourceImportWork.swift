import Foundation
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes
import MoonreadReader

enum SourceImportEvent: Sendable {
    case ready, failed, finished(changedShelf: String?)

    var name: String {
        switch self {
        case .ready: "ready"
        case .failed: "failed"
        case .finished: "finished"
        }
    }
}

/// All properties are immutable; cancellation is a Rust atomic flag. The queue
/// owns the coordinator and keeps authorized access throughout Swift file reads.
final class SourceImportWork: @unchecked Sendable {
    let token = UUID()
    let core: ReaderIndex
    let control: ImportControl
    let source: ImportSource
    let encoding: String?
    let currentCopyOnly: Bool
    private let diagnosticGateDelay: TimeInterval
    private let access = ProtectedFileAccess()

    private let gate = NSCondition()
    private var stopped = false
    func cancel() {
        gate.lock()
        stopped = true
        gate.broadcast()
        gate.unlock()
        control.pause()
        access.cancel()
    }
    private func waitForDiagnosticGate() throws {
        #if READER_OPEN_DIAGNOSTICS
            gate.lock()
            defer { gate.unlock() }
            let deadline = Date().addingTimeInterval(diagnosticGateDelay)
            while !stopped && deadline.timeIntervalSinceNow > 0 { gate.wait(until: deadline) }
            if stopped { throw ReaderError.Paused }
        #endif
    }

    init(
        core: ReaderIndex, control: ImportControl, source: ImportSource, encoding: String?, currentCopyOnly: Bool,
        diagnosticGateDelay: TimeInterval
    ) {
        self.core = core
        self.control = control
        self.source = source
        self.encoding = encoding
        self.currentCopyOnly = currentCopyOnly
        self.diagnosticGateDelay = diagnosticGateDelay
    }

    func start(event: @escaping @Sendable (SourceImportEvent) -> Void) {
        BlockingWork.serial("moonread.import.\(control.bookId())", qos: .userInitiated).submit { [self] in
            var changedShelf: String?
            defer { event(.finished(changedShelf: changedShelf)) }
            do {
                try waitForDiagnosticGate()
                let authorized = try ProtectedFileAccess.Source(bookmark: source.rootBookmark, relativePath: source.relativePath)
                defer { withExtendedLifetime(authorized) {} }
                if currentCopyOnly {
                    try authorized.validateRestoration()
                    try SourceCopyAvailability.requireCurrent(at: authorized.url)
                }
                let file = try source.fileID.flatMap { id in
                    try core.sourceFileSnapshots(fileId: id).first
                }.flatMap { $0.relativePath.utf8.elementsEqual(source.relativePath.utf8) ? $0 : nil }
                try access.read(at: authorized.url) { coordinatedURL in
                    if currentCopyOnly {
                        try authorized.validateRestoration(coordinatedURL)
                        try SourceCopyAvailability.requireCurrent(at: coordinatedURL)
                    }
                    ReaderOpenDiagnostics.worker(control.bookId(), "accessor")
                    var url = coordinatedURL
                    let keys = SourceCopyAvailability.keys.union([.fileSizeKey, .contentModificationDateKey])
                    let before = file.flatMap { _ in try? url.resourceValues(forKeys: keys) }
                    func verifiedVersion() throws -> OpenedSourceVersion? {
                        try control.check()
                        guard let file, let before else { return nil }
                        url.removeAllCachedResourceValues()
                        guard let after = try? url.resourceValues(forKeys: keys) else { return nil }
                        let availability = SourceCopyAvailability(after)
                        if availability == .stale {
                            if try core.markSourceCopyStale(file: file, bookmark: source.rootBookmark) { changedShelf = file.shelfId }
                            return nil
                        }
                        guard SourceCopyAvailability(before) == .current, availability == .current,
                            let size = before.fileSize, size >= 0, before.fileSize == after.fileSize,
                            before.contentModificationDate == after.contentModificationDate
                        else { return nil }
                        return OpenedSourceVersion(
                            file: file, size: UInt64(size),
                            modified: Int64((after.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000),
                            bookmark: source.rootBookmark)
                    }
                    let digest = try core.hashImportSource(control: control, filePath: url.path)
                    guard source.expectedRawSHA == nil || source.expectedRawSHA == digest else { throw ReaderError.SourceChanged }
                    ReaderOpenDiagnostics.worker(control.bookId(), "rawHashEnd")
                    let initial = try core.importStatus(bookId: control.bookId())
                    let key = SourceContentKey(rawSha256: digest, decoding: encoding ?? "auto")
                    try core.validateImportSource(control: control, key: key)
                    if initial.text.chunkCount == 0,
                        let cached = try core.sourceBook(key: key)
                    {
                        if try core.reuseImport(control: control, existingId: cached.id, source: verifiedVersion()) {
                            changedShelf = file?.shelfId
                        }
                        ReaderOpenDiagnostics.worker(control.bookId(), "reuseReturned")
                        event(.ready)
                        return
                    }
                    let identity = try core.streamImport(
                        control: control, filePath: url.path,
                        expectedRawSha256: digest, encodingOverride: encoding)
                    if try core.finishImport(control: control, source: verifiedVersion(), identity: identity).sourceIndexChanged {
                        changedShelf = file?.shelfId
                    }
                    ReaderOpenDiagnostics.worker(control.bookId(), "finishReturned")
                    event(.ready)
                }
            } catch {
                let state = try? core.importStatus(bookId: control.bookId())
                // The Swift index records typed failures; presentation localizes them in the current language.
                if state?.phase != .failed && state?.phase != .paused && state?.phase != .complete {
                    let failure = Self.importFailure(error)
                    try? core.failImport(control: control, error: failure)
                }
                event(.failed)
            }
        }
    }

    static func importFailure(_ error: any Error) -> ReaderError {
        if let failure = ReaderError(bridging: error) { return failure }
        let fallback = error as NSError
        return .Io(message: "\(fallback.domain):\(fallback.code)")
    }
}
