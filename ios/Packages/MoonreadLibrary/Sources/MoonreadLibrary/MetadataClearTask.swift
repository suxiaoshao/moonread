import Combine
import MoonreadData
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI

/// One confirmed batch belongs to the settings session, not to the presenting page.
@MainActor @Observable public final class MetadataClearTask {
    typealias Exchange = DataExchangeTask<[ManagedBookMetadata], Int>
    private let execution: DataExchangeExecution?
    private let clear: ([ManagedBookMetadata]) async throws -> Void
    @ObservationIgnored private var accountChanges: AnyCancellable?
    @ObservationIgnored private lazy var exchange = makeExchange()
    @ObservationIgnored private(set) var batchID = UUID()
    private var invalidating = false
    private var stale = false

    public init(
        execution: DataExchangeExecution?, accountSource: AnyObject,
        clear: @escaping ([ManagedBookMetadata]) async throws -> Void
    ) {
        self.execution = execution
        self.clear = clear
        accountChanges = MainActorNotifications.observe(.readingContinuationInvalidated, object: accountSource) { [weak self] in
            self?.invalidate()
        }
    }

    var phase: Exchange.Phase { invalidating ? .idle : exchange.phase }
    var available: Bool { !invalidating && phase == .idle }
    var canRetry: Bool { phase == .failed && !stale }
    var count: Int? { exchange.output }
    var error: String? { exchange.error }

    private func makeExchange() -> Exchange {
        Exchange(
            describeError: { ReaderMessages.error($0) }, execution: execution,
            kind: "metadata-clear", title: String(localized: "清除小说信息", table: "DataManagement"),
            subtitle: String(localized: "正在清除小说信息…", table: "DataManagement"), commitsChanges: true
        ) { [weak self, clear] items, _ in
            do {
                // The writer validates every original lease and value in the same transaction, including on retry.
                try await clear(items)
                return items.count
            } catch ReadingDataError.changed {
                self?.stale = true
                throw ReadingDataError.changed
            }
        }
    }

    @discardableResult func startConfirmed(_ items: [ManagedBookMetadata]) -> Bool {
        guard available, !items.isEmpty else { return false }
        batchID = UUID()
        stale = false
        exchange.start(items)
        return true
    }

    func retry() {
        guard canRetry else { return }
        exchange.retry()
    }

    func finish() { exchange.clear() }
    func waitForStop() async { await exchange.waitForStop() }
    public func sceneDidEnterBackground() { exchange.sceneDidEnterBackground() }

    private func invalidate() {
        guard !invalidating else { return }
        guard exchange.phase == .running else {
            finish()
            return
        }
        invalidating = true
        exchange.cancel()
        Task {
            await exchange.waitForStop()
            exchange.clear()
            invalidating = false
        }
    }
}

public struct MetadataClearSummary: View {
    @Environment(\.theme) private var theme
    @State private var showing = false
    let task: MetadataClearTask

    public init(task: MetadataClearTask) { self.task = task }

    public var body: some View {
        if task.phase != .idle {
            VStack(alignment: .leading, spacing: 12) {
                DataExchangeTaskSummary(
                    symbol: task.phase == .running ? "trash" : task.phase.symbol,
                    iconColor: task.phase == .completed ? theme.success : task.phase == .failed ? theme.warning : theme.secondary,
                    link: Text(task.phase == .running ? "查看" : "查看结果", tableName: "MetadataExchange"),
                    open: { showing = true }
                ) {
                    switch task.phase {
                    case .idle: EmptyView()
                    case .running: Text("正在清除小说信息…", tableName: "DataManagement")
                    case .completed:
                        if let count = task.count {
                            Text("已清除 \(count) 本的小说信息。", tableName: "DataManagement")
                        }
                    case .failed: Text("清除小说信息失败", tableName: "DataManagement")
                    }
                } detail: {
                    EmptyView()
                }
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("metadataClearSummary")
            .modifier(MetadataClearPresentation(task: task, showing: $showing))
        }
    }
}

struct MetadataClearPresentation: ViewModifier {
    let task: MetadataClearTask
    @Binding var showing: Bool
    @State private var acknowledged: UUID?

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: $showing,
            onDismiss: {
                // Keep the result visible while the sheet slides away. Closing alone retains it.
                if acknowledged == task.batchID { task.finish() }
                acknowledged = nil
            }
        ) {
            MetadataClearTaskView(task: task) {
                acknowledged = task.batchID
                showing = false
            }.presentationSizing(.page)
        }
    }
}

private struct MetadataClearTaskView: View {
    let task: MetadataClearTask
    let acknowledge: () -> Void

    var body: some View {
        DataExchangeTaskSheet(
            title: Text("清除小说信息", tableName: "DataManagement"),
            sharing: .constant(nil), onShared: {}, closeIdentifier: "closeMetadataClearTask"
        ) {
            switch task.phase {
            case .idle: Color.clear
            case .running:
                DataExchangeRunningView(title: Text("正在清除小说信息…", tableName: "DataManagement"), stopping: false, symbol: "trash") {
                    ProgressView()
                }
            case .completed:
                if let count = task.count {
                    MetadataStatusView(
                        symbol: task.phase.symbol, title: String(localized: "已清除 \(count) 本的小说信息。", table: "DataManagement"),
                        message: String(localized: "保留阅读记录，不删除小说文件。", table: "DataManagement")
                    ).accessibilityIdentifier("metadataCleared")
                }
            case .failed:
                MetadataStatusView(
                    symbol: task.phase.symbol, title: String(localized: "清除小说信息失败", table: "DataManagement"), message: task.error
                ).accessibilityIdentifier("metadataClearFailed")
            }
        } footer: {
            if task.phase == .completed || task.phase == .failed {
                MetadataTaskActions {
                    if task.canRetry {
                        Button {
                            task.retry()
                        } label: {
                            Text("重试").frame(maxWidth: .infinity)
                        }.buttonStyle(MetadataActionButtonStyle(prominent: true)).accessibilityIdentifier("retryMetadataClearTask")
                    }
                    Button(action: acknowledge) {
                        Group {
                            if task.phase == .completed { Text("完成") } else { Text("关闭") }
                        }.frame(maxWidth: .infinity)
                    }.buttonStyle(MetadataActionButtonStyle(prominent: task.phase == .completed))
                        .accessibilityIdentifier("finishMetadataClearTask")
                }
            }
        }
    }
}
