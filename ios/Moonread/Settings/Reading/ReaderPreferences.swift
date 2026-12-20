import MoonreadCoreBindings
import MoonreadDataTypes
import MoonreadDesign
import MoonreadReader
import SwiftUI

struct ReaderSettingsView: View {
    @State private var numberEdit: ReadingNumberEdit?
    @State private var pageDefaults = ReadingPageMargins.unobstructed
    @Environment(\.launchEnvironment) private var launchEnvironment
    @Binding var settings: ReaderSettings
    let preview: ReadingPreviewSource
    let encoding: String?
    let isRestartingEncoding: Bool
    let changeEncoding: ((String?) -> Void)?
    @Environment(ThemeStore.self) private var themes
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale
    @AppStorage("readingSettingsTab") private var tab = ReadingSettingsTab.typography
    @State private var localEditing = ReadingSettingsEditing()
    let editing: ReadingSettingsEditing?
    var editorClosed: () -> Void = {}
    private var editor: ReadingSettingsEditing { editing ?? localEditing }
    private var editedAppearance: ThemeAppearance? {
        get { editor.editedAppearance }
        nonmutating set { editor.editedAppearance = newValue }
    }
    private var previewPresented: Bool {
        get { editor.previewPresented }
        nonmutating set { editor.previewPresented = newValue }
    }
    private var previewDetent: PresentationDetent {
        get { editor.previewDetent }
        nonmutating set { editor.previewDetent = newValue }
    }
    @State private var previewHeight: CGFloat = 0
    @State private var departingPreviewInset: CGFloat?
    private var draft: PaletteDraft? {
        get { editor.draft }
    }
    private var navigation: NavigationPresentationState {
        get { editor.navigation }
        nonmutating set { editor.navigation = newValue }
    }
    private var previewPosition: ReadingPreviewPosition {
        get { editor.previewPosition }
        nonmutating set { editor.previewPosition = newValue }
    }
    private var previewVisible: Bool {
        get { editor.previewVisible }
        nonmutating set { editor.previewVisible = newValue }
    }

    init(
        settings: Binding<ReaderSettings>, preview: ReadingPreviewSource = .sample, encoding: String? = nil,
        isRestartingEncoding: Bool = false, changeEncoding: ((String?) -> Void)? = nil,
        editing: ReadingSettingsEditing? = nil, editorClosed: @escaping () -> Void = {}
    ) {
        _settings = settings
        self.preview = preview
        self.encoding = encoding
        self.isRestartingEncoding = isRestartingEncoding
        self.changeEncoding = changeEncoding
        self.editing = editing
        self.editorClosed = editorClosed
    }
    private var appearance: ThemeAppearance { editedAppearance ?? themes.reader.plan.appearance }
    private let collapsedDetent = PresentationDetent.height(ReadingSettingsEditing.collapsedPreviewHeight)
    private var fullScreenPreview: Bool { verticalSizeClass == .compact }
    private var previewCollapsed: Bool { !fullScreenPreview && previewDetent == collapsedDetent }
    private var previewTheme: ThemeSurface {
        if let draft {
            return ThemeSurface(
                plan: ResolvedTheme(
                    highContrast: themes.highContrast,
                    surface: .palette(appearance: draft.palette.appearance, id: draft.palette.id, colors: draft.palette.colors)))
        }
        var snapshot = themes.snapshot
        snapshot.preferences.readerMode = appearance == .light ? .light : .dark
        guard let plan = try? resolveThemes(value: snapshot, system: themes.system, highContrast: themes.highContrast) else {
            return themes.reader
        }
        return ThemeSurface(plan: plan.reader, readerTexture: plan.readerTexture)
    }
    var body: some View {
        @Bindable var editing = editor
        GeometryReader { geometry in
            // Keep enough room for both native controls and readable text.
            let wide = geometry.size.width >= 760
            let compact = horizontalSizeClass == .compact
            // The sheet's measured height can include or exclude the home
            // indicator inset as its content changes. Never subtract that
            // inset from the space reserved for the collapsed controls.
            let minimumInset = ReadingSettingsEditing.collapsedPreviewHeight
            let previewInset =
                previewCollapsed ? minimumInset : max(minimumInset, previewHeight - geometry.safeAreaInsets.bottom)
            let floatingPreview = compact && !wide && !fullScreenPreview
            let bottomContentInset =
                if floatingPreview {
                    navigation.isSuspended
                        ? departingPreviewInset ?? min(geometry.size.height, previewInset)
                        : min(geometry.size.height, previewInset)
                } else {
                    CGFloat.zero
                }
            HStack(spacing: 0) {
                ReadingSettingsControls(
                    settings: $settings, tab: $tab, editedAppearance: $editing.editedAppearance, encoding: encoding,
                    isRestartingEncoding: isRestartingEncoding, changeEncoding: changeEncoding,
                    pageDefaults: pageDefaults,
                    bottomContentInset: bottomContentInset,
                    numberEdit: $numberEdit,
                    editPalette: { value in
                        if compact && !wide && previewPresented { previewDetent = .large }
                        editor.beginPalette(value, presenter: previewVisible ? .preview : .settings)
                    }
                )
                .frame(width: wide ? min(400, geometry.size.width * 0.46) : nil)
                .frame(maxHeight: .infinity, alignment: .top)
                if wide && !editor.previewPalettePresented {
                    readingPreview
                        .background {
                            ReadingPreviewBackdrop(surface: previewTheme)
                        }
                        .clipShape(.rect(cornerRadius: 16))
                        .padding(LayoutTokens.content)
                }
            }
            .background { ReadingMarginWindow(defaults: $pageDefaults) }
            .safeAreaInset(edge: .bottom) {
                if !wide && !compact {
                    VStack(spacing: 0) {
                        Button {
                            withAnimation(MotionTokens.panel(reduced: reduceMotion)) {
                                previewDetent = previewDetent == collapsedDetent ? .medium : collapsedDetent
                            }
                        } label: {
                            HStack {
                                Text("阅读预览 · \(Int(settings.fontSize))").font(.caption.weight(.medium))
                                Spacer()
                                Image(systemName: previewDetent == collapsedDetent ? "chevron.up" : "chevron.down")
                            }.frame(minHeight: LayoutTokens.hit).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color(uiColor: previewTheme.secondary))
                        .padding(.horizontal, LayoutTokens.content)
                        .accessibilityIdentifier("toggleReadingPreview")
                        if previewDetent != collapsedDetent {
                            readingPreview.frame(height: min(300, geometry.size.height * 0.4))
                        }
                    }
                    .background {
                        ReadingPreviewBackdrop(surface: previewTheme)
                    }
                } else if compact && !wide && fullScreenPreview && !previewPresented {
                    Button("阅读预览", systemImage: "doc.text.magnifyingglass") {
                        previewDetent = .large
                        previewPresented = true
                    }
                    .frame(maxWidth: .infinity, minHeight: LayoutTokens.hit)
                    .accessibilityIdentifier("showReadingPreview")
                }
            }
            .background(Color(uiColor: theme.canvas).ignoresSafeArea())
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(.visible, for: .navigationBar)
            .toolbarVisibility(compact ? .hidden : .automatic, for: .tabBar)
            .statusBarHidden(false)
            .background {
                readerNavigationObserver(
                    willLeave: { _ in
                        if !navigation.isSuspended { departingPreviewInset = bottomContentInset }
                        previewPosition.capture()
                        navigation.begin(hasPresentation: previewVisible)
                    }, completed: { _, cancelled in navigation.finish(cancelled: cancelled) })
            }
            .onAppear { navigation.appear() }
            // A new reader visit and a rotation back from a dismissed landscape
            // preview both need a sheet. Leave an active detent alone.
            .onChange(
                of: compact && !wide && !fullScreenPreview && !navigation.isSuspended && !previewPresented && draft == nil,
                initial: true
            ) { _, needsPreview in
                guard needsPreview else { return }
                previewDetent = collapsedDetent
                previewPresented = true
            }
            .sheet(item: editor.paletteBinding(.settings), onDismiss: editorClosed) { value in
                paletteEditor(value)
            }
            .sheet(
                isPresented: Binding(
                    get: {
                        editor.previewPalettePresented
                            || (compact && !wide && previewPresented && !navigation.isSuspended)
                    },
                    set: {
                        guard !editor.previewPalettePresented else { return }
                        if compact && !wide && !navigation.isSuspended { previewPresented = $0 }
                    }),
                onDismiss: {
                    previewVisible = false
                    navigation.presentationDismissed()
                }
            ) {
                VStack(spacing: 0) {
                    if fullScreenPreview || previewCollapsed {
                        Button {
                            if fullScreenPreview {
                                previewPresented = false
                            } else {
                                withAnimation(MotionTokens.panel(reduced: reduceMotion)) {
                                    previewDetent = .medium
                                }
                            }
                        } label: {
                            HStack {
                                Text("阅读预览 · \(Int(settings.fontSize))").font(.caption.weight(.medium))
                                Spacer()
                                Text(fullScreenPreview ? "收起" : "展开").font(.caption)
                                Image(systemName: fullScreenPreview ? "chevron.down" : "chevron.up")
                            }
                            .frame(minHeight: LayoutTokens.hit).contentShape(.rect)
                        }
                        .buttonStyle(.plain).padding(.horizontal, LayoutTokens.content)
                        .foregroundStyle(Color(uiColor: previewTheme.secondary))
                        .accessibilityIdentifier("toggleReadingPreview")
                        .accessibilityLabel(fullScreenPreview ? "收起预览" : "展开预览")
                        #if DEBUG
                            .accessibilityValue(
                                launchEnvironment.uiTesting
                                    ? (fullScreenPreview ? "full" : "compact") : "")
                        #endif
                    }
                    // Keep the text view and its position, without letting the
                    // hidden chapter header compress the collapsed button.
                    readingPreview
                        .frame(height: previewCollapsed ? 0 : nil)
                        .opacity(previewCollapsed ? 0 : 1)
                        .accessibilityElement(children: previewCollapsed ? .ignore : .contain)
                        .accessibilityAction(.escape) {
                            if fullScreenPreview {
                                previewPresented = false
                            } else {
                                previewDetent = collapsedDetent
                            }
                        }
                        .accessibilityHidden(previewCollapsed)
                        .allowsHitTesting(!previewCollapsed)
                }
                .clipped()
                .padding(.top, LayoutTokens.control)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height + proxy.safeAreaInsets.bottom
                } action: { height in
                    if previewHeight != height { previewHeight = height }
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .presentationSizing(.page)
                .presentationDetents([collapsedDetent, .medium, .large], selection: $editing.previewDetent)
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.resizes)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationBackground {
                    ReadingPreviewBackdrop(surface: previewTheme).ignoresSafeArea()
                }
                .preferredColorScheme(previewTheme.scheme)
                .readerToolPresentation()
                .interactiveDismissDisabled()
                .onAppear { previewVisible = true }
                .modifier(ReadingNumberAlert(edit: $numberEdit, active: true))
                .sheet(
                    item: editor.paletteBinding(.preview),
                    onDismiss: {
                        if verticalSizeClass != .compact { previewDetent = collapsedDetent }
                        editorClosed()
                    }
                ) { value in
                    paletteEditor(value)
                }
            }
            // The preview sheet owns presentation while it is visible, even at its smallest detent.
            .modifier(ReadingNumberAlert(edit: $numberEdit, active: !previewVisible))
            .onChange(of: themes.snapshot.preferences.readerMode) { _, _ in editedAppearance = nil }
        }
        // Only the modal number field needs to follow the keyboard. Keep the
        // list viewport and the preview's measured clearance unchanged.
        .ignoresSafeArea(.keyboard, edges: tab == .typography ? .bottom : [])
    }
    private var readingPreview: some View {
        ReadingPreviewPane(
            source: preview, settings: settings, surface: previewTheme, position: previewPosition, pageDefaults: pageDefaults
        )
        .onDisappear { previewPosition.capture() }
    }
    private func paletteEditor(_ value: PaletteDraft) -> some View {
        PaletteEditor(draft: value, showsAppPreview: false)
            .readerToolPresentation()
            .themeScope(theme)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color(uiColor: theme.canvas))
    }
}

#if DEBUG
    /// The isolated screenshot route uses the same app preference owner.
    struct PageShotReaderSettings: View {
        @Environment(ReaderSettingsStore.self) private var settings
        @State private var error: String?
        var body: some View {
            Group {
                if settings.value != nil {
                    ReaderSettingsView(settings: settings.binding)
                } else if let error {
                    Text(verbatim: error)
                } else {
                    ProgressView()
                }
            }.task {
                do { try settings.load() } catch { self.error = ReaderMessages.error(error) }
            }
        }
    }
#endif

/// The navigation form and its preview sheet have different local safe areas.
private struct ReadingMarginWindow: UIViewRepresentable {
    @Binding var defaults: ReadingPageMargins
    final class Probe: UIView {
        var publish: ((ReadingPageMargins) -> Void)?
        private var sampledSize = CGSize.zero
        private var stableTop: CGFloat = 0
        private var last: ReadingPageMargins?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window else { return }
            var area = window.safeAreaInsets
            // Like the reading surface, don't adopt a temporarily taller
            // status region as the new baseline for this window size.
            if sampledSize != window.bounds.size {
                sampledSize = window.bounds.size
                stableTop = area.top
            } else {
                stableTop = ReadingPageMargins.stableTop(stableTop, sampling: area.top)
            }
            area.top = stableTop
            let next = ReadingPageMargins(window: window, stableInsets: area)
            guard next != last else { return }
            last = next
            Task { @MainActor [weak self] in
                guard self?.last == next else { return }
                self?.publish?(next)
            }
        }
        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }
    }
    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Probe, context: Context) {
        view.publish = { if defaults != $0 { defaults = $0 } }
    }
}
