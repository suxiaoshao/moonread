import MoonreadDesign
import AVFoundation
import SwiftUI

struct ReaderListeningContent: View {
    let session: ListeningSession
    var showsHeader = true
    var navigatesToVoices = false
    @State private var rateDraft: Double?
    let canStart: Bool
    let openVoices: () -> Void
    let close: () -> Void
    let start: () -> Void
    let pause: () -> Void
    let stop: () -> Void
    let updateRate: (Float) -> Void
    let updateTimer: (Int) -> Void
    let updateSwipeEnabled: (Bool) -> Void
    let updateSwipeSensitivity: (ListeningSwipeSensitivity) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsHeader { HStack {
                Text("听书").font(.headline)
                Spacer()
                SystemToolbarButton("关闭", role: .close, action: close).labelStyle(.iconOnly)
                    .accessibilityIdentifier("closeListening")
            } }
            if session.active {
                Text(session.title).font(.headline).lineLimit(2)
                if !session.chapter.isEmpty { Text(session.chapter).font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary)).lineLimit(2) }
            }
            Button(action: openVoices) { voiceLabel }
                .buttonStyle(.plain).accessibilityIdentifier("listeningVoices")
            VStack(alignment: .leading) {
                Text("语速").font(.subheadline)
                Slider(value: Binding(get: { rateDraft ?? Double(session.rate) }, set: { rateDraft = $0 }),
                    in: Double(AVSpeechUtteranceMinimumSpeechRate)...Double(AVSpeechUtteranceMaximumSpeechRate),
                    label: { Text("语速") }, minimumValueLabel: { Text("慢") }, maximumValueLabel: { Text("快") },
                    onEditingChanged: { editing in
                        if !editing, let rateDraft { updateRate(Float(rateDraft)); self.rateDraft = nil }
                    })
                .accessibilityIdentifier("listeningRate")
            }
            HStack {
                Text("定时")
                Spacer()
                Menu {
                    ForEach([0, 15, 30, 60], id: \.self) { minutes in
                        Button { updateTimer(minutes) } label: {
                            if minutes == session.timerMinutes { Label(timerLabel(minutes), systemImage: "checkmark") }
                            else { Text(timerLabel(minutes)) }
                        }
                    }
                } label: { Text(timerLabel(session.timerMinutes)) }
                .accessibilityIdentifier("listeningTimer")
            }
            Toggle("滑动切句", isOn: Binding(get: { session.swipeEnabled }, set: updateSwipeEnabled))
                .accessibilityIdentifier("listeningSwipeEnabled")
            if session.swipeEnabled {
                HStack {
                    Text("灵敏度切换")
                    Spacer()
                    Menu {
                        ForEach([ListeningSwipeSensitivity.gentle, .standard, .sensitive], id: \.self) { sensitivity in
                            Button { updateSwipeSensitivity(sensitivity) } label: {
                                if sensitivity == session.swipeSensitivity {
                                    Label(sensitivityLabel(sensitivity), systemImage: "checkmark")
                                } else { Text(sensitivityLabel(sensitivity)) }
                            }
                        }
                    } label: { Text(sensitivityLabel(session.swipeSensitivity)) }
                    .accessibilityLabel("灵敏度切换")
                    .accessibilityValue(sensitivityLabel(session.swipeSensitivity))
                    .accessibilityIdentifier("listeningSwipeSensitivity")
                }
            }
            if let notice = session.notice { Text(notice).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary)) }
            if session.phase == .preparing { ProgressView("正在准备听书") }
            if session.phase == .idle {
                Text("从当前段开始，听看共用阅读位置").font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                playButton(title: "开始").disabled(!canStart)
            } else {
                let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Button(action: stop) { Text("结束").frame(maxWidth: .infinity) }
                        .buttonStyle(ThemedSecondaryButtonStyle()).controlSize(.large).accessibilityIdentifier("endListening")
                    if session.running {
                        Button(action: pause) { Text("暂停").frame(maxWidth: .infinity) }
                            .buttonStyle(ThemedProminentButtonStyle()).controlSize(.large).accessibilityIdentifier("pauseListening")
                    } else { playButton(title: "继续").disabled(!canStart) }
                }
            }
        }.padding(.horizontal, 24).padding(.vertical, 16)
            .accessibilityElement(children: .contain).accessibilityIdentifier("listeningPanel")
    }
    private var voiceLabel: some View {
        HStack {
            Text("声音"); Spacer()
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
    private func sensitivityLabel(_ sensitivity: ListeningSwipeSensitivity) -> String {
        switch sensitivity {
        case .gentle: String(localized: "轻缓")
        case .standard: String(localized: "标准")
        case .sensitive: String(localized: "灵敏")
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
            [display.localizedString(forIdentifier: language),
             voiceLocale.language.languageCode.flatMap { display.localizedString(forLanguageCode: $0.identifier) },
             voiceLocale.region.flatMap { display.localizedString(forRegionCode: $0.identifier) }]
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
                            Button { choose(voice) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(voice.name).foregroundStyle(Color(uiColor: theme.ink))
                                        Text(quality(voice)).font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                                    }
                                    Spacer()
                                    if session.voiceID == voice.identifier { Image(systemName: "checkmark").foregroundStyle(Color(uiColor: theme.accent)) }
                                }.contentShape(.rect)
                            }.buttonStyle(.plain)
                            Button { preview(voice) } label: { Image(systemName: "play.circle") }
                                .buttonStyle(.borderless).accessibilityLabel("试听 \(voice.name)")
                        }.listRowBackground(Color(uiColor: theme.surface)).listRowSeparatorTint(Color(uiColor: theme.separator))
                    }
                }
            }
            Section { } footer: {
                Text("在系统设置的“辅助功能 → 朗读内容 → 声音”中管理声音。此处只列出系统可用声音，不会自动下载。")
                    .foregroundStyle(Color(uiColor: theme.secondary))
            }
        }
        .overlay {
            if voices.isEmpty { ContentUnavailableView("没有可用的系统声音", systemImage: "speaker.slash") }
            else if filtered.isEmpty { ContentUnavailableView.search(text: search) }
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

struct ReaderListeningCompact<PositionActions: View>: View {
    let session: ListeningSession
    let expand: () -> Void
    let resume: () -> Void
    let pause: () -> Void
    let stop: () -> Void
    @ViewBuilder let positionActions: () -> PositionActions
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: LayoutTokens.compact) {
            controls
            positionActions()
            if let notice = session.notice { Text(notice).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary)) }
        }
        .padding(.horizontal, LayoutTokens.content).padding(.vertical, LayoutTokens.compact)
        .accessibilityElement(children: .contain).accessibilityIdentifier("listeningCompact")
    }
    private var controls: some View {
        HStack(spacing: LayoutTokens.control) {
            Button(action: expand) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.phase == .preparing ? "正在准备听书" : session.running ? "正在朗读" : "已暂停").font(.subheadline.weight(.semibold))
                    if !session.chapter.isEmpty { Text(session.chapter).font(.caption).foregroundStyle(Color(uiColor: theme.secondary)).lineLimit(1) }
                }.frame(maxWidth: .infinity, minHeight: LayoutTokens.hit, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("展开听书控制")
            if session.phase == .preparing { ProgressView() }
            Button { if session.running { pause() } else { resume() } } label: {
                Image(systemName: session.running ? "pause.fill" : "play.fill").frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit)
            }.accessibilityLabel(session.running ? "暂停" : "继续").accessibilityIdentifier("compactListeningPlayback")
            SystemToolbarButton("结束听书", role: .close, action: stop)
                .labelStyle(.iconOnly).frame(width: LayoutTokens.hit, height: LayoutTokens.hit)
                .tint(Color(uiColor: theme.ink)).accessibilityIdentifier("stopListening")
        }.foregroundStyle(Color(uiColor: theme.ink))
    }
}
