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

public struct RetryErrorRow: View {
    private let message: Text
    private let muted: Bool
    private let retryIdentifier: String?
    private let retry: () -> Void
    @Environment(\.theme) private var theme

    public init(_ message: Text, muted: Bool = false, retryIdentifier: String? = nil, retry: @escaping () -> Void) {
        self.message = message
        self.muted = muted
        self.retryIdentifier = retryIdentifier
        self.retry = retry
    }

    public var body: some View {
        HStack(spacing: LayoutTokens.control) {
            Label {
                message
            } icon: {
                Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
            }
            .font(.footnote).foregroundStyle(Color(uiColor: muted ? theme.secondary : theme.destructive))
            .frame(maxWidth: .infinity, alignment: .leading)
            RetryIconButton(action: retry)
                .accessibilityIdentifier(retryIdentifier ?? "", isEnabled: retryIdentifier != nil)
        }
        .padding(.horizontal, LayoutTokens.control).padding(.vertical, LayoutTokens.compact)
        .background(Color(uiColor: theme.destructive).opacity(0.09), in: .rect(cornerRadius: 12))
    }
}
