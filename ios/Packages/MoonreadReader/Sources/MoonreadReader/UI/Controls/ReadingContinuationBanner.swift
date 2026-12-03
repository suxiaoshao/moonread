import MoonreadDesign
import SwiftUI

struct ReadingContinuationContent: View {
    let message: String
    let busy: Bool
    let accept: () -> Void
    let stay: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: message)
                .font(.footnote)
                .foregroundStyle(Color(uiColor: theme.ink))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 0) { actions }
            }
            .font(.footnote.weight(.medium)).controlSize(.small).disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("syncedReadingProgress")
    }

    @ViewBuilder private var actions: some View {
        Button("跳过去", action: accept)
            .buttonStyle(ThemedProminentButtonStyle())
            .frame(minHeight: LayoutTokens.hit)
            .contentShape(.interaction, .rect)
            .accessibilityIdentifier("acceptSyncedProgress")
        Button(action: stay) {
            Text("留在这里")
                .padding(.horizontal, LayoutTokens.compact)
                .frame(minHeight: LayoutTokens.hit).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(Color(uiColor: theme.secondary))
        .accessibilityIdentifier("stayAtLocalProgress")
    }
}
