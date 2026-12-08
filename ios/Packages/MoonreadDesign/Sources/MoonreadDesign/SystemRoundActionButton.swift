import SwiftUI

/// The circular close and confirm controls used in floating tools.
public struct SystemRoundActionButton: View {
    public enum Role { case close, confirm }

    private let title: LocalizedStringKey
    private let role: Role
    private let fillsFrame: Bool
    private let action: () -> Void
    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .body) private var size = LayoutTokens.hit + LayoutTokens.compact

    public init(_ title: LocalizedStringKey, role: Role, fillsFrame: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.fillsFrame = fillsFrame
        self.action = action
    }

    public var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                Button(role: role == .close ? .close : .confirm, action: action) {
                    Image(systemName: symbol).font(.body.weight(.semibold))
                        .frame(maxWidth: fillsFrame ? .infinity : nil, maxHeight: fillsFrame ? .infinity : nil)
                        .contentShape(.rect)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                .buttonSizing(fillsFrame ? .flexible : .automatic)
                .frame(width: size, height: size)
            } else {
                Button(action: action) {
                    Image(systemName: symbol + ".circle.fill").font(.title2)
                        .symbolRenderingMode(.hierarchical).foregroundStyle(Color(uiColor: theme.secondary))
                        .frame(width: size, height: size, alignment: fillsFrame ? .trailing : .center)
                        .contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }
        .tint(Color(uiColor: theme.ink))
        .accessibilityLabel(Text(title))
    }

    private var symbol: String { role == .close ? "xmark" : "checkmark" }
}
