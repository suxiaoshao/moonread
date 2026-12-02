import Foundation
import GRDB
import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SwiftData
import XCTest

@testable import Moonread
@testable import MoonreadAI
@testable import MoonreadData
@testable import MoonreadReader

/// Test time advances only when the test says so; cancellation releases sleepers.
final class ManualTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = Date(timeIntervalSince1970: 1_800_000_000)
    private var sleepers: [UUID: (Date, CheckedContinuation<Void, Error>)] = [:]
    var now: Date { lock.withLock { instant } }
    var pendingSleeps: Int { lock.withLock { sleepers.count } }
    func advance(_ seconds: TimeInterval) {
        let ready: [CheckedContinuation<Void, Error>] = lock.withLock {
            instant.addTimeInterval(seconds)
            let due = sleepers.filter { $0.value.0 <= instant }
            for key in due.keys { sleepers[key] = nil }
            return due.values.map { $0.1 }
        }
        ready.forEach { $0.resume() }
    }
    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        sleepers[id] = (instant.addingTimeInterval(seconds), continuation)
                    }
                }
                TestFixtureEvents.changed()
            }
        } onCancel: {
            let pending = self.lock.withLock { self.sleepers.removeValue(forKey: id)?.1 }
            pending?.resume(throwing: CancellationError())
        }
    }
}

enum TestFixtureEvents {
    static let notification = Notification.Name("Moonread.Tests.FixtureChanged")
    static func changed() { NotificationCenter.default.post(name: notification, object: nil) }
}

@MainActor private final class TestStateObservation {
    let done: XCTestExpectation
    var active = true
    private var observers: [NSObjectProtocol] = []
    let condition: @MainActor () -> Bool
    init(_ condition: @escaping @MainActor () -> Bool) {
        self.condition = condition
        done = XCTestExpectation(description: "Observed application state")
        for name in [
            TestFixtureEvents.notification, .libraryFilesChanged, .readingDataChanged,
            .bookMetadataChanged,
        ] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) {
                    [weak self] _ in
                    Task { @MainActor in self?.arm() }
                })
        }
    }
    func stop() {
        active = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }
    func arm() {
        guard active else { return }
        withObservationTracking {
            if condition() {
                active = false
                done.fulfill()
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
    }
}
extension XCTestCase {
    @MainActor func awaitState(
        timeout: TimeInterval = 3, _ condition: @escaping @MainActor () -> Bool
    ) async {
        if condition() { return }
        let observation = TestStateObservation(condition)
        observation.arm()
        await fulfillment(of: [observation.done], timeout: timeout)
        observation.stop()
    }
}

final class CallbackFixture: AIChatGPTCallbackSource, @unchecked Sendable {
    static let lock = NSLock()
    private final class Registry: @unchecked Sendable {
        // Every access is protected by CallbackFixture.lock.
        var nextPort = 12345
        var sources: [String: CallbackFixture] = [:]
    }
    private static let registry = Registry()
    let router = AIChatGPTCallbackRouter()
    let redirect: URL
    init() {
        redirect = Self.lock.withLock {
            let port = Self.registry.nextPort
            Self.registry.nextPort += 1
            return URL(string: "http://127.0.0.1:\(port)/auth/callback")!
        }
    }
    var callbacks: AsyncThrowingStream<URL, Error> { router.callbacks }
    static func make() -> CallbackFixture {
        let source = CallbackFixture()
        lock.withLock { registry.sources[source.redirect.absoluteString] = source }
        return source
    }
    func start() async throws -> URL {
        guard !router.isStopped else { throw CancellationError() }
        return redirect
    }
    func validateCallbacks(_ value: @escaping @Sendable (URL) -> Bool) { router.validate(value) }
    func stop() {
        router.stop()
        Self.lock.withLock { Self.registry.sources[redirect.absoluteString] = nil }
    }
    static func deliver(_ url: URL) async throws -> (Data, URLResponse) {
        let source = lock.withLock { registry.sources.values.first { $0.redirect.port == url.port } }
        let accepted = source?.router.receive(url) == true
        return (
            Data(AIChatGPTCallbackRouter.message(for: url, accepted: accepted).utf8),
            HTTPURLResponse(
                url: url, statusCode: accepted ? 200 : 404, httpVersion: nil, headerFields: nil)!
        )
    }
}

/// Explicit test dependencies; no business fixture consults Storefront or Keychain.
enum TestCredentials {
    static let store = MemoryCredentialStore()
    static func load<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        try store.load(key, as: type)
    }
    static func load(_ key: String) throws -> AICredentialStorage? { try store.load(key) }
    static func save<T: Encodable>(_ value: T, reference: String) throws {
        try store.save(value, reference: reference)
    }
    static func remove(_ key: String) throws { try store.remove(key) }
}
final class OfflineTestProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
@MainActor enum TestAI {
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated static func configuration() -> URLSessionConfiguration {
        let value = URLSessionConfiguration.ephemeral
        value.protocolClasses = [OfflineTestProtocol.self]
        return value
    }
    nonisolated static func session() -> URLSession { URLSession(configuration: configuration()) }
    static func available(defaults: UserDefaults? = nil) -> AIAvailability {
        availability(defaults: defaults ?? UserDefaults(suiteName: "AI-Fixture-" + UUID().uuidString)!)
    }
    static func availability(
        defaults: UserDefaults, storefront: AIStorefrontSource = .fixed("USA"),
        initialTimeout: Duration = .seconds(2)
    ) -> AIAvailability {
        AIAvailability(defaults: defaults, storefront: storefront, initialTimeout: initialTimeout)
    }
    static func authentication(
        now: @escaping @Sendable () -> Date = { TestAI.now },
        makeCallbackSource: @escaping @Sendable () -> any AIChatGPTCallbackSource = {
            CallbackFixture.make()
        },
        session: URLSession = TestAI.session(),
        credentials: any CredentialStore = TestCredentials.store,
        chatGPTHostReference: String = "chatgpt/host",
        credentialSaver: (@Sendable (AICredentialStorage, String) throws -> Void)? = nil,
        credentialResolver: (@Sendable (AIConnection) async throws -> AICredentialStorage)? = nil,
        availability: AIAvailability? = nil
    ) -> AIAuthentication {
        AIAuthentication(
            now: now, makeCallbackSource: makeCallbackSource, session: session, credentials: credentials,
            chatGPTHostReference: chatGPTHostReference, credentialSaver: credentialSaver,
            credentialResolver: credentialResolver,
            availability: availability ?? available())
    }
    static func service(
        repository: AIRepository? = nil, defaults: UserDefaults? = nil,
        storefront: AIStorefrontSource = .fixed("USA"), auth: AIAuthentication? = nil,
        reader: AppDataService = .shared,
        makeTransport: @escaping @Sendable () -> AITransport = {
            AITransport(configuration: TestAI.configuration())
        }
    ) -> AIService {
        makeAppAIService(
            repository: repository, defaults: defaults, storefront: storefront,
            auth: auth ?? authentication(), reader: reader, makeTransport: makeTransport)
    }
    static func connections(
        defaults: UserDefaults, auth: AIAuthentication, catalog: AIModelCatalog? = nil,
        sharing: AIDataSharingConsent? = nil, availability: AIAvailability? = nil
    ) -> AIConnectionService {
        AIConnectionService(
            defaults: defaults, auth: auth, catalog: catalog ?? self.catalog(), sharing: sharing,
            availability: availability ?? available(defaults: defaults))
    }
    static func catalog(
        cacheURL: URL? = nil, session: URLSession = TestAI.session(), bundled: Data? = nil,
        availability: AIAvailability? = nil
    ) -> AIModelCatalog {
        AIModelCatalog(
            cacheURL: cacheURL
                ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            session: session, bundled: bundled, availability: availability ?? available())
    }
    static func coverFetcher(
        configuration: URLSessionConfiguration = TestAI.configuration(),
        availability: AIAvailability? = nil, maximumCandidates: Int = 8
    ) -> AICoverImageFetcher {
        AICoverImageFetcher(
            configuration: configuration, availability: availability ?? available(),
            maximumCandidates: maximumCandidates, parsePage: AICoverPageParser.extract)
    }
}

func makeInMemoryUserStore() throws -> UserDataStore {
    let schema = UserDataStore.schema
    return UserDataStore(
        modelContainer: try ModelContainer(
            for: schema,
            configurations: [
                ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            ]))
}

/// Run tests through the same attached writer and schema as the app.
func makeReaderIndexFixture(at directory: URL, account: DataScope? = nil) throws -> ReaderIndex {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let session = try DataSession(layout: .init(applicationSupport: directory), confirmedLegacyOwner: account)
    let status: DataIdentityStatus = account.map { .confirmed($0, syncRequested: false) } ?? .signedOut
    let lease = try session.activate(status).0
    try session.prepareIndex(directory.appending(path: "reader.sqlite3"), token: lease)
    try session.prepareUsers(lease) { nil }
    return ReaderIndex(session: session, lease: lease)
}

func importBookFixture(_ index: ReaderIndex, filePath: String, title: String) throws -> ImportText {
    let control = try index.createImport(title: title)
    let sha = try index.hashImportSource(control: control, filePath: filePath)
    try index.streamImport(control: control, filePath: filePath, expectedRawSha256: sha, encodingOverride: nil)
    _ = try index.finishImport(control: control)
    return try index.importStatus(bookId: control.id).text
}

/// Test input for current user rows. All normal candidates go through their
/// domain owner; malformed fixtures may insert a quarantined input directly.
struct UserRowsFixture: Sendable {
    let index: ReaderIndex

    func seedValue(
        _ key: String, value: String, device: String = "fixture",
        updated: Int64? = nil
    ) throws {
        try index.session.writeUsers(index.lease) { db in
            if key.hasPrefix("opened/") {
                try ReadingPositionRows.recordOpened(
                    db, book: String(key.dropFirst("opened/".count)),
                    openedAt: Int64(value)!, file: nil, device: device,
                    now: updated ?? 1, token: UUID().uuidString)
            } else if let updated {
                try UserValueRows.merge(
                    db, key: .init(key),
                    head: .init(updated: updated, token: UUID().uuidString, value: value), device: device)
            } else {
                try UserValueRows.put(db, key: .init(key), value: value, device: device, now: 1)
            }
        }
    }

    func seedAnnotation(key: String, mark: String, candidate: AnnotationCandidate) throws {
        try index.session.writeUsers(index.lease) {
            try AnnotationRows.mergeBackup($0, book: key, mark: mark, value: candidate)
        }
    }

    func annotationHeads(_ key: String) throws -> [String: [AnnotationCandidate]] {
        try index.session.readUsers(index.lease) { try AnnotationRows.snapshot($0, key: key).groups }
    }

    func metadataTokens() throws -> [String] {
        try index.session.readUsers(index.lease) {
            try String.fetchAll(
                $0,
                sql: """
                    SELECT token FROM usr.metadata_text_candidate UNION ALL
                    SELECT token FROM usr.tag_candidate UNION ALL
                    SELECT token FROM usr.cover_candidate ORDER BY token
                    """)
        }
    }

    func annotationRecordIDs() throws -> [String] {
        try index.session.readUsers(index.lease) {
            try String.fetchAll($0, sql: "SELECT record_id FROM usr.annotation_candidate ORDER BY partition,record_id")
        }
    }

    func seedPosition(
        _ key: String, offset: UInt64, hint: PositionSourceHint? = nil,
        time: Int64 = 123456, token: String = "fixture"
    ) throws {
        try index.session.writeUsers(index.lease) { db in
            if try ReadingPositionRows.partition(for: key) == 1 {
                _ = try ReadingPositionRows.recordPosition(
                    db, book: key, offset: offset, hint: hint, file: nil,
                    device: "fixture", now: time, token: token)
            } else {
                try ReadingPositionRows.mergeBackup(
                    db, book: key,
                    incoming: .init(
                        value: .init(content_key: key, offset: offset, source_hint: hint),
                        updated: time, token: token, device: nil))
            }
        }
    }

    func positionToken(_ key: String) throws -> String? {
        try index.session.readUsers(index.lease) {
            try ReadingPositionRows.position($0, book: key, partition: ReadingPositionRows.partition(for: key))?.token
        }
    }

    func coverBytes(id: String, sha: String) throws -> Data? {
        try index.session.readUsers(index.lease) { try UserValueRows.coverBytes($0, id: id, sha: sha) }
    }

    func quarantineAnnotation(book: String, id: String, mark: String, payload: String) throws {
        let name = CausalCloudRows.key(.annotation, id: id).name
        try index.session.writeUsers(index.lease) {
            try CloudInboxRows.apply(
                $0,
                records: [
                    .init(
                        type: CausalCloudRows.Family.annotation.rawValue, name: name, id: id, logical: book,
                        device: nil, mark: mark, payload: payload, systemFields: Data(),
                        archive: Data(payload.utf8), archiveComplete: true, assets: [])
                ], deletions: [], scope: index.lease.scope)
        }
    }

    func quarantineValue(_ key: String, payload: String, partition: Int = 0) throws {
        try index.session.writeUsers(index.lease) { db in
            let book = try? UserValueRows.Key(key).book
            let id = UUID().uuidString
            let bytes = Data(payload.utf8)
            try db.execute(
                sql: """
                    INSERT INTO usr.quarantined_record(partition,source,source_id,source_type,record_id,book_key,logical_key,
                                                        raw_format,raw_bytes,digest,reason,completeness)
                    VALUES (?,'fixture',?,'UserValue',?,?,?,'json',?,?,'unsupported-schema','complete')
                    """, arguments: [partition, id, id, book, key, bytes, DataIdentity.sha(bytes)])
        }
    }
}

extension AIReadingTools {
    init(reader: AppDataService = .shared, lineLimit: Int = 2000, owner: String? = nil) {
        self.init(reader: reader.aiReadingAccess, lineLimit: lineLimit, owner: owner)
    }
}

extension AIReadingReferences {
    init(reader: AppDataService = .shared) {
        self.init(access: reader.aiReadingAccess)
    }
}

@MainActor
extension AIOrganizationPlan {
    convenience init(
        proposal: AIOrganizationProposal,
        scope: LibraryLocation,
        reader: AppDataService = .shared,
        historical: Bool = false,
        moveItem: (@MainActor (LibraryEntry, LibraryLocation, String, AIFileMoveCheck) async -> AIFileExecutionResult)? = nil
    ) {
        self.init(proposal: proposal, scope: scope, host: reader.aiProposalHost, historical: historical, moveItem: moveItem)
    }
}
