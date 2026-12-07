import SwiftUI
import UIKit

struct ReaderToolLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconSize = 22.0

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 6) {
            configuration.icon.font(.system(size: iconSize))
                .frame(maxWidth: iconSize + 4, minHeight: iconSize + 4)
            configuration.title.font(.caption).lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(4)
    }
}

/// Give the toolbar and each row in More the same column geometry.
struct ReaderToolRow: Layout {
    private func columnProposal(_ width: CGFloat) -> ProposedViewSize {
        ProposedViewSize(width: width / 4, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 4 * (subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0)
        let column = columnProposal(width)
        let height = subviews.map { $0.sizeThatFits(column).height }.max() ?? 0
        return CGSize(width: width, height: max(56, height))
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
