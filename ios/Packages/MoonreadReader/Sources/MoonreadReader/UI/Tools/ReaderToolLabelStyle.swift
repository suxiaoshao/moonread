import SwiftUI
import UIKit

struct ReaderToolLabelStyle: LabelStyle {
    var tight = false
    @ScaledMetric(relativeTo: .body) private var iconSize = 22.0

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 6) {
            configuration.icon.font(.system(size: iconSize))
                .frame(maxWidth: iconSize + 4, minHeight: iconSize + 4)
            configuration.title.font(.caption).lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 4).padding(.vertical, tight ? 0 : 4)
    }
}

/// The shared round button centers its visible face in a larger touch target.
/// Let the outer part of that target extend into the reader row's trailing margin.
struct ReaderRoundCloseAlignment: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var glassInset = 3.0
    @ScaledMetric(relativeTo: .title2) private var symbolInset = 15.0

    func body(content: Content) -> some View {
        content
            .contentShape(.interaction, .rect)
            .padding(.trailing, -inset)
    }

    private var inset: CGFloat {
        if #available(iOS 26.0, *) { glassInset } else { symbolInset }
    }
}

/// Give the toolbar and each row in More the same column geometry.
struct ReaderToolRow: Layout {
    var tight = false
    private func columnProposal(_ width: CGFloat) -> ProposedViewSize {
        ProposedViewSize(width: width / 4, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 4 * (subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0)
        let column = columnProposal(width)
        let height = subviews.map { $0.sizeThatFits(column).height }.max() ?? 0
        return CGSize(width: width, height: max(tight ? 48 : 56, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width / 4
        for (index, view) in subviews.enumerated() {
            view.place(
                at: CGPoint(x: bounds.minX + (CGFloat(index) + 0.5) * width, y: bounds.midY),
                anchor: .center, proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}
