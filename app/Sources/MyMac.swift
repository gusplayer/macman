import SwiftUI

// "Mi Mac": what this computer is and how it is doing (bin/machine.py via snapshot.py machine).

struct MachineInfo: Decodable {
    struct Cores: Decodable { let total: Int; let performance: Int?; let efficiency: Int? }
    struct Display: Decodable { let name: String?; let resolution: String?; let builtin: Bool? }
    struct Disk: Decodable { let total_gb: Int; let free_gb: Int }
    struct Battery: Decodable { let cycles: Int?; let health: String?; let max_capacity: String?; let charge_pct: Int?; let charging: Bool?; let plugged: Bool? }
    struct Protections: Decodable { let sip: Bool; let filevault: Bool; let gatekeeper: Bool; let firewall: Bool }
    let name: String?; let model: String?; let model_id: String?; let chip: String?
    let cores: Cores?; let gpu_cores: Int?; let memory_gb: Int; let macos: String?; let boot_time: Double
    let displays: [Display]?; let disk: Disk; let battery: Battery?; let thermal: String?
    let protections: Protections; let apps: Int?
}

struct MyMacView: View {
    @EnvironmentObject var store: Store
    private static var kept: (info: MachineInfo, at: Date)?      // reading it takes ~0.5 s of CPU
    @State private var info: MachineInfo? = MyMacView.kept?.info
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let m = info {
                hero(m)
                ActiveTimeCard()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                    Card(title: L("Rendimiento"), fillsRow: true) {
                        spec("Chip", m.chip ?? "?")
                        if let c = m.cores {
                            if let p = c.performance, let e = c.efficiency {
                                spec(L("Procesador"), L("\(c.total) núcleos (\(p) de rendimiento + \(e) de eficiencia)"))
                            } else { spec(L("Procesador"), L("\(c.total) núcleos")) }
                        }
                        if let g = m.gpu_cores { spec(L("Gráficos"), L("\(g) núcleos")) }
                        spec(L("Memoria"), "\(m.memory_gb) GB", note: memoryNote(m))
                        spec(L("Temperatura"), m.thermal == "normal" ? L("Normal, sin limitar la velocidad") : L("Caliente: el Mac está bajando la velocidad"),
                             color: m.thermal == "normal" ? nil : .orange)
                    }
                    Card(title: L("Almacenamiento"), fillsRow: true) {
                        let used = m.disk.total_gb - m.disk.free_gb
                        spec(L("Disco"), L("\(m.disk.total_gb) GB (SSD)"))
                        spec(L("Libre"), "\(m.disk.free_gb) GB", color: m.disk.free_gb < 30 ? .orange : nil)
                        ProgressView(value: Double(used) / Double(max(m.disk.total_gb, 1))).tint(Color.accentColor)
                        Button("Ver qué ocupa el disco") { Router.shared.open(.space) }.buttonStyle(.link)
                    }
                    if let b = m.battery {
                        Card(title: L("Batería"), fillsRow: true) {
                            spec(L("Estado"), b.health == "Good" ? L("Buena") : (b.health ?? "?"), color: b.health == "Good" ? nil : .orange)
                            spec(L("Capacidad máxima"), b.max_capacity ?? "?", note: L("Comparada con cuando era nueva"))
                            spec(L("Ciclos de carga"), "\(b.cycles ?? 0)", note: L("Las baterías de Mac suelen estar diseñadas para unos 1.000 ciclos"))
                            spec(L("Carga"), "\(b.charge_pct ?? 0)%" + (b.charging == true ? L(" · cargando") : (b.plugged == true ? L(" · conectado") : "")))
                        }
                    }
                    Card(title: L("Sistema"), fillsRow: true) {
                        spec("macOS", m.macos ?? "?")
                        spec(L("Encendido desde"), Date(timeIntervalSince1970: m.boot_time).formatted(.relative(presentation: .named)),
                             note: uptimeNote(m))
                        spec(L("Apps instaladas"), "\(m.apps ?? 0)")
                        ForEach(Array((m.displays ?? []).enumerated()), id: \.offset) { _, d in
                            spec(d.builtin == true ? L("Pantalla integrada") : L("Monitor \(d.name ?? "")"), d.resolution ?? "?")
                        }
                    }
                    Card(title: L("Protecciones de macOS"), fillsRow: true) {
                        check(L("Disco cifrado (FileVault)"), m.protections.filevault)
                        check(L("Solo apps verificadas (Gatekeeper)"), m.protections.gatekeeper)
                        check(L("Protección del sistema (SIP)"), m.protections.sip)
                        check("Firewall", m.protections.firewall)
                        Button("Revisión de seguridad completa") { Router.shared.open(.protection) }.buttonStyle(.link)
                    }
                }
            } else if let error { LoadFailed(message: error) { Task { await load() } } } else {
                LoadingSkeleton(title: L("Leyendo las características de tu Mac"), layout: .overview)
            }
        }
        .task { if Date().timeIntervalSince(Self.kept?.at ?? .distantPast) > 60 { await load() } }
    }

    private func load() async {
        error = nil
        switch await Store.read(MachineInfo.self, ["machine"]) {
        case .success(let m): info = m; Self.kept = (m, Date())
        case .failure(let e): error = e.message
        }
    }

    private func hero(_ m: MachineInfo) -> some View {
        HStack(spacing: 18) {
            Image(systemName: m.model?.contains("MacBook") == true ? "laptopcomputer" : "desktopcomputer")
                .font(.system(size: 54, weight: .light)).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(m.name ?? m.model ?? L("Mi Mac")).font(.title.weight(.semibold))
                Text([m.model, m.chip, "\(m.memory_gb) GB", m.macos].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
        .surface()
    }

    private func spec(_ k: String, _ v: String, note: String? = nil, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
                Text(k).foregroundStyle(.secondary)
                Spacer()
                Text(v).multilineTextAlignment(.trailing).foregroundStyle(color ?? .primary)
            }
            .font(.callout)
            if let note { Text(note).font(.caption).foregroundStyle(.tertiary) }
        }
    }

    private func check(_ k: String, _ ok: Bool) -> some View {
        Label(k, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(ok ? .green : .red).font(.callout)
    }

    private func memoryNote(_ m: MachineInfo) -> String? {
        guard let h = store.health else { return nil }
        if h.memory.pressure != "normal" || (h.swap_mb?.used ?? 0) > 4096 {
            return L("Con lo que tienes abierto se queda corta: cierra sesiones o pestañas, o considera más memoria en tu próximo Mac.")
        }
        return L("Suficiente para lo que tienes abierto ahora.")
    }

    private func uptimeNote(_ m: MachineInfo) -> String? {
        let days = (Date().timeIntervalSince1970 - m.boot_time) / 86400
        return days > 3 ? L("Hace más de \(Int(days)) días: reiniciar libera memoria.") : nil
    }
}
