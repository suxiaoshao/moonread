import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI

public struct ReaderPageTurnEffectPicker: View {
    @Binding private var selection: PageTurnEffect
    @Environment(\.moonreadReduceMotion) private var reduceMotion

    public init(selection: Binding<PageTurnEffect>) {
        _selection = selection
    }

    public var body: some View {
        Picker("翻页效果", selection: reduceMotion ? .constant(.none) : $selection) {
            ForEach([PageTurnEffect.slide, .curl, .none], id: \.self) { effect in
                Text(title(effect)).tag(effect)
            }
        }
        .pickerStyle(.menu)
        .disabled(reduceMotion)
        .accessibilityValue(Text(title(reduceMotion ? .none : selection)))
    }

    private func title(_ effect: PageTurnEffect) -> LocalizedStringKey {
        switch effect {
        case .slide: "滑动"
        case .curl: "仿真"
        case .none: "无"
        }
    }
}
