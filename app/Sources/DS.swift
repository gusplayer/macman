import SwiftUI

/// Design tokens: one spacing scale, three radii, a few type roles. Every container uses these so
/// cards, rows and banners line up and feel like one app.
///
/// Two layers, as in Apple's Liquid Glass: the content (cards, rows, banners) is solid and uses `surface`;
/// only what floats over it (notices, the chat's composer) is glass and uses `floatingGlass`. Never glass
/// on glass, and the toolbar and the sidebar already get theirs from macOS.
enum DS {
    enum Space { static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24 }
    enum Radius { static let row: CGFloat = 12, card: CGFloat = 18, banner: CGFloat = 20 }
    enum Typo {
        static let metric = Font.system(.title2, design: .rounded).weight(.semibold).monospacedDigit()
        static let section = Font.subheadline.weight(.semibold)
        static let meta = Font.caption
        static let tiny = Font.system(size: 11)   // smallest size allowed (contrast/legibility)
    }
}

/// The content layer: solid, so text never depends on what is behind it.
private struct Surface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat
    let tint: Color?
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background { if let tint { shape.fill(tint.opacity(0.10)) } else { shape.fill(.background.secondary) } }
            .overlay { if contrast == .increased { shape.strokeBorder(.secondary, lineWidth: 1) } }
    }
}

extension View {
    /// A card, row or banner. The tint is for what needs attention, not for decoration.
    func surface(_ radius: CGFloat = DS.Radius.card, tint: Color? = nil) -> some View {
        modifier(Surface(radius: radius, tint: tint))
    }

    /// What floats over the content. macOS makes it opaque with Reduce Transparency.
    @ViewBuilder func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape).overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 1))
        }
    }

    /// A bar the content scrolls under, fading at its edge instead of ending in a line.
    @ViewBuilder func floatingBar<C: View>(_ edge: VerticalEdge, @ViewBuilder content: () -> C) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0) { content().background(.bar) }
        }
    }

    /// The same fade under the window's toolbar, whose buttons are glass.
    @ViewBuilder func softTopEdge() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectStyle(.soft, for: .top) } else { self }
    }
}
