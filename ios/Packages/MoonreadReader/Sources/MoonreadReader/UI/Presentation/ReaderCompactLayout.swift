import SwiftUI

/// Only the incoming accessory supplies the next natural height. Departing
/// content is still laid out for its opacity transition, but cannot delay a
/// shrink or add a second height to the measurement.
struct ReaderCompactFace: Hashable {
    let content: ReaderCompactContent
    var hasSearchPreview = false
}

struct ReaderCompactIdentity: LayoutValueKey {
    static let defaultValue = ReaderCompactFace(content: .none)
}
struct ReaderCompactLayout: Layout {
    let selection: ReaderCompactFace
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let target = subviews.first { $0[ReaderCompactIdentity.self] == selection }
        return target?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
