import SwiftUI

/// The moon expresses task state, never a tool, expression or prop.
public enum MoonPose: Equatable, CaseIterable {
    case idle, answering, needsYou, done, doneReview, failed

    public var completed: Bool { self == .done || self == .doneReview }

}

/// Fixed brand geometry on a 100-unit canvas, with a 72-unit navy disc.
/// The gold moon is the icon's outer circle minus a 0.84r inner circle,
/// offset in the (0.8, -0.6) direction. Only the offset changes with phase.
struct MoonArtwork {
    struct Palette {
        let disc = Color(red: 31 / 255, green: 44 / 255, blue: 92 / 255)
        let gold = Color(red: 247 / 255, green: 199 / 255, blue: 95 / 255)
        let dimDisc = Color(red: 20 / 255, green: 29 / 255, blue: 60 / 255)
        let dimGold = Color(red: 136 / 255, green: 109 / 255, blue: 52 / 255)
        let isDark: Bool
        let accent: Color
        let failure: Color
        let onFailure: Color
        init(_ theme: ThemeSurface) {
            isDark = theme.scheme == .dark
            accent = Color(uiColor: theme.accent)
            failure = Color(uiColor: theme.destructive)
            onFailure = Color(uiColor: theme.onDestructive)
        }
    }
    static let disc = CGRect(x: 14, y: 14, width: 72, height: 72)
    let pose: MoonPose
    let palette: Palette
    /// nil is the complete still state, including with Reduce Motion.
    let time: Double?
    var backing: Color? = nil
    var shadow: Color = .clear

    var phase: CGFloat {
        guard pose.completed else { return 0.5 }
        guard let time else { return 1.35 }
        let p = min(1, max(0, time / 0.4))
        return 0.5 + 0.85 * p * p * (3 - 2 * p)
    }
    var haloOpacity: Double {
        if pose == .answering {
            guard let time else { return 0.16 }
            return 0.16 - 0.06 * cos(time * 2 * .pi / 3)
        }
        if pose.completed, let time, time < 0.9 {
            let p = max(0, time / 0.9)
            return 0.22 * sin(p * .pi)
        }
        return 0
    }
    // The reader button uses a 56pt outline. Scale it into the shared artwork coordinates.
    private static let bubble: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 6.5, y: 23))
        path.addQuadCurve(to: CGPoint(x: 22, y: 8), control: CGPoint(x: 6.5, y: 8))
        path.addLine(to: CGPoint(x: 34, y: 8))
        path.addQuadCurve(to: CGPoint(x: 49.5, y: 23), control: CGPoint(x: 49.5, y: 8))
        path.addLine(to: CGPoint(x: 49.5, y: 28))
        path.addQuadCurve(to: CGPoint(x: 34, y: 42.5), control: CGPoint(x: 49.5, y: 42.5))
        path.addLine(to: CGPoint(x: 27, y: 42.5))
        path.addQuadCurve(to: CGPoint(x: 12.5, y: 49.5), control: CGPoint(x: 22, y: 47.5))
        path.addQuadCurve(to: CGPoint(x: 15.5, y: 41.4), control: CGPoint(x: 15.2, y: 45.5))
        path.addQuadCurve(to: CGPoint(x: 6.5, y: 28), control: CGPoint(x: 6.5, y: 38.9))
        path.closeSubpath()
        return path
    }()

    func draw(in context: GraphicsContext, unit: CGFloat, origin: CGPoint, style: AIMoonMark.Style = .disc) {
        var c = context
        c.translateBy(x: origin.x, y: origin.y)
        c.scaleBy(x: unit, y: unit)
        if haloOpacity > 0 {
            c.stroke(
                Path(ellipseIn: Self.disc.insetBy(dx: -7, dy: -7)),
                with: .color(palette.gold.opacity(haloOpacity)), lineWidth: 8)
        }
        let dimmed = pose == .failed
        let fill = dimmed ? palette.dimDisc : palette.disc
        switch style {
        case .disc:
            if let backing {
                var rim = c
                rim.addFilter(.shadow(color: shadow, radius: 4, y: 1))
                rim.fill(Path(ellipseIn: Self.disc.insetBy(dx: -3.5, dy: -3.5)), with: .color(backing))
            }
            c.fill(Path(ellipseIn: Self.disc), with: .color(fill))
            c.fill(crescent(center: CGPoint(x: 50, y: 50), radius: 26), with: .color(dimmed ? palette.dimGold : palette.gold))
        case .conversation:
            drawConversation(in: context, scale: unit * Self.disc.width / 40, fill: fill)
        }
        if pose == .needsYou || pose == .doneReview || dimmed {
            let badge = Path(ellipseIn: CGRect(x: 68, y: 16, width: 18, height: 18))
            if let backing { c.stroke(badge, with: .color(backing), lineWidth: 4) }
            c.fill(badge, with: .color(dimmed ? palette.failure : pose == .needsYou ? palette.accent : palette.gold))
            if dimmed {
                var mark = Path()
                mark.move(to: CGPoint(x: 77, y: 20))
                mark.addLine(to: CGPoint(x: 77, y: 26))
                c.stroke(mark, with: .color(palette.onFailure), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                c.fill(Path(ellipseIn: CGRect(x: 76, y: 29, width: 2, height: 2)), with: .color(palette.onFailure))
            }
        }
    }

    private func crescent(center: CGPoint, radius: CGFloat) -> Path {
        let inner = radius * 0.84
        return Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            .subtracting(
                Path(
                    ellipseIn: CGRect(
                        x: center.x + 0.8 * phase * radius - inner,
                        y: center.y - 0.6 * phase * radius - inner,
                        width: inner * 2, height: inner * 2)))
    }

    private func drawConversation(in context: GraphicsContext, scale: CGFloat, fill: Color) {
        var c = context
        c.scaleBy(x: scale, y: scale)
        if let backing {
            var rim = c
            rim.addFilter(.shadow(color: shadow, radius: 2, y: 0.5))
            let border = palette.isDark ? Color(red: 217 / 255, green: 198 / 255, blue: 161 / 255) : backing
            rim.stroke(Self.bubble, with: .color(border), style: StrokeStyle(lineWidth: 3.5, lineJoin: .round))
        }
        c.fill(Self.bubble, with: .color(fill))
        let gold = pose == .answering ? Color(red: 1, green: 225 / 255, blue: 152 / 255) : palette.gold
        c.fill(crescent(center: CGPoint(x: 18.2, y: 25.2), radius: 9.15), with: .color(pose == .failed ? palette.dimGold : gold))
        var lines = Path()
        lines.move(to: CGPoint(x: 30.5, y: 22))
        lines.addLine(to: CGPoint(x: 40.5, y: 22))
        lines.move(to: CGPoint(x: 30.5, y: 29))
        lines.addLine(to: CGPoint(x: 37, y: 29))
        let ink =
            pose == .failed ? Color(red: 188 / 255, green: 175 / 255, blue: 148 / 255) : Color(red: 1, green: 240 / 255, blue: 204 / 255)
        c.stroke(lines, with: .color(ink), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
    }
}

/// 40pt disc, 56pt tappable canvas. Fixed brand colours; page colour is only
/// used for the clearance around the floating assistant.
public struct MoonCharacter: View {
    let pose: MoonPose
    var discSize: CGFloat = 40
    var time: Double? = nil
    var floating = false
    let style: AIMoonMark.Style
    @Environment(\.theme) private var theme
    public static func frame(disc: CGFloat) -> CGFloat { disc * 1.4 }
    public init(pose: MoonPose, discSize: CGFloat = 40, time: Double? = nil, floating: Bool = false, style: AIMoonMark.Style = .disc) {
        self.style = style
        self.pose = pose
        self.discSize = discSize
        self.time = time
        self.floating = floating
    }

    public var body: some View {
        Canvas { context, _ in
            MoonArtwork(
                pose: pose, palette: .init(theme), time: time,
                backing: floating ? Color(uiColor: theme.paper) : nil,
                shadow: .black.opacity(theme.scheme == .dark ? 0.3 : 0.12)
            )
            .draw(
                in: context, unit: discSize / 72,
                origin: CGPoint(
                    x: (Self.frame(disc: discSize) - discSize * 100 / 72) / 2,
                    y: (Self.frame(disc: discSize) - discSize * 100 / 72) / 2), style: style)
        }
        .frame(width: Self.frame(disc: discSize), height: Self.frame(disc: discSize))
        .accessibilityHidden(true)
    }
}
