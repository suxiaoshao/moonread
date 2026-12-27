import MoonreadDesign
import SwiftUI

/// Brief reading-time notices for one book opening. Notices come only from
/// transitions observed here, so reopening a book or refreshing state never
/// replays an old outcome; acknowledging an outcome never rewrites the task.
struct AIMoonPresence: Equatable {
    enum Notice: Equatable {
        case working, needsYou, outcome(MoonPose)
        var duration: Duration {
            switch self {
            case .working: .milliseconds(2500)
            case .needsYou: .seconds(6)
            case .outcome(.doneReview): .seconds(4)
            case .outcome(.failed): .seconds(5)
            case .outcome: .seconds(2)
            }
        }
    }
    struct Shown: Equatable {
        let id = UUID()
        let notice: Notice
    }

    private(set) var conversationID: String?
    private(set) var running = false
    private(set) var status = AIMoonSnapshot.Status.idle
    private(set) var queued: Notice?
    private(set) var shown: Shown?
    /// An outcome the person has not seen in the conversation yet, kept for the
    /// moment they open the reading controls.
    private(set) var unseen: MoonPose?

    /// `review` is only evaluated when a completion is observed.
    mutating func observe(_ snapshot: AIMoonSnapshot?, chatOpen: Bool, review: () -> Bool) {
        guard let snapshot else {
            self = .init()
            return
        }
        guard snapshot.conversationID == conversationID else {
            // A newly selected conversation is a baseline, never an event.
            self = .init()
            conversationID = snapshot.conversationID
            running = snapshot.running
            status = snapshot.status
            return
        }
        defer {
            running = snapshot.running
            status = snapshot.status
        }
        if snapshot.running && !running { unseen = nil }
        guard !chatOpen else { return }
        if snapshot.running, [.waitingConfirmation, .waitingDataSharing].contains(snapshot.status), status != snapshot.status {
            queued = .needsYou
        }
        guard running, !snapshot.running else { return }
        switch snapshot.status {
        case .completed:
            let pose: MoonPose = review() ? .doneReview : .done
            queued = .outcome(pose)
            unseen = pose == .doneReview ? pose : nil
        case .failed:
            queued = .outcome(.failed)
            unseen = .failed
        default:
            // Stopped by the person: nothing to announce.
            queued = nil
            shown = nil
        }
    }
    mutating func chatOpened() {
        queued = nil
        shown = nil
        unseen = nil
    }
    mutating func chatClosed() {
        guard running else { return }
        queued = [.waitingConfirmation, .waitingDataSharing].contains(status) ? .needsYou : .working
    }
    /// Shows the queued notice; call only when the page can take one.
    mutating func reveal() -> Shown? {
        guard let queued else { return nil }
        self.queued = nil
        shown = Shown(notice: queued)
        return shown
    }
    /// A panel, search or the background hides the Moon and ends its notice.
    mutating func conceal() { shown = nil }
    mutating func expire(_ id: UUID) { if shown?.id == id { shown = nil } }

    func pose(live: MoonPose) -> MoonPose {
        if running { return live }
        if case .outcome(let pose) = shown?.notice { return pose }
        return unseen ?? .idle
    }
}

extension MoonPose {
    public var outcomeLabel: String {
        switch self {
        case .done: String(localized: "已完成")
        case .doneReview: String(localized: "已完成，有建议待查看")
        case .failed: String(localized: "未完成")
        default: ""
        }
    }
}

struct AIReadingMoon: View {
    let pose: MoonPose
    let label: String
    let visible: Bool
    let reservedBottom: CGFloat
    @Binding var position: CGPoint?
    let action: () -> Void
    @Environment(\.moonreadReduceMotion) private var appReduceMotion
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @GestureState private var drag: CGSize = .zero
    private var reduced: Bool { appReduceMotion || systemReduceMotion }

    var body: some View {
        GeometryReader { geometry in
            let initial = CGPoint(x: geometry.size.width - 44, y: geometry.size.height - reservedBottom - 60)
            let placement = MoonPlacement(geometry, reservedBottom: reservedBottom)
            let point = placement.nearest(position ?? initial, from: position ?? initial)
            ZStack {
                if visible {
                    Button(action: action) { AIMoonMark(pose: pose, style: .conversation) }
                        .buttonStyle(AIMoonPressStyle())
                        .accessibilityLabel("月读助手").accessibilityHint("打开对话").accessibilityValue(label)
                        .accessibilityIdentifier("readerAIMoon")
                        .transition(.opacity)
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 10, coordinateSpace: .global)
                                .updating($drag) { value, translation, _ in translation = value.translation }
                                .onEnded { value in
                                    let target = CGPoint(x: point.x + value.translation.width, y: point.y + value.translation.height)
                                    position = placement.nearest(target, from: point)
                                }
                        )
                        .position(placement.clamp(CGPoint(x: point.x + drag.width, y: point.y + drag.height)))
                }
            }
            .animation(.easeInOut(duration: reduced ? 0.15 : 0.3), value: visible)
        }
    }
}

/// Work in the overlay's coordinates. Inflate exclusions by half the hit
/// canvas, so the closest allowed center leaves the whole button accessible.
struct MoonPlacement {
    let limits: CGRect
    let blocked: [CGRect]

    init(_ geometry: GeometryProxy, reservedBottom: CGFloat) {
        var obstacles: [CGRect] = []
        if #available(iOS 27.1, *) {
            for kind in [ReservedRegion.Kind.division, .occlusion] {
                obstacles += geometry.reservedRegions(kind: kind).filter(\.isActive).map(\.frame)
            }
        }
        self.init(size: geometry.size, reservedBottom: reservedBottom, obstacles: obstacles)
    }

    init(size: CGSize, reservedBottom: CGFloat, obstacles: [CGRect]) {
        let limits = CGRect(x: 34, y: 100, width: max(0, size.width - 68), height: max(0, size.height - reservedBottom - 144))
        self.limits = limits
        let radius = MoonCharacter.frame(disc: 40) / 2
        blocked = obstacles.filter { !$0.isEmpty }.map { $0.integral.insetBy(dx: -radius, dy: -radius) }
    }

    func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(limits.minX, point.x), limits.maxX), y: min(max(limits.minY, point.y), limits.maxY))
    }

    func nearest(_ target: CGPoint, from origin: CGPoint) -> CGPoint {
        let point = clamp(target)
        func available(_ p: CGPoint) -> Bool {
            !blocked.contains { p.x > $0.minX && p.x < $0.maxX && p.y > $0.minY && p.y < $0.maxY }
        }
        guard !available(point) else { return point }
        let xs = [point.x] + blocked.flatMap { [$0.minX, $0.maxX] }
        let ys = [point.y] + blocked.flatMap { [$0.minY, $0.maxY] }
        // The drag and the division may be rounded to opposite pixels.
        // Resolve a subpoint tie in favor of the side we started from.
        let candidates = xs.flatMap { x in ys.map { clamp(CGPoint(x: x, y: $0)) } }.filter(available)
        func distance(_ point: CGPoint, to other: CGPoint) -> CGFloat {
            hypot(point.x - other.x, point.y - other.y)
        }
        // Half a point of input rounding can change the difference between
        // the two distances by a whole point.
        let closest = candidates.map { distance($0, to: target) }.min() ?? 0
        return candidates.filter { distance($0, to: target) <= closest + 1 }
            .min { distance($0, to: origin) < distance($1, to: origin) } ?? point
    }
}

private struct AIMoonPressStyle: ButtonStyle {
    @Environment(\.moonreadReduceMotion) private var appReduceMotion
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    func makeBody(configuration: Configuration) -> some View {
        let reduced = appReduceMotion || systemReduceMotion
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? 0.92 : 1)
            .opacity(configuration.isPressed && reduced ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
