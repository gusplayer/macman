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
            .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.card))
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
        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.card))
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
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, Color.primary.opacity(0.06), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5)
                            .offset(x: phase * g.size.width * 1.5)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 }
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
            .background(Color.blue.opacity(0.07), in: .rect(cornerRadius: DS.Radius.card))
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
