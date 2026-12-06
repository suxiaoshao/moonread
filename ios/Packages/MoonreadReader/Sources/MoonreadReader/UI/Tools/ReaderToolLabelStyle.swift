import SwiftUI
import UIKit

struct ReaderToolLabelStyle: LabelStyle {
    var titleLineLimit = 1
    @ScaledMetric(relativeTo: .body) private var iconSize = 22.0
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 6) {
            configuration.icon.font(.system(size: iconSize)).frame(width: iconSize + 4, height: iconSize + 4)
            configuration.title.font(.caption).lineLimit(titleLineLimit, reservesSpace: titleLineLimit > 1)
        }
        .padding(.vertical, 4)
    }
}
