import Foundation
import SwiftUI

/// Immutable options derived at the app entry point. Other entry points and
/// independently constructed services use production defaults unless configured.
public struct LaunchEnvironment: Sendable {
    public enum Fixture: Hashable, Sendable {
        case aiExpansion
        case aiKeyWriteFailure
        case aiLoginBrowser
        case aiModelPicker
        case aiModelPickerDense
        case aiModelReference
        case aiNoteRetry
        case aiReview
        case aiReviewReplace
        case aiSharing
        case aiTasks
        case annotationConflict
        case annotationDeleteConflict
        case blankLineNoCover
        case blankLinePages
        case blankLineProjection
        case bookshelf
        case bookshelfBatch
        case chapterCatalogue
        case chapterPreviewError
        case chatgptCapacity
        case dataManagement
        case managedMetadata
        case downloadProgress
        case encoding
        case encodingBe
        case feedbackCopy
        case introduction
        case introductionDirectoryFailure
        case introductionScreenshots
        case libraryTrash
        case migrationReadFailure
        case onboardingCloud
        case onboardingExisting
        case onboardingLocal
        case progressive
        case readerFixture
        case readerOrigin
        case recentRestoration
        case reviewPrompt
        case shelfRecovery
        case slowLibrary
        case slowScan
        case smoke
        case chapterVolumes
        case inlineChapters
        case smokeRestored
        case statisticsFixture
        case storeScreenshots
        case syncContinuation
        case tips
    }

    public enum Appearance: Sendable { case light, dark }

    public struct ReaderOpen: Sendable {
        public fileprivate(set) var benchmark = false
        public fileprivate(set) var session: UUID?
        public fileprivate(set) var mode = "resume"
        public fileprivate(set) var gateDelay: TimeInterval = 0
        public fileprivate(set) var dark = false
        public fileprivate(set) var reduceMotion = false
    }

    public static let production = Self()

    public private(set) var uiTesting = false
    public private(set) var sessionArgumentPresent = false
    // Defaults suites and paths historically use the original session spelling.
    public private(set) var sessionArgument: String?
    public private(set) var session: UUID?
    public var uiTestSession: UUID? { uiTesting ? session : nil }
    public private(set) var appAppearance: Appearance?
    public private(set) var storefront: String?
    public private(set) var storeCapture: Data?
    public private(set) var readerSettingsFixture: String?
    public private(set) var disableTips = false
    public private(set) var readerEvents = false
    public private(set) var memoryCredentials = false
    public private(set) var runningUnitTests = false
    public private(set) var readerOpen = ReaderOpen()
    private var fixtures: Set<Fixture> = []

    private init() {}
    public func has(_ fixture: Fixture) -> Bool { fixtures.contains(fixture) }

    public static func load() -> Self {
        #if DEBUG || READER_OPEN_DIAGNOSTICS
            let process = ProcessInfo.processInfo
            let arguments = process.arguments
            let environment = process.environment
            return parse(arguments: arguments, environment: environment)
        #else
            return .production
        #endif
    }

    #if DEBUG || READER_OPEN_DIAGNOSTICS
        private static func parse(arguments: [String], environment: [String: String]) -> Self {
            var launch = Self.production
            let switches = Set(arguments)
            func value(_ flag: String) -> String? {
                guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
                return arguments[index + 1]
            }
            #if DEBUG
                launch.uiTesting = switches.contains("--ui-testing")
                launch.sessionArgumentPresent = switches.contains("--ui-test-session")
                launch.sessionArgument = value("--ui-test-session")
                launch.session = launch.sessionArgument.flatMap(UUID.init(uuidString:))
                launch.appAppearance = value("--ui-test-app-appearance").map { $0 == "dark" ? .dark : .light }
                launch.storefront = value("--ui-test-storefront")
                launch.disableTips = switches.contains("--disable-tips")
                launch.readerEvents = environment["MOONREAD_READER_EVENTS"] == "1"
                launch.memoryCredentials = environment["MOONREAD_TEST_CREDENTIALS"] == "memory"
                launch.runningUnitTests = environment["XCTestConfigurationFilePath"] != nil
                if launch.uiTestSession != nil { launch.readerSettingsFixture = value("--ui-test-reader-settings") }
                let fixtureFlags: [(String, Fixture)] = [
                    ("--ui-test-ai-expansion", .aiExpansion),
                    ("--ui-test-ai-key-write-failure", .aiKeyWriteFailure),
                    ("--ui-test-ai-login-browser", .aiLoginBrowser),
                    ("--ui-test-ai-model-picker", .aiModelPicker),
                    ("--ui-test-ai-model-picker-dense", .aiModelPickerDense),
                    ("--ui-test-ai-model-reference", .aiModelReference),
                    ("--ui-test-ai-note-retry", .aiNoteRetry),
                    ("--ui-test-ai-review", .aiReview),
                    ("--ui-test-ai-review-replace", .aiReviewReplace),
                    ("--ui-test-ai-sharing", .aiSharing),
                    ("--ui-test-ai-tasks", .aiTasks),
                    ("--ui-test-annotation-conflict", .annotationConflict),
                    ("--ui-test-annotation-delete-conflict", .annotationDeleteConflict),
                    ("--ui-test-blank-line-no-cover", .blankLineNoCover),
                    ("--ui-test-blank-line-pages", .blankLinePages),
                    ("--ui-test-blank-line-projection", .blankLineProjection),
                    ("--ui-test-bookshelf", .bookshelf),
                    ("--ui-test-bookshelf-batch", .bookshelfBatch),
                    ("--ui-test-chapter-catalogue", .chapterCatalogue),
                    ("--ui-test-chapter-preview-error", .chapterPreviewError),
                    ("--ui-test-chatgpt-capacity", .chatgptCapacity),
                    ("--ui-test-data-management", .dataManagement),
                    ("--ui-test-managed-metadata", .managedMetadata),
                    ("--ui-test-download-progress", .downloadProgress),
                    ("--ui-test-encoding", .encoding),
                    ("--ui-test-encoding-be", .encodingBe),
                    ("--ui-test-feedback-copy", .feedbackCopy),
                    ("--ui-test-introduction", .introduction),
                    ("--ui-test-introduction-directory-failure", .introductionDirectoryFailure),
                    ("--ui-test-introduction-screenshots", .introductionScreenshots),
                    ("--ui-test-library-trash", .libraryTrash),
                    ("--ui-test-migration-read-failure", .migrationReadFailure),
                    ("--ui-test-onboarding-cloud", .onboardingCloud),
                    ("--ui-test-onboarding-existing", .onboardingExisting),
                    ("--ui-test-onboarding-local", .onboardingLocal),
                    ("--ui-test-progressive", .progressive),
                    ("--ui-test-reader-fixture", .readerFixture),
                    ("--ui-test-reader-origin", .readerOrigin),
                    ("--ui-test-recent-restoration", .recentRestoration),
                    ("--ui-test-review-prompt", .reviewPrompt),
                    ("--ui-test-shelf-recovery", .shelfRecovery),
                    ("--ui-test-slow-library", .slowLibrary),
                    ("--ui-test-slow-scan", .slowScan),
                    ("--ui-test-smoke", .smoke),
                    ("--ui-test-chapter-volumes", .chapterVolumes),
                    ("--ui-test-inline-chapters", .inlineChapters),
                    ("--ui-test-smoke-restored", .smokeRestored),
                    ("--ui-test-statistics-fixture", .statisticsFixture),
                    ("--ui-test-store-screenshots", .storeScreenshots),
                    ("--ui-test-sync-continuation", .syncContinuation),
                    ("--ui-test-tips", .tips),
                ]
                launch.fixtures = Set(fixtureFlags.compactMap { switches.contains($0.0) ? $0.1 : nil })
                if launch.uiTesting && launch.has(.storeScreenshots) {
                    launch.storeCapture = value("--ui-test-store-capture").map { Data($0.utf8) }
                }
            #endif
            #if READER_OPEN_DIAGNOSTICS
                launch.readerOpen.benchmark = switches.contains("--reader-open-benchmark")
                launch.readerOpen.session = value("--reader-open-session").flatMap(UUID.init(uuidString:))
                launch.readerOpen.mode = value("--reader-open-mode") ?? "resume"
                launch.readerOpen.gateDelay = max(0, min(5000, Double(value("--reader-open-delay-ms") ?? "0") ?? 0)) / 1000
                launch.readerOpen.dark = switches.contains("--reader-open-dark")
                launch.readerOpen.reduceMotion = switches.contains("--reader-open-reduce-motion")
            #endif
            return launch
        }
    #endif
}

public extension EnvironmentValues {
    @Entry var launchEnvironment = LaunchEnvironment.production
}
