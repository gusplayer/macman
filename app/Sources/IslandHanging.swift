import AppKit
import Observation
import SwiftUI

// What hangs from the island: the YouTube video (IslandVideo) or the music (IslandMusic). It is a
// window of its own, one level below the island, so opening the island or a warning covers it
// without touching what plays.

enum HangingSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    private var index: Int { Self.allCases.firstIndex(of: self)! }
    var title: String { [L("Pequeño"), L("Mediano"), L("Grande")][index] }
    var letter: String { String(title.prefix(1)) }

    private static let key = "islandVideoSize"
    /// The last one chosen, for the video and the music alike.
    static var saved: HangingSize {
        get { UserDefaults.standard.string(forKey: key).flatMap(HangingSize.init) ?? .small }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

@MainActor @Observable
final class HangingPanel {
    private(set) var surface: IslandSurface?          // the island it hangs from; nil: closed
    @ObservationIgnored private var panel: IslandPanel?
    @ObservationIgnored private var content: (IslandGeometry) -> CGSize = { _ in .zero }

    nonisolated static let strip: CGFloat = 40, neck: CGFloat = 10

    /// Right below the island; `neck` more at the top fills the gap its round corners leave.
    nonisolated static func frame(_ content: CGSize, _ geo: IslandGeometry) -> CGRect {
        let h = content.height + strip + neck
        return CGRect(x: (geo.screen.midX - content.width / 2).rounded(), y: geo.screen.maxY - geo.barHeight + neck - h, width: content.width, height: h)
    }

    /// The height there is for the content.
    nonisolated static func room(_ geo: IslandGeometry) -> CGFloat { geo.screen.height - geo.barHeight - strip - 40 }

    /// As wide as the island is now.
    var neckWidth: CGFloat { surface.map { $0.mode == .hidden ? 0 : $0.size.width - 2 * IslandMetrics.ear } ?? 0 }

    func open(_ title: String, on surface: IslandSurface, view: some View, content: @escaping (IslandGeometry) -> CGSize) {
        close()
        self.surface = surface
        self.content = content
        let p = IslandPanel()
        p.level = NSWindow.Level(rawValue: p.level.rawValue - 1)
        p.title = title
        p.allowsToolTipsWhenApplicationIsInactive = true
        let host = IslandHosting(rootView: view)
        host.safeAreaRegions = []
        host.sizingOptions = []
        let box = NSView()                 // see IslandSurface.makePanel
        host.frame = box.bounds
        host.autoresizingMask = [.width, .height]
        box.addSubview(host)
        p.contentView = box
        panel = p
        guard place() else { return }
        p.orderFrontRegardless()
    }

    /// Also when the displays or the island's settings change. false: there is no island to hang from.
    @discardableResult func place(animated: Bool = false) -> Bool {
        guard let panel, let old = surface else { return false }
        let c = IslandController.shared
        guard c.model.prefs.enabled, let s = c.surfaces.first(where: { $0.display == old.display }) ?? c.surfaces.first else { return false }
        if s !== old { surface = s }
        panel.collectionBehavior = IslandSurface.behavior(c.model.prefs)
        panel.setFrame(Self.frame(content(s.geo), s.geo), display: true, animate: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        return true
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        surface = nil
    }

    #if TESTING
    func pretend(_ s: IslandSurface?) { surface = s }
    #endif
}

// MARK: - Their common pieces

/// Black, joined to the island above by a neck as wide as it.
struct HangingShape: Shape {
    var neck: CGFloat
    func path(in r: CGRect) -> Path {
        let up = HangingPanel.neck, body = CGRect(x: r.minX, y: r.minY + up, width: r.width, height: r.height - up)
        let top: CGFloat = neck >= r.width ? 0 : 10
        var p = Path(roundedRect: body, cornerRadii: .init(topLeading: top, bottomLeading: 18, bottomTrailing: 18, topTrailing: top))
        let w = min(neck, r.width)
        if w > 0 { p.addRect(CGRect(x: r.midX - w / 2, y: r.minY, width: w, height: up + 1)) }
        return p
    }
}

struct HangingSizes: View {
    let size: HangingSize
    let use: (HangingSize) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(HangingSize.allCases) { s in
                let on = s == size
                Button { use(s) } label: {
                    Text(verbatim: s.letter).font(.system(size: 11, weight: .bold)).foregroundStyle(on ? .black : .white.opacity(0.7))
                        .frame(width: 24, height: 22).background(on ? .white.opacity(0.9) : .clear, in: .capsule).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(s.title).accessibilityLabel(L("Tamaño ") + s.title.lowercased()).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2).background(.white.opacity(0.12), in: .capsule)
    }
}

struct HangingIcon: View {
    let name: String, help: String, run: () -> Void
    init(_ name: String, _ help: String, run: @escaping () -> Void) { self.name = name; self.help = help; self.run = run }
    var body: some View {
        Button(action: run) { Image(systemName: name).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 30).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.85)).help(help).accessibilityLabel(help)
    }
}
