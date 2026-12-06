import AVFoundation
import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI
import UIKit

struct ReaderListeningContent: View {
    let session: ListeningSession
    var showsHeader = true
    var navigatesToVoices = false
    var retainsStartControls = false
    @State private var rateDraft: Double?
    let canStart: Bool
    let openVoices: () -> Void
    let close: () -> Void
    let start: () -> Void
    let pause: () -> Void
    let stop: () -> Void
    let updateRate: (Float) -> Void
    let updateTimer: (Int) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsHeader {
                HStack {
                    Text("听书").font(.headline)
                    Spacer()
                    SystemToolbarButton("关闭", role: .close, action: close).labelStyle(.iconOnly)
                        .accessibilityIdentifier("closeListening")
                }
            }
            if session.active && !retainsStartControls {
                Text(session.title).font(.headline).lineLimit(2)
                if !session.chapter.isEmpty {
                    Text(session.chapter).font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary)).lineLimit(2)
                }
            }
            Button(action: openVoices) { voiceLabel }
                .buttonStyle(.plain).accessibilityIdentifier("listeningVoices")
            VStack(alignment: .leading) {
                Text("语速").font(.subheadline)
                Slider(
                    value: Binding(get: { rateDraft ?? Double(session.rate) }, set: { rateDraft = $0 }),
                    in: Double(AVSpeechUtteranceMinimumSpeechRate)...Double(AVSpeechUtteranceMaximumSpeechRate),
                    label: { Text("语速") }, minimumValueLabel: { Text("慢") }, maximumValueLabel: { Text("快") },
                    onEditingChanged: { editing in
                        if !editing, let rateDraft {
                            updateRate(Float(rateDraft))
                            self.rateDraft = nil
                        }
                    }
                )
                .tint(Color(uiColor: theme.accent))
                .accessibilityIdentifier("listeningRate")
            }
            HStack {
                Text("定时")
                Spacer()
                Menu {
                    ForEach(ListeningSession.timerOptions, id: \.self) { minutes in
                        Button {
                            updateTimer(minutes)
                        } label: {
                            if minutes == session.timerMinutes {
                                Label(timerLabel(minutes), systemImage: "checkmark")
                            } else {
                                Text(timerLabel(minutes))
                            }
                        }
                    }
                } label: {
                    Text(timerLabel(session.timerMinutes))
                }
                .accessibilityIdentifier("listeningTimer")
            }
            if let notice = session.notice { Text(notice).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary)) }
            if session.phase == .preparing && !retainsStartControls { ProgressView("正在准备听书") }
            if session.phase == .idle || retainsStartControls {
                Text("从当前段开始，听书与阅读共用进度").font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                playButton(title: "开始").disabled(!canStart)
            } else {
                let layout =
                    dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Button(action: stop) { Text("结束").frame(maxWidth: .infinity) }
                        .buttonStyle(ThemedSecondaryButtonStyle()).controlSize(.large).accessibilityIdentifier("endListening")
                    if session.running {
                        Button(action: pause) { Text("暂停").frame(maxWidth: .infinity) }
                            .buttonStyle(ThemedProminentButtonStyle()).controlSize(.large).accessibilityIdentifier("pauseListening")
                    } else {
                        playButton(title: "继续").disabled(!canStart)
                    }
                }
            }
        }.padding(.horizontal, 24).padding(.vertical, 16)
            .accessibilityElement(children: .contain).accessibilityIdentifier("listeningPanel")
    }
    private var voiceLabel: some View {
        HStack {
            Text("声音")
            Spacer()
            Text(session.voice?.name ?? String(localized: "选择声音")).foregroundStyle(Color(uiColor: theme.secondary)).lineLimit(1)
            if !navigatesToVoices { Image(systemName: "chevron.right").font(.caption) }
        }.contentShape(.rect)
    }
    private func playButton(title: LocalizedStringKey) -> some View {
        Button(action: start) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(ThemedProminentButtonStyle()).controlSize(.large).accessibilityIdentifier("startListening")
    }
    private func timerLabel(_ minutes: Int) -> String {
        minutes == 0 ? String(localized: "不定时") : String(localized: "\(minutes) 分钟后结束")
    }
}

struct ReaderListeningDetails: View {
    let player: ListeningSession
    let controls: ReaderListeningContent
    let voices: Bool
    let readyForInput: Bool
    let theme: ThemeSurface
    let close: () -> Void
    let goBackFromVoices: () -> Void
    let choose: (AVSpeechSynthesisVoice) -> Void
    let preview: (AVSpeechSynthesisVoice) -> Void
    let measure: (CGFloat) -> Void
    let voicePageVisible: (Bool) -> Void
    @State private var contentHeight: CGFloat = 0
    @State private var navigationHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                controls
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        contentHeight = $0
                    }
                    .accessibilityHidden(!readyForInput)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGFloat.self) {
                $0.safeAreaInsets.top
            } action: { inset in
                if inset > 0 { navigationHeight = inset }
            }
            .navigationTitle("听书")
            .navigationBarTitleDisplayMode(.inline)
            .background(ListeningNavigationVisibility(changed: voicePageVisible))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SystemToolbarButton("关闭", role: .close, action: close)
                        .labelStyle(.iconOnly).tint(Color(uiColor: theme.ink))
                        .accessibilityIdentifier("closeListeningDetails")
                        .accessibilityHidden(!readyForInput)
                }
            }
            .navigationDestination(
                isPresented: Binding(
                    get: { voices },
                    set: { showing in
                        if !showing && readyForInput { goBackFromVoices() }
                    })
            ) {
                ListeningVoicesView(session: player, choose: choose, preview: preview)
                    .accessibilityHidden(!readyForInput)
            }
        }
        .themeScope(theme)
        .onChange(of: contentHeight + navigationHeight, initial: true) { _, _ in
            if contentHeight > 0 { measure(max(44, navigationHeight) + contentHeight) }
        }
    }
}

/// SwiftUI can remove a destination's content while its native navigation
/// animation is still drawing. The navigation controller owns the handoff.
private struct ListeningNavigationVisibility: UIViewControllerRepresentable {
    let changed: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.changed = changed
        controller.attach()
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.detach() }

    final class Controller: UIViewController, UINavigationControllerDelegate {
        var changed: (Bool) -> Void = { _ in }
        private weak var navigation: UINavigationController?
        private weak var root: UIViewController?
        private weak var forwardedDelegate: (any UINavigationControllerDelegate)?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attach()
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            attach()
        }

        func attach() {
            guard let navigationController, let root = navigationController.viewControllers.first else { return }
            if navigation !== navigationController {
                detach()
                navigation = navigationController
            }
            self.root = root
            if navigationController.delegate !== self {
                forwardedDelegate = navigationController.delegate
                navigationController.delegate = self
            }
        }

        func detach() {
            if let navigation, navigation.delegate === self { navigation.delegate = forwardedDelegate }
            navigation = nil
            forwardedDelegate = nil
        }

        func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool)
        {
            forwardedDelegate?.navigationController?(navigationController, willShow: viewController, animated: animated)
            if viewController !== root { Task { @MainActor in changed(true) } }
        }

        func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool)
        {
            forwardedDelegate?.navigationController?(navigationController, didShow: viewController, animated: animated)
            let showingVoices = viewController !== root
            Task { @MainActor in changed(showingVoices) }
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (forwardedDelegate?.responds(to: selector) ?? false)
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            forwardedDelegate?.responds(to: selector) == true ? forwardedDelegate : super.forwardingTarget(for: selector)
        }
    }
}

struct ListeningVoicesView: View {
    let session: ListeningSession
    let choose: (AVSpeechSynthesisVoice) -> Void
    let preview: (AVSpeechSynthesisVoice) -> Void
    @State private var search = ""
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @Environment(\.theme) private var theme
    private var filtered: [AVSpeechSynthesisVoice] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return voices }
        let languages = Set(voices.map(\.language)).filter { Self.matches(query, name: "", language: $0) }
        return voices.filter { $0.name.localizedStandardContains(query) || languages.contains($0.language) }
    }
    static func matches(_ search: String, name: String, language: String, locale: Locale = .current) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        if name.localizedStandardContains(query) || language.localizedStandardContains(query) { return true }
        let voiceLocale = Locale(identifier: language)
        // Use system language/region names, including the UI language and the
        // App's supported languages. A Chinese UI can still find “English”.
        return [locale, Locale(identifier: "zh-Hans"), Locale(identifier: "zh-Hant"), Locale(identifier: "en")].contains { display in
            [
                display.localizedString(forIdentifier: language),
                voiceLocale.language.languageCode.flatMap { display.localizedString(forLanguageCode: $0.identifier) },
                voiceLocale.region.flatMap { display.localizedString(forRegionCode: $0.identifier) },
            ]
            .compactMap { $0 }.contains { $0.localizedStandardContains(query) }
        }
    }
    private var languages: [String] { Set(filtered.map(\.language)).sorted() }
    var body: some View {
        List {
            ForEach(languages, id: \.self) { language in
                Section(Locale.current.localizedString(forIdentifier: language) ?? language) {
                    ForEach(filtered.filter { $0.language == language }, id: \.identifier) { voice in
                        HStack {
                            Button {
                                choose(voice)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(voice.name).foregroundStyle(Color(uiColor: theme.ink))
                                        Text(quality(voice)).font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                                    }
                                    Spacer()
                                    if session.voiceID == voice.identifier {
                                        Image(systemName: "checkmark").foregroundStyle(Color(uiColor: theme.accent))
                                    }
                                }.contentShape(.rect)
                            }.buttonStyle(.plain)
                            Button {
                                preview(voice)
                            } label: {
                                Image(systemName: "play.circle")
                            }
                            .buttonStyle(.borderless).accessibilityLabel("试听 \(voice.name)")
                        }.listRowBackground(Color(uiColor: theme.surface)).listRowSeparatorTint(Color(uiColor: theme.separator))
                    }
                }
            }
            Section {
            } footer: {
                Text("在系统设置的“辅助功能 → 朗读内容 → 声音”中管理声音。此处只列出系统可用声音，不会自动下载。")
                    .foregroundStyle(Color(uiColor: theme.secondary))
            }
        }
        .overlay {
            if voices.isEmpty {
                ContentUnavailableView("没有可用的系统声音", systemImage: "speaker.slash")
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, prompt: Text("搜索声音"))
        .navigationTitle("声音").navigationBarTitleDisplayMode(.inline).themedPage()
        .onAppear { voices = ListeningSession.voices }
    }
    private func quality(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: String(localized: "优质")
        case .enhanced: String(localized: "增强")
        default: String(localized: "标准")
        }
    }
}

struct ReaderListeningCompactState {
    let preparing: Bool
    let running: Bool
    let chapter: String
    let notice: String?
    let canSkipBackward: Bool
    let canSkipForward: Bool
    let detached: Bool

    @MainActor init(_ session: ListeningSession) {
        preparing = session.phase == .preparing
        running = session.running
        chapter = session.chapter
        notice = session.notice
        canSkipBackward = session.canSkip(.backward)
        canSkipForward = session.canSkip(.forward)
        detached = session.following == .detached
    }
}

struct ReaderListeningCompact<PositionActions: View>: View {
    let session: ListeningSession
    let frozen: ReaderListeningCompactState?
    let expand: () -> Void
    let resume: () -> Void
    let pause: () -> Void
    let stop: () -> Void
    let skip: (ReadingDirection) -> Void
    @ViewBuilder let positionActions: () -> PositionActions
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var statusWidth = 110.0
    // The floating compact sheet can scale its content below its layout size.
    @ScaledMetric(relativeTo: .body) private var controlSize = LayoutTokens.hit + LayoutTokens.compact
    @State private var stacksControls = false
    var body: some View {
        let playback = frozen ?? ReaderListeningCompactState(session)
        VStack(alignment: .leading, spacing: LayoutTokens.compact) {
            controls(playback)
            positionActions()
            if let notice = playback.notice { Text(notice).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary)) }
        }
        .padding(.horizontal, LayoutTokens.content).padding(.vertical, LayoutTokens.compact)
        .accessibilityElement(children: .contain).accessibilityIdentifier("listeningCompact")
    }
    private func controls(_ playback: ReaderListeningCompactState) -> some View {
        let stacked = stacksControls || dynamicTypeSize.isAccessibilitySize
        let minimumWidth = statusWidth + 4 * controlSize
        return Group {
            if stacked {
                VStack(spacing: LayoutTokens.compact) {
                    HStack(spacing: 0) {
                        status(playback)
                        stopButton
                    }
                    playbackControls(playback)
                }
            } else {
                HStack(spacing: 0) {
                    status(playback)
                    playbackControls(playback)
                    stopButton
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < minimumWidth
        } action: {
            stacksControls = $0
        }
        .foregroundStyle(Color(uiColor: theme.ink))
        .accessibilityElement(children: .contain)
    }

    private func status(_ playback: ReaderListeningCompactState) -> some View {
        let state: LocalizedStringKey = playback.preparing ? "正在准备听书" : playback.running ? "正在朗读" : "已暂停"
        let hasChapter = !playback.chapter.isEmpty
        let stateLabel = HStack(spacing: 4) {
            if playback.preparing { ProgressView().controlSize(.mini).accessibilityHidden(true) }
            Text(state)
        }
        return Button(action: expand) {
            VStack(alignment: .leading, spacing: 3) {
                if hasChapter {
                    Text(verbatim: playback.chapter)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    stateLabel.font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                } else {
                    stateLabel.font(.subheadline.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, minHeight: controlSize, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasChapter ? Text(verbatim: playback.chapter) : Text(state))
        .accessibilityValue(hasChapter ? Text(state) : Text(verbatim: ""))
        .accessibilityHint("展开听书控制")
        .accessibilitySortPriority(2)
    }

    private func playbackControls(_ playback: ReaderListeningCompactState) -> some View {
        HStack(spacing: 0) {
            skipButton("上一句", symbol: "backward.end.fill", direction: .backward, enabled: playback.canSkipBackward)
            Button {
                if playback.running { pause() } else { resume() }
            } label: {
                controlLabel(playback.running ? "暂停" : "继续", symbol: playback.running ? "pause.fill" : "play.fill", font: .title2)
            }.accessibilityIdentifier("compactListeningPlayback")
            skipButton("下一句", symbol: "forward.end.fill", direction: .forward, enabled: playback.canSkipForward)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(1)
    }

    private var stopButton: some View {
        Group {
            if #available(iOS 26.0, *) {
                Button(role: .close, action: stop) {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                .frame(width: controlSize, height: controlSize)
            } else {
                Button(action: stop) {
                    controlLabel("结束听书", symbol: "xmark.circle.fill", font: .title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color(uiColor: theme.secondary))
                }.buttonStyle(.plain)
            }
        }
        .tint(Color(uiColor: theme.ink))
        .padding(.trailing, -11)
        .accessibilityLabel("结束听书")
        .accessibilityIdentifier("stopListening")
    }

    private func controlLabel(_ title: LocalizedStringKey, symbol: String, font: Font) -> some View {
        Label(title, systemImage: symbol).labelStyle(.iconOnly).font(font)
            .frame(width: controlSize, height: controlSize).contentShape(.rect)
    }

    private func skipButton(_ title: LocalizedStringKey, symbol: String, direction: ReadingDirection, enabled: Bool) -> some View {
        Button {
            skip(direction)
        } label: {
            controlLabel(title, symbol: symbol, font: .body)
        }
        .disabled(!enabled)
        .accessibilityIdentifier(direction == .backward ? "listeningPreviousSentence" : "listeningNextSentence")
    }
}
