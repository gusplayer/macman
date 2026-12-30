import AppKit
import SwiftUI

// Memory guard (bin/guard.py, run by the watchman): what it paused right now, its settings, and the
// "close the app that uses most" confirmation. The guard itself never closes anything.

struct PausedItem: Decodable, Identifiable, Equatable {
    let name: String
    let how: String        // "stop" (paused) | "bg" (lower priority)
    let mb: Int
    let at: Double
    var id: String { name + String(at) }
}

@MainActor
final class GuardStore: ObservableObject {
    static let shared = GuardStore()
    @Published private(set) var paused: [PausedItem] = []
    @Published private(set) var reserveGB = 0
    private var timer: Timer?
    private let dir = AlertCenter.stateDir

    /// Reads paused.json directly (cheap): no helper round trip every few seconds.
    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in GuardStore.shared.refresh() }
        }
        timer?.tolerance = 3
    }

    func refresh() {
        let data = FileManager.default.contents(atPath: dir + "/paused.json")
        let now = data.flatMap { try? JSONDecoder().decode([PausedItem].self, from: $0) } ?? []
        if now != paused { paused = now }              // publishing the same again redraws every screen that shows it
        let size = (try? FileManager.default.attributesOfItem(atPath: dir + "/reserve.bin")[.size] as? Int) ?? 0
        if size / 1_000_000_000 != reserveGB { reserveGB = size / 1_000_000_000 }
    }

    var stopped: [PausedItem] { paused.filter { $0.how == "stop" } }

    func resumeAll() {
        let root = Paths.root
        Task {
            _ = await Task.detached { Store.run(root, ["guard-resume"]) }.value
            refresh()
        }
    }
}

/// The app that uses most memory and can be closed politely (not Macman, not a background group).
func topQuittableApp(_ apps: [AppUsage]) -> AppUsage? {
    apps.first(where: isQuittable)
}

func isQuittable(_ a: AppUsage) -> Bool {
    guard let b = a.bundle, !b.hasSuffix("/Macman.app") else { return false }
    // real apps only: Finder and the system's own agents are running applications too
    return !b.hasPrefix("/System/Library/CoreServices") && NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == b && $0.activationPolicy == .regular }
}

/// Polite quit (the app may ask to save); never a kill. Says so when it is still open afterwards.
@MainActor
func quitApp(_ a: AppUsage, store: Store) {
    let targets = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == a.bundle }
    targets.forEach { $0.terminate() }
    Task {
        try? await Task.sleep(for: .seconds(5))
        let open = targets.contains { !$0.isTerminated }
        store.notice = Store.Notice(text: open ? L("\(friendlyApp(a.app)) sigue abierta: puede estar preguntándote si guardas algo.") : L("\(friendlyApp(a.app)) se cerró."), ok: !open)
        store.refreshFast()
    }
}

// MARK: - Settings

struct GuardSettings: View {
    static let categories: [(key: String, label: String)] = [
        ("builds", L("Compilaciones (Node, Bun, Xcode, Cargo…)")),
        ("docker", L("Contenedores de Docker")),
        ("ai-idle", L("Lo que lanzaron sesiones de IA dormidas")),
        ("orphans", L("Programas abandonados por sesiones cerradas")),
        ("apps", L("Apps de la lista, solo si no están delante")),
    ]
    @State private var enabled = Prefs.setting("GUARD_ENABLED") == "1"
    @State private var pause = Set((Prefs.setting("GUARD_PAUSE") ?? "builds,docker,ai-idle,orphans,apps")
        .split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
    @State private var apps = Prefs.setting("GUARD_APPS") ?? "Simulator,Android Emulator"
    @State private var reserve = (Prefs.setting("RESERVE_GB") ?? "0") != "0"
    @State private var emergency = Prefs.setting("EMERGENCY_CLEAN") == "1"

    var body: some View {
        SwiftUI.Section {
            Toggle("Actuar antes de que el Mac se bloquee", isOn: $enabled)
                .onChange(of: enabled) { _, v in
                    Prefs.setSetting("GUARD_ENABLED", v ? "1" : "0")
                    if v && Prefs.setting("RESERVE_GB") == nil {   // first time: the recommended set
                        reserve = true
                        emergency = true
                    }
                }
            Text("Cuando falta memoria, baja la prioridad de lo que elijas y, si el riesgo es alto, lo pausa. Todo se reanuda solo cuando baja la presión (máximo 15 min). Nunca cierra nada: eso siempre te lo pregunta.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if enabled {
                ForEach(Self.categories, id: \.key) { c in
                    Toggle(c.label, isOn: Binding(get: { pause.contains(c.key) }, set: {
                        if $0 { pause.insert(c.key) } else { pause.remove(c.key) }
                        Prefs.setSetting("GUARD_PAUSE", "\"" + Self.categories.map(\.key).filter(pause.contains).joined(separator: ",") + "\"")
                    }))
                }
                if pause.contains("apps") {
                    TextField("Apps que puede pausar", text: $apps, prompt: Text("Simulator, Steam"))
                        .onSubmit(saveApps)
                        .onDisappear(perform: saveApps)
                }
            }
            Toggle("Reserva de 5 GB de disco para emergencias", isOn: $reserve)
                .onChange(of: reserve) { _, v in Prefs.setSetting("RESERVE_GB", v ? "5" : "0") }
            Toggle("Limpiar cachés si el disco se queda sin espacio", isOn: $emergency)
                .onChange(of: emergency) { _, v in Prefs.setSetting("EMERGENCY_CLEAN", v ? "1" : "0") }
            Text("Sin espacio en disco, macOS no puede usarlo como memoria extra y el Mac se congela. La reserva se libera sola en ese momento.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Pestañas del navegador")
                Spacer()
                Button("Mostrar la extensión…") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Paths.root + "/extension")])
                }
            }
            Text("Duerme las pestañas que no usas cuando falta memoria (Brave, Chrome, Arc). En brave://extensions activa el modo de desarrollador y elige «Cargar extensión sin empaquetar» con esa carpeta.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Protección contra bloqueos")
        }
    }

    private func saveApps() {
        let clean = apps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.contains("\"") }
        if clean.joined(separator: ",") != (Prefs.setting("GUARD_APPS") ?? "") {
            Prefs.setSetting("GUARD_APPS", "\"" + clean.joined(separator: ",") + "\"")
        }
    }
}

// MARK: - Menu bar and home

/// "Pausado por Macman" with a way to bring it all back.
struct PausedStrip: View {
    var boxed = false      // on the home screen it sits in its own tinted box
    @ObservedObject private var guardStore = GuardStore.shared
    var body: some View {
        let items = guardStore.stopped
        if !items.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Image(systemName: "pause.circle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(L("Pausado para evitar un bloqueo: ") + items.map(\.name).prefix(3).joined(separator: ", "))
                    .font(boxed ? .callout : .caption).lineLimit(2)
                Spacer(minLength: DS.Space.s)
                Button("Reanudar") { guardStore.resumeAll() }.controlSize(.small)
            }
            .padding(boxed ? DS.Space.m : 0)
            .background(boxed ? Color.orange.opacity(0.08) : .clear, in: .rect(cornerRadius: DS.Radius.row))
        }
    }
}
