import MoonreadCoreBindings
import MoonreadDesign
import MoonreadReader
import SwiftUI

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
    var focusedNumber: FocusState<String?>.Binding
    @State private var editedNumber: String?
    @State private var drafts: [String: ReadingNumberDraft] = [:]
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
            case .typography:
                ScrollViewReader { proxy in
                    typography
                        .onChange(of: focusedNumber.wrappedValue) { _, id in
                            if let id { editedNumber = id }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                            if let id = focusedNumber.wrappedValue { proxy.scrollTo(id, anchor: .center) }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                            defer { editedNumber = nil }
                            if let editedNumber, bottomContentInset > ReadingSettingsEditing.collapsedPreviewHeight {
                                proxy.scrollTo(editedNumber, anchor: .top)
                            }
                        }
                }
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
        .contentMargins(.bottom, focusedNumber.wrappedValue == nil ? bottomContentInset : LayoutTokens.section, for: .scrollContent)
        .themedPage().accessibilityIdentifier("readerTypographyControls")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let id = focusedNumber.wrappedValue {
                numberActions(id)
            }
        }
        .scrollDismissesKeyboard(.immediately)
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
    private func numberActions(_ id: String) -> some View {
        let cancel = Button("取消", systemImage: "xmark", role: .cancel) {
            drafts[id] = nil
            focusedNumber.wrappedValue = nil
        }.accessibilityIdentifier("cancelNumber")
        let done = Button("完成", systemImage: "checkmark") { focusedNumber.wrappedValue = nil }
            .foregroundStyle(Color(uiColor: theme.onAccent))
            .disabled(drafts[id].map { $0.value == nil } ?? false)
            .accessibilityIdentifier("finishNumber")
        return HStack {
            if #available(iOS 26.0, *) {
                cancel.buttonStyle(.glass)
                Spacer()
                done.buttonStyle(.glassProminent)
            } else {
                cancel.buttonStyle(.bordered)
                Spacer()
                done.buttonStyle(.borderedProminent)
            }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .tint(Color(uiColor: theme.accent))
        .padding(.horizontal, LayoutTokens.page)
        .padding(.vertical, LayoutTokens.content)
    }
    private func pageMargin(
        _ title: LocalizedStringKey, _ key: WritableKeyPath<PageMarginOverrides, Double?>, _ resolved: KeyPath<ReadingPageMargins, Double>,
        maximum: Double = 48, id: String
    )
        -> some View
    {
        let value = Binding(
            get: { pageDefaults.resolving(settings)[keyPath: resolved] }, set: { settings = pageDefaults.editing(settings, key, to: $0) })
        return numberRow(title, value: value, range: 0...maximum, step: 2, id: id)
    }
    private func numberRow(
        _ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, step: Double, id: String
    )
        -> some View
    {
        ReadingNumberRow(title: title, value: value, range: range, step: step, id: id, focus: focusedNumber, draft: $drafts[id])
            .id(id)
    }
}

private struct ReadingNumberDraft {
    let text: String
    let value: Double?
}

private struct ReadingNumberRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let id: String

    @Environment(\.theme) private var theme
    var focus: FocusState<String?>.Binding
    private var focused: Bool { focus.wrappedValue == id }
    @Binding var draft: ReadingNumberDraft?
    @State private var selection: TextSelection?

    private func parse(_ draft: String) -> Double? {
        guard let number = Int(draft), range.contains(Double(number)) else { return nil }
        let proposed = Double(number)
        return (proposed - range.lowerBound).truncatingRemainder(dividingBy: step) == 0 ? proposed : nil
    }

    private var stepperValue: Binding<Double> {
        Binding(
            get: { draft?.value ?? value },
            set: { next in
                draft = nil
                focus.wrappedValue = nil
                value = next
            })
    }

    var body: some View {
        let current = value.formatted(.number.grouping(.never).precision(.fractionLength(0)))
        let text = Binding(get: { draft?.text ?? current }, set: { draft = ReadingNumberDraft(text: $0, value: parse($0)) })
        HStack(spacing: 0) {
            Button {
                focus.wrappedValue = focused ? nil : id
            } label: {
                Text(title)
                    .frame(maxWidth: .infinity, minHeight: LayoutTokens.hit, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            TextField(title, text: text, selection: $selection)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Color(uiColor: focused ? theme.ink : theme.accent))
                .keyboardType(.numberPad)
                .accessibilityLabel(Text(title))
                .focused(focus, equals: id)
                .onSubmit { focus.wrappedValue = nil }
                .onChange(of: focused) { _, active in
                    if active {
                        selection = TextSelection(range: current.startIndex..<current.endIndex)
                    } else {
                        if let parsed = draft?.value, parsed != value { value = parsed }
                        draft = nil
                        selection = nil
                    }
                }
                .frame(width: 46, height: 34)
                .padding(.horizontal, 6)
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 11)
                            .fill(Color(uiColor: theme.input))
                            .stroke(Color(uiColor: theme.focus), lineWidth: 1)
                    }
                }
                .accessibilityIdentifier(id + "-input")
            Stepper(title, value: stepperValue, in: range, step: step, format: .number.precision(.fractionLength(0)))
                .labelsHidden()
                .fixedSize()
                .disabled(focused && draft != nil && draft?.value == nil)
                .accessibilityIdentifier(id)
                .padding(.leading, LayoutTokens.content)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: LayoutTokens.content, bottom: 4, trailing: LayoutTokens.content))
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
