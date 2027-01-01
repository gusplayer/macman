import AppKit
import SwiftUI

// How the island moves and what the fingers do on it. Everything here happens once, when something changes:
// at rest nothing is animated, because a SwiftUI animation redraws the whole island on every frame. With
// Reduce Motion there is only a short fade.

@MainActor
enum IslandMotion {
    static var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var open: Animation { calm ? fade : .spring(response: 0.4, dampingFraction: 0.78) }
    static var close: Animation { calm ? fade : .spring(response: 0.34, dampingFraction: 0.9) }
    static var page: Animation { calm ? fade : .spring(response: 0.34, dampingFraction: 0.88) }
    static let fade = Animation.easeOut(duration: 0.12)
    /// How long the window keeps the room for it, and how much the spring goes past its size.
    static var settles: Int { calm ? 150 : 560 }
    static let slack: CGFloat = 16
}

// MARK: - Coming and going

private struct Reveal: ViewModifier {
    let away: Bool
    func body(content: Content) -> some View { content.scaleEffect(away ? 0.9 : 1, anchor: .top).blur(radius: away ? 8 : 0).opacity(away ? 0 : 1) }
}

private struct Slide: ViewModifier {
    let by: CGFloat
    func body(content: Content) -> some View { content.offset(x: by).opacity(by == 0 ? 1 : 0) }
}

private struct Pop: ViewModifier {
    let away: Bool, from: UnitPoint
    func body(content: Content) -> some View { content.scaleEffect(away ? 0.4 : 1, anchor: from).blur(radius: away ? 4 : 0).opacity(away ? 0 : 1) }
}

@MainActor
extension AnyTransition {
    /// Out of the notch: it grows and comes into focus; it goes at once, so what is next is never waited for.
    static var reveal: AnyTransition {
        IslandMotion.calm ? .opacity : .asymmetric(insertion: .modifier(active: Reveal(away: true), identity: Reveal(away: false)), removal: .opacity.animation(IslandMotion.fade))
    }
    /// From the side the user goes to.
    static func turn(_ forward: Bool) -> AnyTransition {
        guard !IslandMotion.calm else { return .opacity }
        let d: CGFloat = forward ? 70 : -70
        return .asymmetric(insertion: .modifier(active: Slide(by: d), identity: Slide(by: 0)), removal: .modifier(active: Slide(by: -d), identity: Slide(by: 0)))
    }
    /// A small piece that comes out of its neighbour.
    static func pop(_ from: UnitPoint = .center) -> AnyTransition {
        IslandMotion.calm ? .opacity : .modifier(active: Pop(away: true, from: from), identity: Pop(away: false, from: from))
    }
}

/// Gives what is inside its final size at once, whatever the island measures on its way there: only the edge
/// moves, and no text is cut or wrapped while it grows. A Layout has nothing to animate; a frame does.
private struct Settled: Layout {
    let size: CGSize
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.forEach { $0.place(at: CGPoint(x: b.midX, y: b.minY), anchor: .top, proposal: ProposedViewSize(size)) }
    }
}

extension View {
    func settled(_ size: CGSize) -> some View { Settled(size: size) { self } }

    /// A figure that rolls to its new value. Only for those that change now and then: a live measure, once a
    /// second, kept the island drawing and took 15 % of a core.
    @ViewBuilder func rolls<V: Equatable>(_ v: V) -> some View { modifier(Rolls(value: v)) }
}

private struct Rolls<V: Equatable>: ViewModifier {
    let value: V
    @Environment(\.accessibilityReduceMotion) private var calm
    func body(content: Content) -> some View { content.contentTransition(calm ? .identity : .numericText()).animation(calm ? nil : .snappy(duration: 0.3), value: value) }
}

/// Every button of the island gives a little under the finger.
struct IslandPress: ButtonStyle {
    var depth: CGFloat = 0.93
    func makeBody(configuration: Configuration) -> some View { Pressed(on: configuration.isPressed, depth: depth, label: configuration.label) }

    private struct Pressed<L: View>: View {
        let on: Bool, depth: CGFloat, label: L
        @Environment(\.accessibilityReduceMotion) private var calm
        var body: some View {
            label.scaleEffect(on && !calm ? depth : 1).opacity(on ? 0.75 : 1)
                .animation(calm ? nil : .spring(response: 0.24, dampingFraction: 0.6), value: on)
        }
    }
}

extension ButtonStyle where Self == IslandPress {
    static var island: IslandPress { IslandPress() }
    /// For something as wide as the island: the same movement in its edges.
    static var islandWide: IslandPress { IslandPress(depth: 0.985) }
}

// MARK: - The fingers

enum Swipe: Equatable { case left, right, up, down }

/// Two fingers on the trackpad, as one gesture: it says where they went once, as soon as it is clear. Pure.
struct SwipeReader {
    static let enough = 36.0
    private var x = 0.0, y = 0.0, told = false

    /// `dx`, `dy`: what the fingers moved, right and down, whatever the direction of the scrolling is set to.
    mutating func add(_ dx: Double, _ dy: Double, began: Bool = false) -> Swipe? {
        if began { (x, y, told) = (0, 0, false) }
        guard !told else { return nil }
        x += dx; y += dy
        // clearly one way: a diagonal means nothing
        guard max(abs(x), abs(y)) >= Self.enough, max(abs(x), abs(y)) >= 1.6 * min(abs(x), abs(y)) else { return nil }
        told = true
        return abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .down : .up)
    }
}

/// A tick on the trackpad, when the island opens by itself or a page turns. macOS only plays it with the fingers on it.
@MainActor
enum IslandTouch {
    static let key = "islandTouch"
    static func tick() {
        let d = UserDefaults.standard
        guard d.object(forKey: key) == nil || d.bool(forKey: key) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
