import SwiftUI

public struct RetryIconButton: View {
    private let prominent: Bool
    private let action: () -> Void
    @Environment(\.theme) private var theme

    public init(prominent: Bool = false, action: @escaping () -> Void) {
        self.prominent = prominent
        self.action = action
    }

    public var body: some View {
        if prominent {
            button.buttonStyle(ThemedProminentButtonStyle())
        } else {
            button.buttonStyle(.plain).foregroundStyle(Color(uiColor: theme.accent))
        }
    }

    private var button: some View {
        Button(action: action) {
            Label("重试", systemImage: "arrow.clockwise").labelStyle(.iconOnly).font(.body.weight(.semibold))
                .frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit).contentShape(.rect)
        }
    }
}
