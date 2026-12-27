import MoonreadDesign
import SwiftUI

/// The host translates gestures only. The generated reducer owns the question order, grading and undo.
struct AIWidgetFlashcard: View {
    let node: AIWidgetNode
    let session: AIInteractiveSession
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var back: Bool { node.initial == 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(node.label).font(.headline)
            Button {
                session.press(node.key, "flip")
            } label: {
                ZStack {
                    face(node.string("front"), backFace: false)
                    face(node.string("back"), backFace: true)
                }
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : MotionTokens.panel(reduced: false), value: back)
                // A new question must not animate from the previous question's answer.
                .id(node.string("front"))
            }
            .buttonStyle(FlipStyle { session.press(node.key, $0) })
            .accessibilityLabel(back ? Text("答案") : Text("问题"))
            .accessibilityValue(Text(back ? node.string("back") : node.string("front")))
            .accessibilityHint("轻点翻面")
            FlowLayout {
                Button("再练", systemImage: "arrow.left") { session.press(node.key, "miss") }
                Button("掌握", systemImage: "arrow.right") { session.press(node.key, "known") }
            }.controlSize(.large).buttonStyle(.bordered)
        }
    }

    // One touch is either a grade or a flip. A vertical drag belongs to the conversation.
    private struct FlipStyle: PrimitiveButtonStyle {
        let grade: (String) -> Void

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24).exclusively(before: TapGesture())
                        .onEnded { action in
                            switch action {
                            case .first(let drag):
                                let delta = drag.translation
                                guard abs(delta.width) > 54, abs(delta.width) > 1.6 * abs(delta.height) else { return }
                                grade(delta.width < 0 ? "miss" : "known")
                            case .second: configuration.trigger()
                            }
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { configuration.trigger() }
        }
    }

    private func face(_ text: String, backFace: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(backFace ? "答案" : "问题").font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
            Text(text).font(.headline).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Label("轻点翻面", systemImage: "arrow.triangle.2.circlepath").font(.footnote).foregroundStyle(Color(uiColor: theme.accent))
        }
        .frame(maxWidth: .infinity, minHeight: 115, maxHeight: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: theme.input), in: RoundedRectangle(cornerRadius: 16))
        .modifier(FaceRotation(angle: (back ? 180 : 0) - (backFace ? 180 : 0)))
    }

    private nonisolated struct FaceRotation: ViewModifier, Animatable {
        var angle: Double
        var animatableData: Double {
            get { angle }
            set { angle = newValue }
        }
        func body(content: Content) -> some View {
            content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                .opacity(abs(angle) <= 90 ? 1 : 0)
        }
    }
}
