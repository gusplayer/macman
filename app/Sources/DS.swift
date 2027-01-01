import AppKit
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
        static let hero = Font.system(size: 28, weight: .semibold)
        static let metric = Font.system(.title2, design: .rounded).weight(.semibold).monospacedDigit()
        static let section = Font.subheadline.weight(.semibold)
        static let meta = Font.caption
        static let tiny = Font.system(size: 11)   // smallest size allowed (contrast/legibility)
    }
    /// In dark mode the app is as black as the island and its cards have the tone of the island's; in light
    /// mode, what macOS uses.
    enum Palette {
        static let window = NSColor(name: nil) { $0.isDark ? .black : .windowBackgroundColor }
        static let card = Color(white: 0.09)
    }
}

/// The content layer: solid, so text never depends on what is behind it.
private struct Surface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let radius: CGFloat
    let tint: Color?
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background { if let tint { shape.fill(tint.opacity(scheme == .dark ? 0.16 : 0.10)) } else if scheme == .dark { shape.fill(DS.Palette.card) } else { shape.fill(.background.secondary) } }
            .overlay { if contrast == .increased { shape.strokeBorder(.secondary, lineWidth: 1) } }
    }
}

extension View {
    /// A card, row or banner. The tint is for what needs attention, not for decoration.
    func surface(_ radius: CGFloat = DS.Radius.card, tint: Color? = nil) -> some View {
        modifier(Surface(radius: radius, tint: tint))
    }

    /// The background of the main window, and of its toolbar.
    func windowBackdrop() -> some View { background(WindowBackdrop()) }

    /// The sidebar, the assistant and the toolbar are macOS's own in light mode and black in dark mode, where
    /// their material turns gray next to the content.
    func panelBackdrop() -> some View { modifier(PanelBackdrop()) }
    func toolbarBackdrop() -> some View { modifier(ToolbarBackdrop()) }

    /// The same one for a sheet.
    func sheetBackdrop() -> some View { presentationBackground(Color(nsColor: DS.Palette.window)) }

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

private extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

private struct PanelBackdrop: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.scrollContentBackground(scheme == .dark ? .hidden : .automatic)
            .background { if scheme == .dark { Color.black.ignoresSafeArea() } }
    }
}

private struct ToolbarBackdrop: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        // from behind, so changing the theme does not build the page again
        content.background { if scheme == .dark { Color.clear.toolbarBackground(.black, for: .windowToolbar) } }
    }
}

private struct WindowBackdrop: NSViewRepresentable {
    final class Backdrop: NSView {
        override func viewDidMoveToWindow() { window?.backgroundColor = DS.Palette.window }
    }
    func makeNSView(context: Context) -> NSView { Backdrop() }
    func updateNSView(_ v: NSView, context: Context) {}
}
