import Charts
import SwiftUI

// MARK: - Building blocks

struct Card<Content: View>: View {
    var title: String? = nil
    var subtitle: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.headline) }
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            content
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.card))
    }
}

/// Status mark for tiles and meters: a shape as well as a color (readable without color), spoken by VoiceOver.
struct StatusMark: View {
    let level: Level
    var body: some View {
        Image(systemName: level == .ok ? "circle.fill" : level.symbol)
            .font(.system(size: level == .ok ? 8 : 11, weight: .semibold))
            .foregroundStyle(level.color)
            .accessibilityLabel(L("Estado: ") + [L("bien"), L("exigido"), L("en riesgo")][level.rawValue])
    }
}

/// A row of stats that wraps into a grid when the width can't hold it (never splits words).
struct StatRow<Content: View>: View {
    var spacing: CGFloat = DS.Space.xl
    @ViewBuilder var content: Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: spacing) { content }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: DS.Space.m, alignment: .topLeading)],
                      alignment: .leading, spacing: DS.Space.m) { content }
        }
    }
}

struct Meter: View {
    let title: String
    let icon: String
    let value: String
    let fraction: Double   // 0…1, how "full"
    let level: Level
    let explain: String
    var body: some View {
        Card {
            HStack {
                Label(title, systemImage: icon).font(DS.Typo.section).lineLimit(1)
                Spacer()
                StatusMark(level: level)
            }
            Text(value).font(DS.Typo.metric).lineLimit(1).minimumScaleFactor(0.8)
            ProgressView(value: min(max(fraction, 0), 1)).tint(level.color)
            Text(explain).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: .capsule)
            .foregroundStyle(color)
    }
}

func memoryLevel(_ h: Health) -> Level { h.memoryLevel }

/// Work waiting for the processor per core (1-min load average / cores): above 1 there is more
/// work than it can do at once. One definition for the banner, the tiles, the meter and the menu bar.
func cpuLoad(_ h: Health) -> Double { h.load / Double(max(h.cpu.cores, 1)) }
func cpuLevel(_ h: Health) -> Level { h.cpuLevel }
func cpuState(_ h: Health) -> String {
    let r = cpuLoad(h)
    return r > 1.3 ? L("saturado") : (r > 0.7 ? L("ocupado") : L("tranquilo"))
}
/// "Velocidad": memory and processor together, so the tile never says "Bien" while the banner says
/// the processor is saturated.
func speedLevel(_ h: Health) -> Level { max(memoryLevel(h), cpuLevel(h)) }

struct StatusBanner: View {
    let status: Status
    var action: PrimaryAction? = nil
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: DS.Space.l) {
                summary
                Spacer(minLength: DS.Space.l)
                button
            }
            VStack(alignment: .leading, spacing: DS.Space.m) {
                summary
                button
            }
        }
        .padding(DS.Space.l + DS.Space.xs)
        .background(status.level.color.opacity(0.10), in: .rect(cornerRadius: DS.Radius.banner))
    }
}

extension StatusBanner {
    private var summary: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            Image(systemName: status.level.symbol)
                .font(.title).foregroundStyle(status.level.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(status.title).font(.title2.weight(.semibold))
                if status.reasons.isEmpty {
                    Text("Memoria, procesador y disco están bien. Macman te avisará si algo cambia.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(status.reasons, id: \.self) { r in
                        Label(r, systemImage: "circle.fill").labelStyle(BulletStyle()).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private var button: some View {
        if let action {
            Button(action: action.run) { Label(action.title, systemImage: action.icon) }
                .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
        }
    }
}

struct BulletStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 5))
            configuration.title
        }
    }
}

struct HistoryCard: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: L("Memoria disponible, últimas 3 horas"),
             subtitle: L("Si baja mucho, el Mac empieza a ir lento.")) {
            if let pts = store.full?.history, pts.count > 1 {
                HistoryChart(pts: pts).equatable()
            } else {
                Text("Aún no hay suficiente historial.").foregroundStyle(.secondary).frame(height: 160)
            }
        }
    }
}

/// On its own, so the memory and CPU readings of every 5 s do not draw the chart again.
private struct HistoryChart: View, Equatable {
    let pts: [HistPoint]
    var body: some View {
        Chart(pts) { p in
            AreaMark(x: .value("Hora", p.date), y: .value("Libre", p.avail))
                .foregroundStyle(.blue.opacity(0.15))
            LineMark(x: .value("Hora", p.date), y: .value("Libre", p.avail))
                .foregroundStyle(.blue)
        }
        .chartYScale(domain: 0...100)
        .chartYAxis { AxisMarks(values: [0, 25, 50, 75, 100]) { v in
            AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") }
        } }
        .chartXAxis {
            AxisMarks(values: .stride(by: .minute, count: 30)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .frame(height: 160)
    }
}

struct TopAppsCard: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: L("Lo que más memoria usa"), subtitle: L("Cerrar lo que no uses libera memoria al instante.")) {
            let top = Array(store.apps.prefix(5))
            let maxMB = Double(top.first?.memory_mb ?? 1)
            ForEach(top) { a in
                HStack(spacing: 10) {
                    AppIcon(app: a.app, bundle: a.bundle, size: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(friendlyApp(a.app)).lineLimit(1)
                            Spacer()
                            Text(fmtMem(a.memory_mb)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        ProgressView(value: Double(a.memory_mb) / maxMB).tint(Color.accentColor)
                    }
                }
            }
        }
    }
}

/// The real icon of the app (read from its installed bundle, like Activity Monitor does — no
/// third-party logos shipped with Macman), or a colored system symbol for things that are not apps.
struct AppIcon: View {
    let app: String
    let bundle: String?
    var size: CGFloat = 22

    private static var cache: [String: NSImage] = [:]

    private static let bundleFallback: [String: [String]] = [
        "VM (Docker / Claude Desktop)": ["/Applications/Docker.app"],
        "Claude Code (sesiones)": ["/Applications/Claude.app"],
    ]
    private static let symbols: [String: (String, Color)] = [
        "Node / Bun": ("hexagon.fill", .green),
        "Ruby / Rails": ("diamond.fill", .red),
        "Postgres": ("cylinder.split.1x2.fill", .blue),
        "Tailwind watcher": ("wind", .teal),
        "WindowServer": ("macwindow", .gray),
        "Claude Code (sesiones)": ("sparkle", .orange),
        "VM (Docker / Claude Desktop)": ("shippingbox.fill", .blue),
    ]

    private var image: NSImage? {
        let candidates = [bundle].compactMap { $0 } + (AppIcon.bundleFallback[app] ?? []) + ["/Applications/\(app).app"]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            if let img = AppIcon.cache[path] { return img }
            let img = NSWorkspace.shared.icon(forFile: path)
            AppIcon.cache[path] = img
            return img
        }
        return nil
    }

    var body: some View {
        if let img = image {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            let (name, color) = AppIcon.symbols[app] ?? ("gearshape.fill", .gray)
            Image(systemName: name)
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .background(color.opacity(0.15), in: .rect(cornerRadius: size * 0.25))
        }
    }
}

func friendlyApp(_ name: String) -> String {
    switch name {
    case "VM (Docker / Claude Desktop)": return L("Docker (máquina virtual)")
    case "Claude Code (sesiones)": return "Claude Code"
    case "Node / Bun": return L("Node.js (servidores y herramientas)")
    case "Ruby / Rails": return "Ruby on Rails"
    default: return name
    }
}

struct AgentsSummaryCard: View {
    let agents: Agents
    var body: some View {
        let mem = agents.sessions.reduce(0) { $0 + $1.totalMemMB }
        let idle = agents.sessions.filter(\.isIdle).count
        Card(title: L("Sesiones de IA")) {
            HStack(spacing: 28) {
                Stat(value: "\(agents.sessions.count)", label: L("abiertas"))
                Stat(value: "\(agents.sessions.filter(\.isWorking).count)", label: L("trabajando"))
                Stat(value: "\(idle)", label: L("inactivas"), color: idle > 0 ? .orange : .primary)
                Stat(value: fmtMem(mem), label: L("de memoria"))
                Stat(value: fmtUSD(agents.claude["5h"]?.usd ?? 0), label: L("últimas 5 h*"))
            }
            if idle > 0 {
                Text("Cerrar las sesiones inactivas libera memoria sin perder nada: se pueden retomar después.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct Stat: View {
    let value: String
    let label: String
    var color: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(DS.Typo.metric).foregroundStyle(color)
                .lineLimit(1).fixedSize()
            Text(label).font(DS.Typo.meta).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - AI sessions

// MARK: - Accounts & spend

/// One card per AI account: identity, plan limits, API-equivalent spend and session actions.
struct AccountCard: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var auth: AccountsStore
    let key: String

    var body: some View {
        let id = store.identity(key)
        let info = store.full?.agents.limits?.accounts?[key]
        let spend = store.full?.agents.accounts[key]
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AccountAvatar(id: id, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(id.name).font(.headline).lineLimit(1)
                        if let p = id.plan { Chip(text: p, color: id.color) }
                    }
                    Text(id.email ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if auth.inProgress == key {
                    ProgressView().controlSize(.small)
                    Button("Cancelar") { auth.cancelSignIn() }.controlSize(.small)
                } else {
                    Menu {
                        Button(info?.loggedIn == false ? "Iniciar sesión" : "Renovar sesión") {
                            auth.signIn(key, email: id.email) { Task { await store.refreshLimits() } }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            if info?.loggedIn == false || info?.status == "expired" {
                HStack {
                    Label(info?.status == "expired" ? "Sesión vencida" : "Sin sesión iniciada", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(.orange)
                    Spacer()
                    if auth.inProgress != key {
                        Button("Iniciar sesión") { auth.signIn(key, email: id.email) { Task { await store.refreshLimits() } } }
                            .buttonStyle(.borderedProminent)
                    }
                }
                Text("Hasta que inicies sesión no se puede usar en el chat ni ver sus límites.").font(.caption).foregroundStyle(.secondary)
            } else if let w = info?.windows {
                ForEach([("five_hour", L("5 horas")), ("seven_day", L("Semana"))], id: \.0) { k, label in
                    if let win = w[k] { LimitBar(label: label, window: win) }
                }
            } else if id.isCodex {
                Text("Sesión activa. Codex aún no informó sus límites.").font(.caption).foregroundStyle(.secondary)
            }
            if let spend {
                Divider()
                HStack(spacing: 18) {
                    Stat(value: fmtUSD(spend["5h"]?.usd ?? 0), label: "5 h*")
                    Stat(value: fmtUSD(spend["24h"]?.usd ?? 0), label: "24 h*")
                    Stat(value: fmtUSD(spend["7d"]?.usd ?? 0), label: L("7 días*"))
                }
            }
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.card))
        .overlay(alignment: .top) { id.color.frame(height: 3).clipShape(.rect(cornerRadius: 2)).padding(.horizontal, 14) }
    }
}

struct LimitBar: View {
    let label: String
    let window: LimitWindow
    var body: some View {
        let lvl: Level = window.used_pct >= 90 ? .danger : (window.used_pct >= 70 ? .busy : .ok)
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.callout)
                Spacer()
                Text("\(window.used_pct)%").font(.callout.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(lvl == .ok ? Color.primary : lvl.color)
            }
            ProgressView(value: Double(min(window.used_pct, 100)) / 100).tint(lvl.color)
            Text("Se reinicia \(fmtReset(window.resets_at))").font(DS.Typo.tiny).foregroundStyle(.secondary)
            if let eta = window.eta, eta > Date().timeIntervalSince1970, eta < (window.resets_at ?? .infinity) {
                Text("A este ritmo se agota \(fmtReset(eta))").font(DS.Typo.tiny).foregroundStyle(.orange)
            }
        }
    }
}

struct SpendView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var auth: AccountsStore
    @State private var showAllProjects = false
    @State private var newName = ""
    @State private var adding = false
    @State private var addingCodex = false

    /// Accounts sorted by urgency: the one closest to any limit first.
    var accountKeys: [String] {
        let lim = store.full?.agents.limits?.accounts ?? [:]
        let keys = Set(lim.keys).union(store.full?.agents.accounts.keys ?? [:].keys)
        func worst(_ k: String) -> Int { (lim[k]?.windows ?? [:]).values.map(\.used_pct).max() ?? 0 }
        return keys.sorted { worst($0) != worst($1) ? worst($0) > worst($1) : $0 < $1 }
    }

    var body: some View {
        if let f = store.full {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Tus cuentas de IA").font(.title3.weight(.semibold))
                    Spacer()
                    if let c = f.agents.limits?.checked {
                        Text("Límites consultados \(relative(c))").font(.caption).foregroundStyle(.secondary)
                    }
                    Button(store.busyAction ? "Consultando…" : "Actualizar") { Task { await store.refreshLimits() } }
                        .disabled(store.busyAction)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 14)], spacing: 14) {
                    ForEach(accountKeys, id: \.self) { AccountCard(key: $0) }
                }
                HStack {
                    if adding {
                        Text(addingCodex ? "Nueva cuenta de ChatGPT:" : "Nueva cuenta de Claude:").font(.callout)
                        TextField("Nombre corto (ej. trabajo)", text: $newName).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                        Button("Crear e iniciar sesión") {
                            auth.addAccount(codex: addingCodex, newName) { Task { await store.refreshLimits() } }
                            adding = false; newName = ""
                        }
                        Button("Cancelar") { adding = false }
                    } else {
                        Menu {
                            Button("Claude") { addingCodex = false; adding = true }
                            Button("ChatGPT (Codex)") { addingCodex = true; adding = true }
                        } label: { Label("Agregar cuenta", systemImage: "plus") }
                        .fixedSize()
                    }
                    if let m = auth.message { Text(m).font(.caption).foregroundStyle(.secondary) }
                }

                let total7 = f.spend_by_day.reduce(0) { $0 + $1.usd }
                Card(title: L("Gasto por día"), subtitle: L("Últimos 7 días: \(fmtUSD(total7)) · promedio \(fmtUSD(total7 / Double(max(f.spend_by_day.count, 1)))) por día")) {
                    Chart(f.spend_day_account) { d in
                        BarMark(x: .value("Día", shortDay(d.day)), y: .value("USD", d.usd))
                            .foregroundStyle(by: .value("Cuenta", store.identity(d.account).name))
                    }
                    .chartForegroundStyleScale(domain: accountKeys.map { store.identity($0).name },
                                               range: accountKeys.map { store.identity($0).color })
                    .chartLegend(position: .top, alignment: .leading)
                    .frame(height: 210)
                }

                Card(title: L("Gasto por proyecto (7 días)")) {
                    let rows = showAllProjects ? f.spend_by_project : Array(f.spend_by_project.prefix(6))
                    let maxUSD = f.spend_by_project.first?.usd ?? 1
                    ForEach(rows) { p in
                        HStack(spacing: 10) {
                            HStack(spacing: -4) {
                                ForEach((p.accounts ?? []).prefix(3), id: \.self) { a in
                                    Circle().fill(store.identity(a).color).frame(width: 10, height: 10)
                                        .overlay(Circle().stroke(.background, lineWidth: 1.5))
                                }
                            }
                            .frame(width: 26, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(p.project).lineLimit(1)
                                    Spacer()
                                    Text(fmtUSD(p.usd)).monospacedDigit().foregroundStyle(.secondary)
                                }.font(.callout)
                                ProgressView(value: p.usd / max(maxUSD, 0.01))
                                    .tint(store.identity(p.accounts?.first ?? "").color)
                            }
                        }
                    }
                    if f.spend_by_project.count > 6 {
                        Button(showAllProjects ? "Ver menos" : "Ver los \(f.spend_by_project.count) proyectos") { showAllProjects.toggle() }
                            .buttonStyle(.link)
                    }
                }

                Text("* Gasto equivalente a precio de la API. Con un plan de suscripción no es lo que pagas: sirve para comparar cuentas y proyectos y ver si el plan compensa. Los porcentajes de límite sí son los reales de tu plan.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            ProgressView("Calculando…").frame(maxWidth: .infinity, minHeight: 200)
        }
    }
}

func shortDay(_ d: String) -> String {
    guard let date = DayFormat.read.date(from: d) else { return d }
    return DayFormat.short.string(from: date)
}

/// Made once: the charts ask for every bar, and a formatter is the slow part.
private enum DayFormat {
    static let read: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    static let short: DateFormatter = { let f = DateFormatter(); f.locale = L10n.locale; f.dateFormat = "EEE d"; return f }()
}

func relative(_ ts: Double) -> String {
    let f = RelativeDateTimeFormatter()
    f.locale = L10n.locale
    f.unitsStyle = .full
    return f.localizedString(for: Date(timeIntervalSince1970: ts), relativeTo: Date())
}

// MARK: - Menu bar

struct MenuBarView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var alerts = AlertCenter.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let h = store.health, let st = store.status {
                HStack {
                    Image(systemName: st.level.symbol).foregroundStyle(st.level.color).font(.title2)
                    Text(st.title).font(.headline)
                }
                if let r = st.reasons.first { Text(r).font(.caption).foregroundStyle(.secondary) }
                PausedStrip()
                // memory and disk already show live below: only what the meters can't tell
                ForEach(alerts.active.filter { $0.topic != "mem" && $0.topic != "disk" }.prefix(2)) { a in
                    Button { openMain(); Router.shared.openAlerts(focus: a.ts) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: a.category.icon).foregroundStyle(a.uiLevel.color).accessibilityHidden(true)
                            Text(a.title).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(relative(a.ts)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .font(.caption).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(a.message)
                }
                Divider()
                row(L("Memoria"), h.memoryUsedText, h.memoryFraction, memoryLevel(h))
                row(L("Procesador"), h.cpu.used_pct.map { "\(Int($0.rounded()))%" } ?? cpuState(h).capitalized, h.cpu.used_pct.map { $0 / 100 } ?? cpuLoad(h), cpuLevel(h))
                row(L("Disco"), L("\(fmtDisk(h.disk_gb.free)) libres"), 1 - h.disk_gb.free / max(h.disk_gb.total, 1), h.diskLevel)
                if let a = store.full?.agents {
                    Divider()
                    HStack {
                        Label("IA: \(a.sessions.count) sesiones", systemImage: "sparkles")
                        Spacer()
                        let idle = a.sessions.filter(\.isIdle).count
                        if idle > 0 { Text("\(idle) inactivas").foregroundStyle(.orange) }
                    }.font(.callout)
                    Text("Últimas 5 h: \(fmtUSD(a.claude["5h"]?.usd ?? 0)) equivalentes API").font(.caption).foregroundStyle(.secondary)
                    if let accs = a.limits?.accounts {
                        ForEach(accs.keys.sorted(), id: \.self) { k in
                            if let w = accs[k]?.windows {
                                let five = w["five_hour"]?.usedNow ?? 0, week = w["seven_day"]?.usedNow ?? 0
                                HStack {
                                    Text(store.identity(k).name).font(.caption)
                                    if accs.count > 1, a.limits?.best?.key == k { Chip(text: L("más margen"), color: .green) }
                                    Spacer()
                                    Text("5 h \(five)% · semana \(week)%").font(.caption).monospacedDigit()
                                        .foregroundStyle(max(five, week) >= 90 ? .red : (max(five, week) >= 70 ? .orange : .secondary))
                                }
                            }
                        }
                        if let old = a.limits?.ageText { Text("Límites: \(old)").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if let app = store.apps.first {
                    HStack {
                        Text("Lo que más usa: \(friendlyApp(app.app)) (\(fmtMem(app.memory_mb)))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        // closing needs the user's click and the confirmation in the main window
                        if memoryLevel(h) > .ok, topQuittableApp(store.apps)?.app == app.app {
                            Button("Cerrar…") { openMain(); Router.shared.pendingQuit = true }
                                .controlSize(.small)
                        }
                    }
                }
            } else {
                ProgressView("Revisando…")
            }
            Divider()
            HStack {
                Button("Abrir Macman") { openMain() }
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button("Salir") { NSApp.terminate(nil) }
                    .help("Cierra la app y quita este icono. El vigilante sigue cuidando el Mac.")
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { store.refreshFast() }     // in the background only health is kept fresh
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func row(_ title: String, _ value: String, _ fraction: Double, _ level: Level) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text(value).monospacedDigit().foregroundStyle(.secondary)
            }.font(.callout)
            ProgressView(value: min(max(fraction, 0), 1)).tint(level.color)
        }
    }
}
