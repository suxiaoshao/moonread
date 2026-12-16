import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI

public let typographyControls = readerTypographyControls()

struct ReaderQuickSettings: View {
    @Binding var settings: ReaderSettings
    let showMore: () -> Void
    let paletteChoices: ReaderQuickPaletteChoices
    let keepsProgress: Bool
    let usesTightLayout: Bool
    @Environment(\.theme) private var theme
    @Environment(\.moonreadReduceMotion) private var reduceMotion
    private var selected: ReaderPaletteSource { paletteChoices.selected }
    var body: some View {
        VStack(spacing: LayoutTokens.compact) {
            if usesTightLayout {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: LayoutTokens.content) {
                        fontSize.fixedSize()
                        paletteRow.frame(minWidth: 3 * LayoutTokens.hit)
                        moreSettings("阅读设置").fixedSize()
                    }
                    settingsAndPalette
                }
            } else {
                settingsAndPalette
            }
            if (keepsProgress || usesTightLayout) && settings.mode == .pages {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: LayoutTokens.content) {
                        readingMode.fixedSize(horizontal: reduceMotion, vertical: false)
                        HStack(spacing: LayoutTokens.compact) {
                            if reduceMotion {
                                motionHint
                            } else {
                                Text("翻页效果").font(.subheadline)
                            }
                            pageEffect.fixedSize()
                        }.fixedSize(horizontal: !reduceMotion, vertical: true)
                    }
                    modeRows
                }
            } else {
                modeRows
            }
        }
        .padding(.horizontal, LayoutTokens.page)
        .accessibilityElement(children: .contain).accessibilityIdentifier("readerQuickSettings")
    }

    private var settingsAndPalette: some View {
        VStack(spacing: LayoutTokens.compact) {
            if keepsProgress {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: LayoutTokens.page) {
                        fontSize
                        moreSettings("阅读设置").fixedSize()
                    }
                    settingsRows
                }
            } else {
                settingsRows
            }
            paletteRow
        }
    }

    private var paletteRow: some View {
        HStack(spacing: LayoutTokens.content) {
            Menu {
                Button("跟随应用") { choose(.app) }
                Button("系统配色") { choose(.system) }
            } label: {
                Label("配色", systemImage: "paintpalette").font(.subheadline)
                    .frame(minHeight: LayoutTokens.hit).contentShape(.rect)
            }.accessibilityIdentifier("quickPaletteSource")
            ScrollView(.horizontal) {
                HStack(spacing: LayoutTokens.control) {
                    ForEach(paletteChoices.palettes, id: \.id) { palette in
                        Button {
                            choose(.palette(id: palette.id))
                        } label: {
                            Text(verbatim: "Aa").font(.system(.body, design: .serif))
                                .foregroundStyle(Color(uiColor: UIColor(rgb: palette.colors.ink)))
                                .frame(width: 44, height: 40)
                                .background(Color(uiColor: UIColor(rgb: palette.colors.paper)), in: .rect(cornerRadius: 12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12).strokeBorder(
                                        Color(uiColor: selected == .palette(id: palette.id) ? theme.accent : theme.border),
                                        lineWidth: selected == .palette(id: palette.id) ? 2 : 1)
                                )
                                .frame(minHeight: LayoutTokens.hit)
                        }.buttonStyle(.plain).accessibilityLabel(paletteChoices.title(palette))
                            .accessibilityAddTraits(selected == .palette(id: palette.id) ? .isSelected : [])
                            .accessibilityIdentifier("quickPalette-\(palette.id)")
                    }
                }
            }.scrollIndicators(.hidden)
        }
    }

    private var settingsRows: some View {
        VStack(spacing: LayoutTokens.compact) {
            HStack {
                Text("阅读设置").font(.subheadline.weight(.medium))
                Spacer()
                moreSettings("更多")
            }
            fontSize
        }
    }

    private func moreSettings(_ title: LocalizedStringKey) -> some View {
        Button(action: showMore) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.right").font(.caption)
            }
            .frame(minHeight: LayoutTokens.hit)
        }.font(.subheadline)
            .accessibilityIdentifier("moreReadingSettings")
    }

    private var fontSize: some View {
        Stepper(
            "字号 · \(Int(settings.fontSize))",
            value: Binding(
                get: { settings.fontSize },
                set: {
                    var value = settings
                    value.fontSize = $0
                    settings = value
                }), in: typographyControls.fontSize.range, step: typographyControls.fontSize.step
        ).accessibilityIdentifier("quickFontSize")
    }

    private var modeRows: some View {
        VStack(spacing: LayoutTokens.compact) {
            readingMode
            if settings.mode == .pages {
                LabeledContent("翻页效果") { pageEffect }
                if reduceMotion { motionHint }
            }
        }
    }

    private var readingMode: some View {
        ReadingModePicker(mode: settings.mode) {
            var value = settings
            value.mode = $0
            settings = value
        }
        .equatable().pickerStyle(.segmented).accessibilityIdentifier("quickReadingMode")
    }

    private var pageEffect: some View {
        ReaderPageTurnEffectPicker(selection: $settings.pageTurnEffect)
            .labelsHidden()
            .frame(minHeight: LayoutTokens.hit)
            .accessibilityIdentifier("quickPageTurnEffect")
    }

    private var motionHint: some View {
        Text("减弱动态效果已开启，暂时使用「无」。")
            .font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func choose(_ source: ReaderPaletteSource) { paletteChoices.choose(source) }
}

public extension ReaderNumberControl {
    var range: ClosedRange<Double> { minimum...maximum }
}
