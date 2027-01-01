import AppKit
import SwiftUI

// Loading states and the Full Disk Access permission.

/// What a screen shows while it loads: the shape of what is coming (soft, shimmering blocks) and
/// one line saying what is happening, instead of a bare spinner in the middle of nothing.
struct LoadingSkeleton: View {
    enum Layout { case overview, space, list }
    let title: String
    var detail: String? = nil
    var layout: Layout = .list

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(spacing: DS.Space.s) {
                ProgressView().controlSize(.small)
                Text(title).font(.callout.weight(.medium))
                if let detail { Text(detail).font(DS.Typo.meta).foregroundStyle(.secondary).lineLimit(1) }
            }
            Group {
                switch layout {
                case .overview: overview
                case .space: space
                case .list: list
                }
            }
            .modifier(Shimmer())
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            Block(height: 76, radius: DS.Radius.banner)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                ForEach(0..<3, id: \.self) { _ in Block(height: 92) }
            }
            Block(height: 120)
            Block(height: 160)
        }
    }

    private var space: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(spacing: 28) {
                Circle().stroke(Color.primary.opacity(0.07), lineWidth: 22).frame(width: 130, height: 130).padding(11)
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    ForEach([160, 120, 140, 100, 90], id: \.self) { w in
                        HStack(spacing: DS.Space.s) { Block(height: 10, radius: 3).frame(width: 10); Block(height: 10, radius: 4).frame(width: CGFloat(w)) }
                    }
                }
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface()
            card(rows: 7)
        }
    }

    private var list: some View { card(rows: 6) }

    private func card(rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Block(height: 14, radius: 4).frame(width: 180)
            ForEach(0..<rows, id: \.self) { i in
                HStack(spacing: DS.Space.m) {
                    Block(height: 22, radius: 6).frame(width: 22)
                    VStack(alignment: .leading, spacing: 5) {
                        Block(height: 10, radius: 4).frame(width: CGFloat([220, 170, 250, 190, 140, 210, 160][i % 7]))
                        Block(height: 8, radius: 4).frame(width: CGFloat([120, 90, 150, 110, 80, 130, 100][i % 7])).opacity(0.7)
                    }
                    Spacer()
                    Block(height: 10, radius: 4).frame(width: 54)
                }
            }
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }
}

private struct Block: View {
    var height: CGFloat
    var radius: CGFloat = DS.Radius.card
    var body: some View {
        RoundedRectangle(cornerRadius: radius).fill(Color.primary.opacity(0.07)).frame(height: height)
    }
}

/// A light band sweeping across the placeholders (still, with Reduce Motion on).
private struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var on = true
    var strength: CGFloat = 0.06
    func body(content: Content) -> some View {
        content.overlay { if on && !reduceMotion { SweepingBand(strength: strength).mask(content).allowsHitTesting(false).accessibilityHidden(true) } }
    }
}

extension View {
    /// The same light over something real that is being worked on.
    func sweeping(_ on: Bool, strength: CGFloat = 0.45) -> some View { modifier(Shimmer(on: on, strength: strength)) }
}

// MARK: - Animations that never end

// They are layer animations: macOS draws them and Macman does nothing meanwhile. A SwiftUI animation
// that repeats forever, or a symbol effect, composes the whole window again on every frame.

/// A view with one animated layer. SwiftUI may take it off the window and put it back.
class EndlessView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); still { place() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { still { paint(); place() } } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); still { paint() } }
    func place() {}
    func paint() {}

    private func still(_ change: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance(change)
        CATransaction.commit()
    }
}

private struct SweepingBand: NSViewRepresentable {
    let strength: CGFloat
    func makeNSView(context: Context) -> Band { Band(strength) }
    func updateNSView(_ v: Band, context: Context) {}

    final class Band: EndlessView {
        private let light = CAGradientLayer()
        private let strength: CGFloat
        init(_ s: CGFloat) {
            strength = s
            super.init(frame: .zero)
            light.startPoint = CGPoint(x: 0, y: 0.5); light.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.masksToBounds = true
            layer?.addSublayer(light)
        }
        required init?(coder: NSCoder) { nil }

        override func paint() {
            let c = NSColor.labelColor
            light.colors = [c.withAlphaComponent(0).cgColor, c.withAlphaComponent(strength).cgColor, c.withAlphaComponent(0).cgColor]
        }
        override func place() {
            let w = bounds.width
            guard w > 0, light.bounds.size != CGSize(width: w / 2, height: bounds.height) || light.animation(forKey: "sweep") == nil else { return }
            light.frame = CGRect(x: -w / 2, y: 0, width: w / 2, height: bounds.height)
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            a.fromValue = 0; a.toValue = w * 1.5
            a.duration = 1.6; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            light.add(a, forKey: "sweep")
        }
    }
}

/// The green dot of a session at work.
struct PulsingDot: View {
    let moving: Bool
    var body: some View {
        #if TESTING
        Circle().fill(.green)      // pictures of a view cannot hold an NSView
        #else
        if moving { Pulse() } else { Circle().fill(.green) }
        #endif
    }

    private struct Pulse: NSViewRepresentable {
        func makeNSView(context: Context) -> Dot { Dot() }
        func updateNSView(_ v: Dot, context: Context) {}
    }

    final class Dot: EndlessView {
        private let dot = CALayer()
        override init(frame: NSRect) { super.init(frame: frame); layer?.addSublayer(dot) }
        required init?(coder: NSCoder) { nil }

        override func paint() { dot.backgroundColor = NSColor.systemGreen.cgColor }
        override func place() {
            dot.frame = bounds
            dot.cornerRadius = min(bounds.width, bounds.height) / 2
            guard dot.animation(forKey: "pulse") == nil else { return }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1; a.toValue = 0.35
            a.duration = 0.9; a.autoreverses = true; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 20)
            dot.add(a, forKey: "pulse")
        }
    }
}

// MARK: - Full Disk Access

/// Without Full Disk Access macOS asks once per protected folder (Desktop, Documents, Downloads,
/// Pictures, other apps' data…); the engine stays out of them instead. One switch in System
/// Settings covers them all, and macOS remembers it for this app.
enum DiskAccess {
    /// Reading the TCC database needs Full Disk Access and never shows a prompt itself.
    static var granted: Bool {
        guard let h = FileHandle(forReadingAtPath: NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db") else { return false }
        try? h.close()
        return true
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The one-time ask, with what it unlocks; it hides itself once the permission is there.
struct DiskAccessCard: View {
    var missing: [String] = []
    @State private var granted = DiskAccess.granted

    var body: some View {
        if !granted {
            HStack(alignment: .top, spacing: DS.Space.m) {
                Image(systemName: "lock.open.display").font(.title2).foregroundStyle(.blue).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text("Un solo permiso para revisarlo todo").font(.headline)
                    Text((missing.isEmpty ? "" : L("Sin medir: ") + missing.joined(separator: ", ") + ". ")
                         + L("En vez de que macOS te pregunte carpeta por carpeta, activa Macman en «Acceso total al disco». Macman solo lee: nunca borra tus archivos sin preguntarte."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Abrir Ajustes del Sistema") { DiskAccess.openSettings() }.buttonStyle(.borderedProminent)
                        Text("Activa Macman en la lista; macOS te pedirá reabrirla.").font(DS.Typo.meta).foregroundStyle(.secondary)
                    }
                    .padding(.top, DS.Space.xs)
                }
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(tint: .blue)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                granted = DiskAccess.granted
            }
        }
    }
}

/// A reading that failed: why, and a way to try again (instead of a skeleton for ever).
struct LoadFailed: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        Card {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Space.s)
                Button("Reintentar", action: retry)
            }
        }
    }
}

extension Store {
    /// Runs a read-only command and decodes it, or says in plain words what went wrong.
    nonisolated static func read<T: Decodable>(_ type: T.Type, _ args: [String]) async -> Result<T, ReadError> {
        let root = Paths.root
        let data = await Task.detached { Store.run(root, args) }.value
        if let e = Store.errorMessage(data) { return .failure(ReadError(message: L("No se pudo leer: \(e)"))) }
        guard let data, let v = try? JSONDecoder().decode(T.self, from: data) else {
            return .failure(ReadError(message: L("Macman recibió una respuesta que no entiende.")))
        }
        return .success(v)
    }
    struct ReadError: Error { let message: String }
}
