import SwiftUI

// "Explorar": what is on this Mac for a developer — projects, databases, Docker — and what is
// used and what is not (data from bin/explore.py via snapshot.py explore <what>). Read-only.

struct ExProject: Decodable, Identifiable {
    let name: String; let path: String; let branch: String; let dirty: Int; let worktrees: Int
    let last_activity: Double?; let `class`: String; let total_mb: Int; let regenerable_mb: Int
    let running: [String]; let ai_sessions: Int; let ai_spend_7d: Double
    var id: String { path }
}
struct ExProjects: Decodable { let projects: [ExProject] }

struct ExDB: Decodable, Identifiable {
    let name: String; let size_mb: Double?; let last_write: Double?; let test_like: Bool; let `class`: String
    var id: String { name }
}
struct ExPostgres: Decodable { let data_dir: String; let databases: [ExDB]; let total_mb: Int }
struct ExRedis: Decodable { let memory: String; let keys: Int }
struct ExDockerDB: Decodable, Identifiable {
    let container: String?; let image: String?; let state: String; let status: String; let volume: String?; let data_mb: Int
    var id: String { (container ?? "") + (volume ?? "") }
}
struct ExDBs: Decodable { let postgres: ExPostgres?; let redis: ExRedis?; let docker_dbs: [ExDockerDB]; let refreshing: Bool? }

struct ExContainer: Decodable, Identifiable {
    let name: String; let image: String; let state: String; let status: String; let project: String?; let is_db: Bool
    var id: String { name }
}
struct ExVolume: Decodable, Identifiable {
    let name: String; let size_mb: Double; let created: Double?; let project: String?; let anonymous: Bool
    let used_by: [String]; let orphan: Bool
    var id: String { name }
}
struct ExImage: Decodable, Identifiable {
    let name: String; let size_mb: Double; let unique_mb: Double; let containers: Int; let created: Double?
    var id: String { name }
}
struct ExReclaim: Decodable { let unused_images_mb: Int; let orphan_volumes_mb: Int; let stopped_containers: Int }
struct ExDocker: Decodable {
    let running: Bool
    let containers: [ExContainer]?; let volumes: [ExVolume]?; let images: [ExImage]?
    let disk_mb: Int?; let reclaimable: ExReclaim?
}

let usageClasses: [(key: String, title: String, color: Color, hint: String)] = [
    ("active", L("Activos"), .green, L("Usados en las últimas 2 semanas")),
    ("recent", L("Recientes"), .blue, L("Usados en los últimos 2 meses")),
    ("dormant", L("Dormidos"), .orange, L("Sin uso hace más de 2 meses, pero sí este año")),
    ("unused", L("Sin uso este año"), .red, L("Según tu regla, ya no son útiles: candidatos a archivar o borrar")),
]

func ago(_ ts: Double?) -> String {
    guard let ts else { return "?" }
    let s = max(0, Date().timeIntervalSince1970 - ts)
    if s < 3600 { return L("hace \(Int(s / 60)) min") }
    if s < 86400 { return L("hace \(Int(s / 3600)) h") }
    if s < 60 * 86400 { return L("hace \(Int(s / 86400)) días") }
    let m = Int(s / (30.4 * 86400))
    return m < 24 ? L("hace \(m) meses") : L("hace \(m / 12) años")
}

enum ExploreTab: String, CaseIterable {
    case projects = "Proyectos", worktrees = "Copias de trabajo", ports = "Puertos", dbs = "Bases de datos", docker = "Docker"
}

struct ExPortSession: Decodable { let project: String?; let account: String?; let status: String?; let closed: Bool? }
struct ExPort: Decodable, Identifiable {
    let port: Int; let pid: Int; let process: String; let exposed: Bool; let container: String?
    let label: String?; let project: String?; let session: ExPortSession?
    var id: Int { port }
}
struct ExPorts: Decodable { let ports: [ExPort] }
struct ExWorktree: Decodable, Identifiable {
    let repo: String; let repo_path: String; let path: String; let name: String; let branch: String?
    let exists: Bool; let prunable: Bool; let dirty: Int; let merged: Bool; let last_activity: Double?
    let `class`: String; let size_mb: Int?; let in_use: Bool; let test_dbs: [String]
    let ignored: [String]?       // files git does not keep (.env, keys…): they would be lost
    var id: String { path }
    var removable: Bool { !in_use && dirty == 0 }
}
struct ExWorktrees: Decodable { let worktrees: [ExWorktree]; let total_mb: Int; let refreshing: Bool? }

/// What each tab last showed. It outlives the screen: coming back shows it at once and reads it
/// again only when it is old (Proyectos costs ~20 s of CPU each time).
@MainActor
final class ExploreStore: ObservableObject {
    static let shared = ExploreStore()
    static let maxAge = 600.0
    @Published var projects: ExProjects?
    @Published var dbs: ExDBs?
    @Published var docker: ExDocker?
    @Published var ports: ExPorts?
    @Published var worktrees: ExWorktrees?
    @Published private(set) var loading: Set<ExploreTab> = []
    @Published private(set) var errors: [ExploreTab: String] = [:]
    private var loadedAt: [ExploreTab: Date] = [:]

    func load(_ tab: ExploreTab, force: Bool = false) async {
        guard !loading.contains(tab), force || (loadedAt[tab]?.timeIntervalSinceNow ?? -.infinity) < -Self.maxAge else { return }
        loading.insert(tab)
        defer { loading.remove(tab) }
        switch tab {     // the tab asked for, not the one on screen when the answer arrives
        case .projects: keep(await Store.read(ExProjects.self, ["explore", "projects"]), tab) { projects = $0 }
        case .docker: keep(await Store.read(ExDocker.self, ["explore", "docker"]), tab) { docker = $0 }
        case .ports: keep(await Store.read(ExPorts.self, ["explore", "ports"]), tab) { ports = $0 }
        case .dbs:
            // sizes arrive in a second pass: they take much longer than the list
            for _ in 0..<30 {
                keep(await Store.read(ExDBs.self, ["explore", "dbs"]), tab) { dbs = $0 }
                guard errors[tab] == nil, dbs?.refreshing == true else { break }
                try? await Task.sleep(for: .seconds(4))
            }
        case .worktrees:
            for _ in 0..<30 {
                keep(await Store.read(ExWorktrees.self, ["explore", "worktrees"]), tab) { worktrees = $0 }
                guard errors[tab] == nil, worktrees?.refreshing == true else { break }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    /// A failed reading keeps what was there.
    private func keep<T>(_ r: Result<T, Store.ReadError>, _ tab: ExploreTab, _ set: (T) -> Void) {
        switch r {
        case .success(let v): errors[tab] = nil; loadedAt[tab] = Date(); set(v)
        case .failure(let e): errors[tab] = e.message
        }
    }
}

struct ExploreView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var router = Router.shared
    private var tab: ExploreTab { router.exploreTab }
    @ObservedObject private var data = ExploreStore.shared
    @State private var removing: ExWorktree?
    @State private var note: String?
    private var projects: ExProjects? { data.projects }
    private var dbs: ExDBs? { data.dbs }
    private var docker: ExDocker? { data.docker }
    private var ports: ExPorts? { data.ports }
    private var worktrees: ExWorktrees? { data.worktrees }
    private var loading: Bool { data.loading.contains(tab) }
    private var hasData: Bool {
        switch tab {
        case .projects: return projects != nil
        case .dbs: return dbs != nil
        case .docker: return docker != nil
        case .ports: return ports != nil
        case .worktrees: return worktrees != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("", selection: $router.exploreTab) { ForEach(ExploreTab.allCases, id: \.self) { Text(L10n.text($0.rawValue)).tag($0) } }
                    .pickerStyle(.segmented).frame(maxWidth: 620)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { Task { await data.load(tab, force: true) } } label: { Label("Actualizar", systemImage: "arrow.clockwise") }
                    .disabled(loading)
            }
            if let e = data.errors[tab] { LoadFailed(message: e) { Task { await data.load(tab, force: true) } } }
            if hasData || data.errors[tab] == nil {
                switch tab {
                case .projects: projectsView
                case .dbs: dbsView
                case .docker: dockerView
                case .ports: portsView
                case .worktrees: worktreesView
                }
            }
        }
        // not tied to the tab: leaving it must not throw away a slow reading
        .onAppear { Task { await data.load(tab) } }
        .onChange(of: tab) { _, t in Task { await data.load(t) } }
        .confirmationDialog("¿Quitar la copia de trabajo \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { t in
            Button("Quitar (\(size(t.size_mb)))") { Task { await removeWorktree(t) } }
            Button("Cancelar", role: .cancel) {}
        } message: { t in
            Text(L("Se borra la carpeta \(t.path). La rama \(t.branch ?? "") y sus commits siguen en el repositorio\(t.merged ? L(" (y ya está integrada)") : ""). Las bases de prueba no se tocan.") +
                 ((t.ignored ?? []).isEmpty ? "" : L("\n\nOjo: se perderían archivos que git no guarda: \((t.ignored ?? []).prefix(5).joined(separator: ", ")).")))
        }
    }

    private func size(_ mb: Int?) -> String { mb.map { fmtDisk(mb: $0) } ?? L("midiendo…") }

    // MARK: projects

    @ViewBuilder private var projectsView: some View {
        if let list = projects?.projects {
            let regen = list.reduce(0) { $0 + $1.regenerable_mb }
            Text("\(list.count) repos en tus carpetas de código · \(fmtDisk(mb: list.reduce(0) { $0 + $1.total_mb })) en total, \(fmtDisk(mb: regen)) se regeneran solos (dependencias y compilaciones).")
                .foregroundStyle(.secondary)
            ForEach(usageClasses, id: \.key) { cls in
                let rows = list.filter { $0.class == cls.key }
                if !rows.isEmpty {
                    GroupBlock(title: cls.title, color: cls.color, hint: cls.hint, count: rows.count,
                               extra: L("\(fmtDisk(mb: rows.reduce(0) { $0 + $1.total_mb })) · \(fmtDisk(mb: rows.reduce(0) { $0 + $1.regenerable_mb })) regenerable")) {
                        ForEach(rows) { p in ProjectRow(p: p, color: cls.color) }
                    }
                }
            }
        } else {
            LoadingSkeleton(title: L("Revisando tus proyectos"), detail: L("La primera vez mide el tamaño de cada uno."))
        }
    }

    // MARK: databases

    @ViewBuilder private var dbsView: some View {
        if let d = dbs {
            if let pg = d.postgres {
                let tests = pg.databases.filter(\.test_like)
                Text("Postgres local: \(pg.databases.count) bases, \(fmtDisk(mb: pg.total_mb)). \(tests.count) parecen de prueba o de worktrees (\(fmtDisk(mb: Int(tests.reduce(0) { $0 + ($1.size_mb ?? 0) })))). \"Escrita\" es la última vez que cambió en disco; el mantenimiento automático de Postgres también cuenta.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(usageClasses, id: \.key) { cls in
                    let rows = pg.databases.filter { $0.class == cls.key }
                    if !rows.isEmpty {
                        GroupBlock(title: cls.title, color: cls.color, hint: cls.hint, count: rows.count,
                                   extra: fmtDisk(mb: Int(rows.reduce(0) { $0 + ($1.size_mb ?? 0) }))) {
                            ForEach(rows.prefix(40)) { db in
                                HStack(spacing: 10) {
                                    Image(systemName: "cylinder.split.1x2").foregroundStyle(.blue).frame(width: 22)
                                    Text(db.name).lineLimit(1).truncationMode(.middle)
                                    if db.test_like { Chip(text: L("prueba"), color: .gray) }
                                    Spacer()
                                    Text("escrita \(ago(db.last_write))").font(.caption).foregroundStyle(.secondary)
                                    Text(size(db.size_mb.map { Int($0) })).monospacedDigit().frame(width: 70, alignment: .trailing)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 6)
                            }
                            if rows.count > 40 {
                                Text("… y \(rows.count - 40) más").font(.caption).foregroundStyle(.secondary).padding(12)
                            }
                        }
                    }
                }
            }
            if let r = d.redis {
                Card(title: L("Redis local")) { Text("\(r.memory) en memoria · \(r.keys) claves").foregroundStyle(.secondary) }
            }
            if !d.docker_dbs.isEmpty {
                GroupBlock(title: L("Bases en Docker"), color: .teal, hint: L("Contenedores de bases de datos y volúmenes con datos sin contenedor"),
                           count: d.docker_dbs.count, extra: fmtDisk(mb: d.docker_dbs.reduce(0) { $0 + $1.data_mb })) {
                    ForEach(d.docker_dbs) { x in
                        HStack(spacing: 10) {
                            Circle().fill(x.state == "running" ? Color.green : (x.container == nil ? .orange : .gray)).frame(width: 8, height: 8).frame(width: 22)
                            Text(x.container ?? L("Volumen \(String((x.volume ?? "").prefix(16)))…")).lineLimit(1)
                            Spacer()
                            Text(x.status).font(.caption).foregroundStyle(.secondary)
                            Text(fmtDisk(mb: x.data_mb)).monospacedDigit().frame(width: 70, alignment: .trailing)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                }
            }
        } else {
            LoadingSkeleton(title: L("Revisando bases de datos"))
        }
    }

    // MARK: ports

    @ViewBuilder private var portsView: some View {
        if let list = ports?.ports {
            let open = list.filter(\.exposed).count
            Text("\(list.count) puertos abiertos. \(open) se pueden alcanzar desde tu red (wifi, oficina); el resto solo desde este Mac.")
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(list) { p in
                    HStack(spacing: 10) {
                        Text(String(p.port)).font(.callout.monospacedDigit().weight(.semibold)).frame(width: 64, alignment: .trailing)
                        Label(p.exposed ? "red" : "solo este Mac", systemImage: p.exposed ? "wifi" : "laptopcomputer")
                            .font(.caption).foregroundStyle(p.exposed ? .orange : .secondary).frame(width: 110, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.container.map { L("Docker · \($0)") } ?? (p.label ?? p.process)).lineLimit(1)
                            if let proj = p.project { Text(proj).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if let s = p.session {
                            if s.closed == true { Chip(text: L("de una sesión cerrada"), color: .orange) }
                            else { Chip(text: L("sesión de IA · \((s.project ?? "").components(separatedBy: "/").last ?? "")"), color: .indigo) }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    if p.id != list.last?.id { Divider() }
                }
            }
            .background(.background.secondary, in: .rect(cornerRadius: 12))
        } else {
            LoadingSkeleton(title: L("Revisando puertos"))
        }
    }

    // MARK: worktrees

    @ViewBuilder private var worktreesView: some View {
        if let w = worktrees {
            Text("Copias de trabajo de git (worktrees): carpetas extra de un mismo repositorio, que los agentes de IA crean para trabajar en paralelo. Ocupan \(fmtDisk(mb: w.total_mb)). Quitar una borra la carpeta, no la rama ni tus commits.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let note { Label(note, systemImage: "info.circle").font(.callout) }
            ForEach(usageClasses, id: \.key) { cls in
                let rows = w.worktrees.filter { $0.class == cls.key }
                if !rows.isEmpty {
                    GroupBlock(title: cls.title, color: cls.color, hint: cls.hint, count: rows.count,
                               extra: fmtDisk(mb: rows.reduce(0) { $0 + ($1.size_mb ?? 0) })) {
                        ForEach(rows) { t in
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.triangle.branch").foregroundStyle(cls.color).frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name).font(.callout.weight(.medium)).lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text("\(t.repo) · \(ago(t.last_activity))").font(.caption).foregroundStyle(.secondary)
                                        if t.in_use { Chip(text: L("en uso"), color: .green) }
                                        if t.merged { Chip(text: L("rama ya integrada"), color: .teal) }
                                        if t.dirty > 0 { Chip(text: L("\(t.dirty) cambios sin guardar"), color: .orange) }
                                        if !t.test_dbs.isEmpty { Chip(text: L("\(t.test_dbs.count) bases de prueba"), color: .gray) }
                                    }
                                }
                                Spacer()
                                Text(size(t.size_mb)).monospacedDigit()
                                Button("Quitar…") { removing = t }.disabled(!t.removable)
                                    .help(t.removable ? "Borra la carpeta de esta copia de trabajo" : "Tiene cambios sin guardar o la usa una sesión")
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                    }
                }
            }
        } else {
            LoadingSkeleton(title: L("Revisando copias de trabajo"))
        }
    }

    private func removeWorktree(_ t: ExWorktree) async {
        let root = store.root
        let reply = await Task.detached { Store.run(root, ["worktree-remove", t.repo_path, t.path]) }.value
        let res = reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        note = (res["ok"] as? Bool == true) ? L("Se quitó \(t.name) (\(size(t.size_mb))).") : L("Git no lo quitó: \(res["message"] as? String ?? res["error"] as? String ?? "error")")
        await data.load(.worktrees, force: true)
    }

    // MARK: docker

    /// Running first, then by compose project and name.
    private func sortedContainers(_ list: [ExContainer]) -> [ExContainer] {
        list.sorted { a, b in
            let ra = a.state == "running", rb = b.state == "running"
            if ra != rb { return ra }
            let pa = a.project ?? "~", pb = b.project ?? "~"
            if pa != pb { return pa < pb }
            return a.name < b.name
        }
    }

    @ViewBuilder private var dockerView: some View {
        if let d = docker {
            if !d.running {
                Card { Label("Docker no está abierto. Ábrelo para ver sus contenedores, imágenes y volúmenes.", systemImage: "shippingbox") }
            } else {
                if let r = d.reclaimable {
                    HStack(spacing: 26) {
                        Stat(value: d.disk_mb.map { fmtDisk(mb: $0) } ?? "?", label: L("disco de Docker"))
                        Stat(value: "\(d.containers?.filter { $0.state == "running" }.count ?? 0)", label: L("contenedores encendidos"))
                        Stat(value: "\(r.stopped_containers)", label: L("parados"))
                        Stat(value: fmtDisk(mb: r.orphan_volumes_mb), label: L("volúmenes huérfanos"), color: r.orphan_volumes_mb > 0 ? .orange : .primary)
                        Stat(value: fmtDisk(mb: r.unused_images_mb), label: L("imágenes sin uso"))
                        Spacer()
                    }
                    .padding(16).background(.background.secondary, in: .rect(cornerRadius: DS.Radius.card))
                }
                GroupBlock(title: L("Contenedores"), color: .blue, hint: L("Agrupados por proyecto (docker compose)"), count: d.containers?.count ?? 0, extra: "") {
                    ForEach(sortedContainers(d.containers ?? [])) { c in
                        HStack(spacing: 10) {
                            Circle().fill(c.state == "running" ? Color.green : .gray).frame(width: 8, height: 8).frame(width: 22)
                            Image(systemName: c.is_db ? "cylinder.split.1x2" : "shippingbox").foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(c.name).lineLimit(1)
                                Text(c.image).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let p = c.project { Chip(text: p, color: .blue) }
                            Text(c.status).font(.caption).foregroundStyle(.secondary).frame(width: 170, alignment: .trailing)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                }
                GroupBlock(title: L("Volúmenes (datos)"), color: .teal, hint: L("Los huérfanos no los usa ningún contenedor"), count: d.volumes?.count ?? 0,
                           extra: fmtDisk(mb: Int((d.volumes ?? []).reduce(0) { $0 + $1.size_mb }))) {
                    ForEach((d.volumes ?? []).sorted { $0.size_mb > $1.size_mb }) { v in
                        HStack(spacing: 10) {
                            Image(systemName: "externaldrive").foregroundStyle(v.orphan ? .orange : .secondary).frame(width: 22)
                            VStack(alignment: .leading) {
                                Text(v.anonymous ? L("Volumen anónimo \(v.name.prefix(12))…") : v.name).lineLimit(1)
                                Text(v.orphan ? "Sin contenedor · creado \(ago(v.created))" : "Usado por \(v.used_by.joined(separator: ", "))")
                                    .font(.caption).foregroundStyle(v.orphan ? .orange : .secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(fmtDisk(mb: Int(v.size_mb))).monospacedDigit()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                }
                let unused = (d.images ?? []).filter { $0.containers == 0 }
                if !unused.isEmpty {
                    GroupBlock(title: L("Imágenes sin contenedor"), color: .gray, hint: L("Se pueden borrar; se vuelven a descargar si hacen falta"), count: unused.count,
                               extra: fmtDisk(mb: Int(unused.reduce(0) { $0 + $1.unique_mb }))) {
                        ForEach(unused) { i in
                            HStack { Text(i.name).lineLimit(1); Spacer(); Text(fmtDisk(mb: Int(i.unique_mb))).monospacedDigit() }
                                .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                    }
                }
            }
        } else {
            LoadingSkeleton(title: L("Revisando Docker"))
        }
    }
}

/// A titled group with a colored dot, count, summary and rows on one rounded background.
struct GroupBlock<Content: View>: View {
    let title: String; let color: Color; let hint: String; let count: Int; let extra: String
    @ViewBuilder var content: Content
    @State private var open = true
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Circle().fill(color).frame(width: 9, height: 9)
                    Text(title).font(.subheadline.weight(.semibold))
                    Text("\(count)").foregroundStyle(.secondary)
                    if !extra.isEmpty { Text("· \(extra)").foregroundStyle(.secondary) }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                    Spacer()
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(spacing: 0) { content }
                    .padding(.vertical, 4)
                    .background(.background.secondary, in: .rect(cornerRadius: 12))
                    .transition(.opacity)
            }
        }
    }
}

struct ProjectRow: View {
    let p: ExProject
    let color: Color
    @State private var hover = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill").foregroundStyle(color.opacity(0.8)).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name).font(.callout.weight(.medium)).lineLimit(1)
                    Text(p.branch).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(ago(p.last_activity)).font(.caption).foregroundStyle(.secondary)
                    if !p.running.isEmpty { Chip(text: "▶︎ \(p.running.first!)", color: .green) }
                    if p.ai_sessions > 0 { Chip(text: L("\(p.ai_sessions) IA"), color: .purple) }
                    if p.ai_spend_7d >= 1 { Chip(text: L("IA 7 d \(fmtUSD(p.ai_spend_7d))"), color: .purple) }
                    if p.dirty > 0 { Chip(text: L("\(p.dirty) cambios sin guardar"), color: .orange) }
                    if p.worktrees > 0 { Chip(text: L("\(p.worktrees) copias de trabajo"), color: .gray) }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(fmtDisk(mb: p.total_mb)).monospacedDigit()
                if p.regenerable_mb > 0 {
                    Text("\(fmtDisk(mb: p.regenerable_mb)) se recrean solos").font(.caption).foregroundStyle(.secondary)
                }
            }
            if hover {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: p.path)) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("Abrir en Finder")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(hover ? Color.primary.opacity(0.04) : .clear)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}
