import Charts
import SwiftUI

// "Espacio": what uses the disk by category (bin/space.py), what kind of data each one is, and how
// to free it — a safe cleanup with a per-category preview, or the assistant for everything else.

struct SpaceCategory: Decodable, Identifiable {
    let key: String; let label: String; let kind: String; let mb: Int; let how: String; let action: String?
    var id: String { key }
}
struct SpaceData: Decodable {
    struct Dev: Decodable { let idle_regenerable_mb: Int; let idle_projects: Int }
    let total_mb: Int; let free_mb: Int; let used_mb: Int; let categories: [SpaceCategory]
    let regenerable_mb: Int; let dev: Dev?; let measured: Double
    let locked: [String]?     // categories skipped for lack of Full Disk Access
    let reclaimable_mb: Int?  // what the cleanup would really free now
    let stale: Bool?          // an old measurement, shown while the new one runs
    let refreshing: Bool?
}
struct CleanCategory: Decodable, Identifiable { let key: String; let label: String; let mb: Int; let items: Int; let examples: [String]; var id: String { key } }
struct CleanPlan: Decodable {
    let mb: Int; let items: Int; let categories: [CleanCategory]
    /// What the cleaning sheet comes with ticked: dependencies are only deleted if the user asks.
    var safe: [CleanCategory] { categories.filter { $0.mb > 0 && $0.key != "deps" } }
    var safeMB: Int { safe.reduce(0) { $0 + $1.mb } }
}

/// How much could be freed without losing anything, for the island. It only looks (a dry run).
/// It takes ~10 s, so it runs at most once per opening and what was measured is kept.
@MainActor @Observable
final class CleanEstimate {
    static let shared = CleanEstimate()
    private(set) var plan: CleanPlan?
    private(set) var running = false
    private(set) var failed = false
    @ObservationIgnored private var at = Date.distantPast

    func set(_ p: CleanPlan?) { plan = p; at = p == nil ? .distantPast : Date(); failed = false }

    func refresh(olderThan seconds: Double) {
        guard !running, Date().timeIntervalSince(at) > seconds else { return }
        running = true
        let root = Paths.root
        Task {
            let data = await Task.detached { Store.run(root, ["clean-preview"]) }.value
            running = false
            if Store.errorMessage(data) == nil, let data, let p = try? JSONDecoder().decode(CleanPlan.self, from: data) { set(p) } else { failed = true }
        }
    }
}

let kindStyle: [String: (label: String, color: Color)] = [
    "regenerable": (L("Se regenera (incluye proyectos activos)"), .teal),
    "dev-data": (L("Datos de desarrollo"), .indigo),
    "data": (L("Tus datos"), .blue),
    "apps": (L("Apps"), .gray),
    "system": ("macOS", Color(nsColor: .tertiaryLabelColor)),
    "swap": (L("Memoria en disco (swap)"), .orange),
    "unmeasured": (L("Sin medir"), Color(nsColor: .quaternaryLabelColor)),
]

struct SpaceView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var router = Router.shared
    private static var kept: SpaceData?          // shown at once when the user comes back, while it is read again
    @State private var data: SpaceData? = SpaceView.kept
    @State private var loading = false
    @State private var selected: String?
    @State private var plan: CleanPlan?
    @State private var chosen: Set<String> = []
    @State private var showPlan = false
    @State private var result: String?
    @State private var failed = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let d = data {
                if !(d.locked ?? []).isEmpty { DiskAccessCard(missing: d.locked ?? []) }
                overview(d)
                cleanCard(d)
                QuarantineCard()
                Card(title: L("Qué ocupa tu disco"), subtitle: L("Toca una categoría para ver cómo liberarla.")) {
                    ForEach(d.categories) { c in row(c, total: d.used_mb) }
                }
                HStack(spacing: DS.Space.s) {
                    Text("Medido \(relative(d.measured)).").font(.caption).foregroundStyle(.secondary)
                    if loading || d.refreshing == true {
                        ProgressView().controlSize(.mini)
                        Text("Midiendo de nuevo…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Medir ahora") { Task { await load(refresh: true) } }.buttonStyle(.link).font(.caption)
                    }
                }
                if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            } else if let error { LoadFailed(message: error) { Task { await load(refresh: false) } } } else {
                LoadingSkeleton(title: L("Midiendo el disco"), detail: L("La primera vez puede tardar unos minutos; después es al instante."), layout: .space)
            }
        }
        .task { await load(refresh: false) }
        // back from System Settings with Full Disk Access: measure what was locked
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !(data?.locked ?? []).isEmpty && DiskAccess.granted { Task { await load(refresh: true) } }
        }
        .onAppear { runTriggered() }
        .onChange(of: router.triggerClean) { _, _ in runTriggered() }
        .sheet(isPresented: $showPlan) { planSheet }
    }

    private func load(refresh: Bool) async {
        guard !loading else { return }     // measuring twice at once only makes both slower
        loading = true
        var r = await Store.read(SpaceData.self, [refresh ? "space-refresh" : "space"])
        // an old measurement comes back at once while the engine measures again: pick up the new one
        while case .success(let d) = r, d.refreshing == true, !Task.isCancelled {
            show(d)
            try? await Task.sleep(for: .seconds(10))
            if Task.isCancelled { break }
            r = await Store.read(SpaceData.self, ["space"])
        }
        loading = false
        switch r {
        case .success(let d): error = nil; show(d)
        case .failure(let e): error = e.message
        }
    }

    /// The bars move to a new measurement. The first one just appears: fading the whole screen in took
    /// ~1 s of CPU and 100 MB of graphics memory.
    private func show(_ d: SpaceData) {
        withAnimation(data == nil ? nil : .snappy) { data = d }
        Self.kept = d
    }

    private func runTriggered() {
        guard router.triggerClean else { return }
        router.triggerClean = false
        Task { await preview() }
    }

    // MARK: overview: donut + legend by kind

    private func overview(_ d: SpaceData) -> some View {
        let byKind = Dictionary(grouping: d.categories, by: \.kind).mapValues { $0.reduce(0) { $0 + $1.mb } }
        let slices = ["regenerable", "dev-data", "data", "apps", "system", "swap", "unmeasured"].compactMap { k in byKind[k].map { (k, $0) } } + [("free", d.free_mb)]
        return HStack(alignment: .center, spacing: 28) {
            Chart(slices, id: \.0) { k, mb in
                SectorMark(angle: .value("MB", mb), innerRadius: .ratio(0.64), angularInset: 1.2)
                    .foregroundStyle(k == "free" ? Color.secondary.opacity(0.15) : (kindStyle[k]?.color ?? .gray))
                    .cornerRadius(3)
            }
            .frame(width: 190, height: 190)
            .overlay {
                VStack(spacing: 0) {
                    Text(fmtDisk(mb: d.free_mb)).font(.title2.weight(.semibold)).monospacedDigit()
                    Text("libres").font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("\(fmtDisk(mb: d.used_mb)) usados de \(fmtDisk(mb: d.total_mb))").font(.headline)
                ForEach(slices.filter { $0.0 != "free" }, id: \.0) { k, mb in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(kindStyle[k]?.color ?? .gray).frame(width: 12, height: 12)
                        Text(kindStyle[k]?.label ?? k)
                        Spacer()
                        Text(fmtDisk(mb: mb)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            .frame(maxWidth: 340)
            Spacer()
        }
        .padding(20)
        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.banner))
    }

    private func cleanCard(_ d: SpaceData) -> some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "sparkles").font(.system(size: 26)).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 4) {
                    Text(d.reclaimable_mb.map { "Puedes liberar hasta \(fmtDisk(mb: $0)) ahora" } ?? "Liberar espacio de forma segura").font(.headline)
                    Text("Borra cachés y compilaciones viejas (las apps los vuelven a crear) y aparta en cuarentena los instaladores descargados, que puedes restaurar durante 7 días. No toca tus documentos, fotos ni proyectos.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let dev = d.dev, dev.idle_regenerable_mb > 1024 {
                        Text("Además, \(dev.idle_projects) proyectos sin uso reciente tienen \(fmtDisk(mb: dev.idle_regenerable_mb)) de dependencias que se pueden volver a instalar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let r = result {
                        Label(r, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(failed ? .orange : .green).font(.callout)
                    }
                }
                Spacer()
                Button(store.busyAction ? "Revisando…" : "Revisar qué se puede borrar") { Task { await preview() } }
                    .buttonStyle(.borderedProminent).disabled(store.busyAction)
            }
        }
    }

    private func preview() async {
        store.busyAction = true
        let root = store.root
        let data = await Task.detached { Store.run(root, ["clean-preview", "caches", "xcode", "pkg", "builds", "installers", "deps"]) }.value
        store.busyAction = false
        if let msg = Store.errorMessage(data) {
            failed = true
            result = L("No pude revisar el disco: \(msg)")
        } else if let data, let p = try? JSONDecoder().decode(CleanPlan.self, from: data) {
            plan = p
            chosen = Set(p.safe.map(\.key))
            CleanEstimate.shared.set(p)
            showPlan = true
        }
    }

    private var planSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("¿Qué quieres borrar?").font(.title2.weight(.semibold))
            Text("Marca lo que quieras liberar. Cachés y compilaciones se borran (se vuelven a crear solas); instaladores y dependencias van a la cuarentena 7 días por si los necesitas.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach((plan?.categories ?? []).filter { $0.mb > 0 || $0.items > 0 }) { c in
                Toggle(isOn: Binding(get: { chosen.contains(c.key) }, set: { if $0 { chosen.insert(c.key) } else { chosen.remove(c.key) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(c.label)
                            Spacer()
                            Text(fmtDisk(mb: c.mb)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if c.key == "deps" {
                            Text("Proyectos tendrán que reinstalar con npm/pnpm install.").font(.caption).foregroundStyle(.orange)
                        } else if !c.examples.isEmpty {
                            Text(c.examples.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
            let total = (plan?.categories ?? []).filter { chosen.contains($0.key) }.reduce(0) { $0 + $1.mb }
            HStack {
                Text("Liberarás unos \(fmtDisk(mb: total)).").font(.callout.weight(.medium))
                Spacer()
                Button("Cancelar") { showPlan = false }
                Button("Borrar") {
                    let cats = Array(chosen)
                    showPlan = false
                    Task {
                        store.busyAction = true
                        let root = store.root
                        let out = await Task.detached { Store.run(root, ["clean-run"] + cats) }.value
                        store.busyAction = false
                        CleanEstimate.shared.set(nil)       // what it said is no longer there
                        if let msg = Store.errorMessage(out) {
                            failed = true
                            result = L("La limpieza no terminó: \(msg)")
                        } else {
                            failed = false
                            result = (out.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String]] }?["output"]?.first) ?? L("Listo")
                        }
                        store.refreshFast()
                        await load(refresh: true)
                    }
                }
                .buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
            }
        }
        .padding(24)
        .frame(minWidth: 480, idealWidth: 560)
    }

    // MARK: category rows

    @ViewBuilder private func row(_ c: SpaceCategory, total: Int) -> some View {
        let style = kindStyle[c.kind] ?? ("", .gray)
        let open = selected == c.key
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3).fill(style.color).frame(width: 10, height: 10)
                Text(c.label).font(.callout.weight(.medium))
                Chip(text: style.label, color: style.color)
                Spacer()
                Text(fmtDisk(mb: c.mb)).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
            }
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 2).fill(style.color.opacity(0.7))
                    .frame(width: max(2, g.size.width * CGFloat(c.mb) / CGFloat(max(total, 1))))
            }
            .frame(height: 4)
            if open {
                HStack(alignment: .top) {
                    Text(c.how).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if let a = c.action, a != "ask" {
                        Button("Liberar") { Task { await preview() } }
                    }
                    Button("Preguntar") {
                        router.pendingQuestion = L("En Espacio veo «\(c.label)» con \(fmtDisk(mb: c.mb)). ¿Qué hay ahí y cómo lo libero de forma segura?")
                        router.showChat = true
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { selected = open ? nil : c.key } }
    }
}


// MARK: - Quarantine (restorable for 7 days)

struct QBatch: Decodable, Identifiable {
    struct Item: Decodable { let orig: String; let mb: Int }
    let batch: String; let created: Double; let expires: Double; let items: [Item]; let mb: Int
    var id: String { batch }

    /// nil: the engine did not answer.
    static func all(root: String) async -> [QBatch]? {
        let data = await Task.detached { Store.run(root, ["quarantine-list"]) }.value
        return data.flatMap { try? JSONDecoder().decode([QBatch].self, from: $0) }?.filter { !$0.items.isEmpty }
    }
}

/// Next to an alert about the disk: what Macman set aside is still taking up space. Only there when it
/// would free something, and it asks first: afterwards nothing can be restored.
struct EmptyQuarantineButton: View {
    @EnvironmentObject var store: Store
    @State private var mb = 0
    @State private var asking = false
    @State private var error: String?

    var body: some View {
        HStack {        // not a Group: with nothing inside, a Group never runs its .task
            if mb >= 100 {
                Button("Vaciar la cuarentena (\(fmtDisk(mb: mb)))…") { asking = true }
                    .confirmationDialog("¿Borrar del todo lo que hay en la cuarentena?", isPresented: $asking) {
                        Button("Borrar \(fmtDisk(mb: mb))", role: .destructive) { Task { await purge() } }
                        Button("Cancelar", role: .cancel) {}
                    } message: {
                        Text("Son instaladores y dependencias que Macman apartó. Después no se podrán restaurar.")
                    }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .task { await load() }
    }

    private func load() async { mb = (await QBatch.all(root: store.root) ?? []).reduce(0) { $0 + $1.mb } }

    private func purge() async {
        let root = store.root
        let data = await Task.detached { Store.run(root, ["quarantine-purge"]) }.value
        error = Store.errorMessage(data).map { L("No se pudo: \($0)") }
        await load()
        store.refreshFast()
    }
}

struct QuarantineCard: View {
    @EnvironmentObject var store: Store
    @State private var loaded = false       // the first reading appears without moving the whole screen
    @State private var batches: [QBatch] = []
    @State private var message: String?
    @State private var failed = false
    @State private var working = false

    var body: some View {
        VStack(spacing: 0) {        // not a Group: with nothing inside, a Group never runs its .task
            if !batches.isEmpty {
                Card(title: L("Cuarentena"), subtitle: L("Instaladores y dependencias que Macman apartó en vez de borrar. Puedes restaurarlos durante 7 días; después se borran solos.")) {
                    ForEach(batches) { b in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(b.items.count) elementos · \(fmtDisk(mb: b.mb))").font(.callout.weight(.medium))
                                Text(b.items.prefix(3).map { ($0.orig as NSString).lastPathComponent }.joined(separator: ", ") +
                                     L(" · se borran del todo \(relative(b.expires))"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Restaurar") { Task { await act(["quarantine-restore", b.batch], L("Restaurado")) } }.disabled(working)
                            Button("Borrar ya") { Task { await act(["quarantine-purge", b.batch], L("Borrado: \(fmtDisk(mb: b.mb)) liberados")) } }.disabled(working)
                        }
                    }
                    if let message { Text(message).font(.caption).foregroundStyle(failed ? .orange : .green) }
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        if let b = await QBatch.all(root: store.root) { withAnimation(loaded ? .default : nil) { batches = b }; loaded = true }
    }

    private func act(_ args: [String], _ ok: String) async {
        working = true
        defer { working = false }
        let root = store.root
        let data = await Task.detached { Store.run(root, args) }.value
        if let msg = Store.errorMessage(data) {
            failed = true
            message = L("No se pudo: \(msg)")
        } else {
            failed = false
            // restore leaves in quarantine what would overwrite a file that is back in its place
            let skipped = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["skipped"] as? [Any])?.count ?? 0
            message = skipped > 0 ? ok + L(" (\(skipped) se quedaron en la cuarentena: ya existe un archivo con ese nombre)") : ok
        }
        await load()
        store.refreshFast()
    }
}
