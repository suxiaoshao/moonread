import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI
import UIKit

struct ReaderPreparationActions: Equatable {
    enum Retry: Equatable { case open, resume, reopen }

    let retry: Retry
    let offersEncoding: Bool

    init(failure: (any Error)?, hasReading: Bool, sourceAvailable: Bool) {
        let cause = failure.flatMap { ReaderError(bridging: $0) }
        retry = !hasReading ? .open : (cause == .SourceChanged ? .reopen : .resume)
        switch cause {
        case .Decode, .BinaryContent: offersEncoding = hasReading && sourceAvailable
        default: offersEncoding = false
        }
    }
}

struct ReaderPreparationContent: View {
    let session: ReaderSession
    let route: ReaderRoute
    var information: ReaderCoverInformation? = nil
    var statusOnly = false
    let changeEncoding: (String?) -> Void
    var renderCover: ReaderCoverRenderer? = nil
    @Environment(\.theme) private var theme
    var body: some View {
        if statusOnly { importStatus } else { preparationView }
    }
    private var preparationFraction: Double? {
        if session.isFetchingSource { return session.sourceProgress }
        guard let state = session.snapshot, state.byteProgress.total > 0 else { return nil }
        return min(1, Double(state.byteProgress.read) / Double(state.byteProgress.total))
    }
    private var failureMessage: String? {
        session.preparationFailure.map { ReaderMessages.openingError($0) } ?? session.error
    }
    private var recovery: ReaderPreparationActions {
        ReaderPreparationActions(
            failure: session.preparationFailure, hasReading: session.readingID != nil, sourceAvailable: session.decodingPolicy != nil)
    }

    private var preparationView: some View {
        ReaderTitlePage(
            title: session.book?.title ?? route.title, information: information, contentSHA256: session.book?.readingKey.formalSHA256,
            renderCover: renderCover
        )
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                if session.preparing && failureMessage == nil {
                    if session.opening.showsProgress {
                        HStack(spacing: 12) {
                            LoadingActivity(size: 24, fraction: preparationFraction, delay: .zero)
                            Text(session.isFetchingSource ? "正在获取文件" : "正在准备正文")
                                .font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary))
                        }
                    }
                } else {
                    Text(session.snapshot?.preparation.isPaused == true ? String(localized: "准备已暂停") : String(localized: "暂时无法准备正文"))
                        .font(.headline)
                    if let error = failureMessage {
                        Text(error).font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary))
                            .multilineTextAlignment(.center)
                    }
                    recoveryButtons.buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 20)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: theme.paper))
            .padding(.bottom, 12)
        }
        .accessibilityIdentifier("preparingBook")
    }

    private var importStatus: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if session.preparing { LoadingActivity(size: 28, fraction: preparationFraction) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        session.preparing
                            ? String(localized: "正在准备后续内容")
                            : (session.snapshot?.preparation.isFailed == true ? String(localized: "准备失败") : String(localized: "准备已暂停"))
                    )
                    .font(.subheadline.weight(.medium))
                    if let fraction = preparationFraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.caption).monospacedDigit().foregroundStyle(Color(uiColor: theme.secondary))
                    }
                }
                Spacer()
            }
            if let message = failureMessage {
                Text(message).font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                recoveryButtons.fontWeight(.semibold).buttonStyle(.bordered).controlSize(.small).tint(Color(uiColor: theme.accent))
                    .foregroundStyle(Color(uiColor: theme.accent))
                    .menuIndicator(.visible)
            }
        }
        .padding(16)
        .background(theme.floatingBackground(.thinMaterial), in: .rect(cornerRadius: LayoutTokens.floatingRadius))
        .accessibilityIdentifier("importStatus")
    }

    @ViewBuilder private var recoveryButtons: some View {
        let actions = recovery
        HStack {
            switch actions.retry {
            case .open: Button("重试") { Task { await session.retry(route) } }
            case .resume: Button("重试", action: session.retryPreparation)
            case .reopen: Button("重新打开") { session.restart() }.disabled(session.restartingEncoding)
            }
            if actions.offersEncoding {
                if statusOnly { Spacer() }
                ReaderEncodingMenu(isRestarting: session.restartingEncoding, select: changeEncoding)
            }
        }
    }

}
