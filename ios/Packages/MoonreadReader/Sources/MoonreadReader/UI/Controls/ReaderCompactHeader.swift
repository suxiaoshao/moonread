import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import SwiftUI
import UIKit

struct ReaderCompactHeader: View {
    let session: ReaderSession
    let battery: ReaderBattery
    let book: BookInfo
    let readerWidth: CGFloat
    let compactHeaderHeight: CGFloat
    let sharingExcerpt: Bool
    let showControls: () -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Text(session.showingCover ? String(localized: "封面") : (session.chapter?.title ?? book.title))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("readingChapter")
                if !session.incomplete && !session.showingCover {
                    Text("·").accessibilityHidden(true)
                    progress(book: book).fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if sharingExcerpt {
                InlineTaskProgress(title: Text("正在准备分享")).fixedSize()
            } else if session.atPreparedEdge {
                let failed = session.snapshot?.preparation.isFailed == true
                let title: LocalizedStringKey = session.preparing ? "后续准备中" : failed ? "查看问题" : "准备已暂停"
                Button(action: showControls) {
                    HStack(spacing: 3) {
                        Text(title)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold)).accessibilityHidden(true)
                    }
                    .foregroundStyle(Color(uiColor: failed ? theme.destructive : theme.accent))
                    .fixedSize()
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("preparedEdge")
            }
            HStack(spacing: 5) {
                TimelineView(.everyMinute) { timeline in
                    Text(timeline.date, format: .dateTime.hour().minute())
                        .monospacedDigit()
                        .accessibilityLabel("当前时间")
                        .accessibilityValue(timeline.date.formatted(.dateTime.hour().minute()))
                        .accessibilityIdentifier("readingClock")
                }
                if let symbol = battery.symbol {
                    Image(systemName: symbol)
                        .accessibilityLabel(battery.accessibilityLabel)
                        .accessibilityIdentifier("readingBattery")
                }
            }
            .fixedSize()
        }
        .font(.system(size: 11))
        .foregroundStyle(Color(uiColor: theme.secondary))
        .padding(.horizontal, ReadingTypography.insets(session.settings ?? defaultReaderSettings(), width: readerWidth).left)
        .frame(height: compactHeaderHeight)
        // The full-screen reader supplies the continuous paper behind this overlay.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readerCompactHeader")
        .allowsHitTesting(session.atPreparedEdge && !sharingExcerpt)
    }

    private func progress(book: BookInfo) -> some View {
        let fraction = ReadingProgress.fraction(session.anchor, of: book.byteCount)
        return Text(fraction, format: .percent.precision(.fractionLength(1)))
            .monospacedDigit()
            .accessibilityLabel("阅读进度")
            .accessibilityIdentifier("readingProgress")
            #if DEBUG
                .accessibilityValue(
                    session.launchEnvironment.uiTesting
                        ? String(session.anchor)
                        : fraction.formatted(.percent.precision(.fractionLength(1))))
            #else
                .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(1))))
            #endif
    }

}
