import MoonreadCoreBindings
import MoonreadDesign
import MoonreadReader
import SwiftUI
import UIKit

/// Settings retain their own scroll and focus state while the preview covers them.
struct ReadingSettingsControls: View {
    @Binding var settings: ReaderSettings
    @Binding var tab: ReadingSettingsTab
    @Binding var editedAppearance: ThemeAppearance?
    let encoding: String?
    let isRestartingEncoding: Bool
    let changeEncoding: ((String?) -> Void)?
    let pageDefaults: ReadingPageMargins
    var bottomContentInset: CGFloat = 0
    @Binding var numberEdit: ReadingNumberEdit?
    let editPalette: (PaletteDraft) -> Void
    @Environment(ThemeStore.self) private var themes
    @Environment(\.theme) private var theme
    private var appearance: ThemeAppearance { editedAppearance ?? themes.reader.plan.appearance }

    var body: some View {
        VStack(spacing: 0) {
            Picker("阅读设置分类", selection: $tab) {
                ForEach(ReadingSettingsTab.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
                .padding(.horizontal, LayoutTokens.content).padding(.vertical, LayoutTokens.compact)
                .accessibilityIdentifier("readerThemeTabs")
            switch tab {
            case .colors: colors
            case .typography: typography
            case .controls: ReaderControlsForm(settings: $settings, bottomContentInset: bottomContentInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: theme.canvas))
    }
    private var colors: some View {
        VStack(spacing: 0) {
            HStack {
                Text("明暗模式")
                Spacer()
                Picker(
                    "明暗模式",
                    selection: Binding(
                        get: { themes.snapshot.preferences.readerMode }, set: { mode in themes.update { $0.readerMode = mode } })
                ) {
                    Text("跟随应用").tag(ReaderAppearanceMode.app)
                    Text("跟随系统").tag(ReaderAppearanceMode.system)
                    Text("浅色").tag(ReaderAppearanceMode.light)
                    Text("深色").tag(ReaderAppearanceMode.dark)
                }.labelsHidden().accessibilityIdentifier("readerAppearanceMode")
            }.frame(minHeight: LayoutTokens.hit).padding(.horizontal, LayoutTokens.page)
            Picker("编辑配色", selection: Binding(get: { appearance }, set: { editedAppearance = $0 })) {
                Text("浅色时").tag(ThemeAppearance.light).accessibilityIdentifier("paletteSlot-light")
                Text("深色时").tag(ThemeAppearance.dark).accessibilityIdentifier("paletteSlot-dark")
            }.pickerStyle(.segmented).padding(.horizontal, LayoutTokens.content).padding(.bottom, LayoutTokens.compact)
                .accessibilityIdentifier("readerPaletteSlots")
            PalettePicker(
                reader: true, appearance: appearance, embedded: true, bottomContentInset: bottomContentInset, editPalette: editPalette)
        }
    }
    private func binding<Value>(_ key: WritableKeyPath<ReaderSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: key] },
            set: { value in
                var next = settings
                next[keyPath: key] = value
                settings = next
            })
    }
    private var fontName: String {
        if case .imported(let font, _) = settings.fontChoice { return ReaderFontLibrary.shared.name(for: font) }
        guard case .builtin(let font) = settings.fontChoice else { return String(localized: "系统") }
        switch font {
        case .system: return String(localized: "系统")
        case .serif: return String(localized: "宋体")
        case .rounded: return String(localized: "圆体")
        }
    }
    private var typography: some View {
        let defaults = defaultReaderSettings()
        return Form {
            if let encoding, let changeEncoding {
                Section("本书") {
                    ReaderEncodingMenu(title: "文字编码", value: encoding, isRestarting: isRestartingEncoding, select: changeEncoding)
                        .accessibilityIdentifier("bookTextEncoding")
                }.listRowBackground(Color(uiColor: theme.surface))
            }
            Section("基本设置") {
                NavigationLink {
                    ReaderFontPicker()
                } label: {
                    LabeledContent("字体") {
                        Text(verbatim: fontName).foregroundStyle(Color(uiColor: theme.secondary))
                    }
                }.accessibilityIdentifier("readingFont")
                Picker("首行缩进", selection: binding(\.indent)) {
                    Text("按原文").tag(ReadingIndent.original)
                    Text("智能两字").tag(ReadingIndent.smart)
                }.accessibilityIdentifier("readingIndent")
                Toggle(isOn: binding(\.showReadingInfo)) {
                    Text("显示顶部阅读信息")
                    Text("章节、阅读进度、时间和电量")
                }
                .accessibilityIdentifier("showReadingInfo")
            }.listRowBackground(Color(uiColor: theme.surface))
            Section {
                numberRow(
                    "字号", value: binding(\.fontSize), range: typographyControls.fontSize.range, step: typographyControls.fontSize.step,
                    id: "fontSize")
                numberRow(
                    "行距", value: binding(\.lineSpacing), range: typographyControls.lineSpacing.range,
                    step: typographyControls.lineSpacing.step, id: "lineSpacing")
                numberRow(
                    "段间距", value: binding(\.paragraphSpacing), range: typographyControls.paragraphSpacing.range,
                    step: typographyControls.paragraphSpacing.step, id: "paragraphSpacing")
            } header: {
                resetHeader(
                    "字号与间距", label: "恢复字号与间距默认值", id: "resetTypography",
                    edited: settings.fontSize != defaults.fontSize || settings.lineSpacing != defaults.lineSpacing
                        || settings.paragraphSpacing != defaults.paragraphSpacing
                ) {
                    var next = settings
                    next.fontSize = defaults.fontSize
                    next.lineSpacing = defaults.lineSpacing
                    next.paragraphSpacing = defaults.paragraphSpacing
                    settings = next
                }
            }.listRowBackground(Color(uiColor: theme.surface))
            Section {
                numberRow("左右边距", value: binding(\.horizontalMargin), range: 12...48, step: 2, id: "horizontalMargin")
                numberRow("最大行宽", value: binding(\.maximumLineWidth), range: 320...1200, step: 40, id: "maximumLineWidth")
            } header: {
                resetHeader(
                    "页面宽度", label: "恢复页面宽度默认值", id: "resetPageWidth",
                    edited: settings.horizontalMargin != defaults.horizontalMargin || settings.maximumLineWidth != defaults.maximumLineWidth
                ) {
                    var next = settings
                    next.horizontalMargin = defaults.horizontalMargin
                    next.maximumLineWidth = defaults.maximumLineWidth
                    settings = next
                }
            }.listRowBackground(Color(uiColor: theme.surface))
            if settings.mode == .pages {
                Section {
                    pageMargin("上边距（有顶部信息）", \.withInfo, \.withInfo, id: "pageTopWithInfo")
                        .disabled(!settings.showReadingInfo)
                    pageMargin("上边距（无顶部信息）", \.withoutInfo, \.withoutInfo, maximum: 96, id: "pageTopWithoutInfo")
                        .disabled(settings.showReadingInfo)
                    pageMargin("下边距", \.bottom, \.bottom, id: "pageBottom")
                } header: {
                    resetHeader(
                        "上下边距（左右分页）", label: "恢复当前分页边距默认值", id: "resetPageMargins",
                        edited: pageDefaults.resolving(settings) != pageDefaults
                    ) { settings = pageDefaults.resetting(settings) }
                }.listRowBackground(Color(uiColor: theme.surface))
            }
        }
        .contentMargins(.top, LayoutTokens.compact, for: .scrollContent)
        .contentMargins(.bottom, bottomContentInset, for: .scrollContent)
        .themedPage().accessibilityIdentifier("readerTypographyControls")
    }
    private func resetHeader(
        _ title: LocalizedStringKey, label: LocalizedStringKey, id: String, edited: Bool, reset: @escaping () -> Void
    ) -> some View {
        let labelView = Label("恢复默认", systemImage: "arrow.counterclockwise")
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color(uiColor: theme.accent))
            .textCase(nil)
        // Let the label size the header. Only the button needs the larger hit area.
        let action = labelView.hidden().accessibilityHidden(true).overlay {
            if edited {
                Button(action: reset) {
                    labelView.frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit).contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(label))
                .accessibilityIdentifier(id)
            }
        }
        // Keep the same section geometry when the action appears or disappears.
        return ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: LayoutTokens.compact)
                action.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                action.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
    private func pageMargin(
        _ title: LocalizedStringResource, _ key: WritableKeyPath<PageMarginOverrides, Double?>,
        _ resolved: KeyPath<ReadingPageMargins, Double>,
        maximum: Double = 48, id: String
    )
        -> some View
    {
        let value = Binding(
            get: { pageDefaults.resolving(settings)[keyPath: resolved] }, set: { settings = pageDefaults.editing(settings, key, to: $0) })
        return numberRow(title, value: value, range: 0...maximum, step: 2, id: id)
    }
    private func numberRow(
        _ title: LocalizedStringResource, value: Binding<Double>, range: ClosedRange<Double>, step: Double, id: String
    )
        -> some View
    {
        HStack(spacing: LayoutTokens.compact) {
            Button {
                numberEdit = ReadingNumberEdit(title: title, value: value, range: range, step: step)
            } label: {
                HStack {
                    Text(title)
                    Spacer(minLength: LayoutTokens.compact)
                    Text(value.wrappedValue, format: .number.grouping(.never).precision(.fractionLength(0)))
                        .foregroundStyle(Color(uiColor: theme.accent))
                }
                .frame(maxWidth: .infinity, minHeight: LayoutTokens.hit)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id + "-input")
            Stepper(value: value, in: range, step: step, format: .number.precision(.fractionLength(0))) { Text(title) }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier(id)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: LayoutTokens.content, bottom: 4, trailing: LayoutTokens.content))
    }
}

struct ReadingNumberEdit {
    let title: LocalizedStringResource
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double

    func proposed(_ text: String?) -> Double? {
        guard let text, let number = Int(text) else { return nil }
        let candidate = Double(number)
        guard range.contains(candidate), (candidate - range.lowerBound).truncatingRemainder(dividingBy: step) == 0 else { return nil }
        return candidate
    }
}

// UIAlertController lets us select the initial value and validate each keystroke
// on the alert's own field, without observing the keyboard or scrolling the form.
struct ReadingNumberAlert: UIViewControllerRepresentable {
    @Binding var edit: ReadingNumberEdit?
    @Environment(\.theme) private var theme

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard let item = edit, controller.view.window != nil, controller.presentedViewController == nil else { return }
        let alert = UIAlertController(title: String(localized: item.title), message: nil, preferredStyle: .alert)
        alert.view.tintColor = theme.accent
        alert.addTextField { field in
            field.keyboardType = .numberPad
            field.text = String(Int(item.value.wrappedValue))
            field.accessibilityLabel = alert.title
        }
        guard let field = alert.textFields?.first else { return }
        let done = UIAlertAction(title: String(localized: "完成"), style: .default) { [weak field] _ in
            edit = nil
            if let value = item.proposed(field?.text), value != item.value.wrappedValue { item.value.wrappedValue = value }
        }
        field.addAction(
            UIAction { [weak field, weak done] _ in
                done?.isEnabled = item.proposed(field?.text) != nil
            }, for: .editingChanged)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel) { _ in edit = nil })
        alert.addAction(done)
        alert.preferredAction = done
        controller.present(alert, animated: true) { field.selectAll(nil) }
    }
}

private struct ReaderControlsForm: View {
    @Binding var settings: ReaderSettings
    var bottomContentInset: CGFloat = 0
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion

    private func binding<Value>(_ key: WritableKeyPath<ReaderSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: key] },
            set: { value in
                var next = settings
                next[keyPath: key] = value
                settings = next
            })
    }
    var body: some View {
        Form {
            Section {
                ReadingModePicker(mode: settings.mode) {
                    var value = settings
                    value.mode = $0
                    settings = value
                }
                .equatable().pickerStyle(.segmented).accessibilityIdentifier("readingMode")
                if settings.mode == .pages {
                    ReaderPageTurnEffectPicker(selection: binding(\.pageTurnEffect))
                        .accessibilityIdentifier("pageTurnEffect")
                }
            } header: {
                Text("阅读方式")
            } footer: {
                if settings.mode == .pages && reduceMotion { Text("减弱动态效果已开启，暂时使用「无」。") }
            }.listRowBackground(Color(uiColor: theme.surface))
            Section("屏幕") {
                Picker("屏幕方向", selection: binding(\.orientation)) {
                    Text("跟随系统").tag(ReadingOrientation.system)
                    Text("竖屏").tag(ReadingOrientation.portrait)
                    Text("横屏").tag(ReadingOrientation.landscape)
                }.accessibilityIdentifier("readingOrientation")
                Toggle("阅读常亮", isOn: binding(\.keepAwake)).accessibilityIdentifier("readingKeepAwake")
            }.listRowBackground(Color(uiColor: theme.surface))
            Section("亮度") {
                Toggle(
                    "亮度跟随系统",
                    isOn: Binding(
                        get: { settings.brightness == nil },
                        set: { follows in
                            var value = settings
                            value.brightness = follows ? nil : 0.5
                            settings = value
                        })
                ).accessibilityIdentifier("brightnessFollowsSystem")
                if settings.brightness != nil {
                    HStack(spacing: LayoutTokens.content) {
                        Image(systemName: "sun.min").accessibilityHidden(true)
                        Slider(
                            value: Binding(
                                get: { settings.brightness ?? 0.5 },
                                set: { brightness in
                                    var value = settings
                                    value.brightness = brightness
                                    settings = value
                                }), in: 0...1
                        ) {
                            Text("阅读亮度")
                        }.accessibilityIdentifier("readingBrightness")
                        Image(systemName: "sun.max").accessibilityHidden(true)
                    }.foregroundStyle(Color(uiColor: theme.secondary)).frame(minHeight: LayoutTokens.hit)
                }
            }.listRowBackground(Color(uiColor: theme.surface))
        }.contentMargins(.top, LayoutTokens.compact, for: .scrollContent)
            .contentMargins(.bottom, bottomContentInset, for: .scrollContent)
            .themedPage().accessibilityIdentifier("readerControlOptions")
    }
}
