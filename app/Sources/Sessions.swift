import SwiftUI

// Live list of AI coding sessions (Claude Code, Codex): status with animated indicators, per-session
// CPU/RAM sampled every 2 s (one `ps` call, aggregated over each session's process tree), transcript
// growth as "writing now", token rate between snapshots, and an expandable detail with context,
// launched processes, recommendations and actions.

struct LiveSample: Identifiable {
    let t: Date
    let cpu: Double
    let memMB: Double
    var id: Date { t }
}

/// One session's live numbers. Each row observes only its own series, so a tick redraws the
/// rows whose numbers changed instead of the whole list once per session.
@MainActor
final class LiveSeries: ObservableObject {
    @Published private(set) var samples: [LiveSample] = []
    @Published private(set) var writing = false                // transcript grew in the last tick
    @Published private(set) var tokensPerMin: Double = 0

    fileprivate func push(_ sample: LiveSample, limit: Int) {
        var a = samples
        a.append(sample)
        if a.count > limit { a.removeFirst(a.count - limit) }
        samples = a
    }
    fileprivate func setWriting(_ w: Bool) { if writing != w { writing = w } }
    fileprivate func setRate(_ r: Double) { if abs(tokensPerMin - r) >= 1 { tokensPerMin = r } }
}

/// Samples every session every 2 s while the Sessions screen is on a visible window. Not observed
/// by the list itself: rows observe their `LiveSeries`, the header only `totalCPU`.
@MainActor
final class LiveSampler: ObservableObject {
    @Published private(set) var totalCPU: Double = 0
    private var rows: [String: LiveSeries] = [:]               // by session id; pruned in update()
    private var lastSize: [String: UInt64] = [:]
    private var lastTokens: [String: (Int, Date)] = [:]
    private var timer: Timer?
    private var sessions: [Session] = []
    private let window = 150   // 5 minutes at 2 s

    func series(_ session: String) -> LiveSeries {
        if let r = rows[session] { return r }
        let r = LiveSeries()
        rows[session] = r
        return r
    }

    func start(_ sessions: [Session]) {
        update(sessions)
        guard timer == nil else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 0.3
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// New full snapshot: remember the process trees, derive token rates and forget sessions
    /// that ended (their series would otherwise pile up for as long as the app runs).
    func update(_ sessions: [Session]) {
        self.sessions = sessions
        let ids = Set(sessions.map(\.session))
        rows = rows.filter { ids.contains($0.key) }
        lastSize = lastSize.filter { ids.contains($0.key) }
        lastTokens = lastTokens.filter { ids.contains($0.key) }
        let now = Date()
        for s in sessions {
            if let (prev, at) = lastTokens[s.session], now.timeIntervalSince(at) > 5 {
                series(s.session).setRate(max(0, Double(s.tokens - prev)) / now.timeIntervalSince(at) * 60)
            }
            lastTokens[s.session] = (s.tokens, now)
        }
    }

    private var lastCPU: [Int: (cpuS: Double, at: Date)] = [:]

    /// The main window is on screen (not closed, minimized, hidden or fully covered).
    private var windowVisible: Bool {
        MainWindow.isVisible
    }

    /// Every 2 s: physical footprint and real CPU (difference of CPU time) of each session's
    /// process tree, via proc_pid_rusage — no `ps` process, no RSS double counting.
    private func tick() {
        guard windowVisible else { return }   // nobody is looking: skip the work and the redraws
        let snapshot = sessions
        let now = Date()
        var seen: [Int: (cpuS: Double, at: Date)] = [:]
        var total = 0.0
        for s in snapshot {
            var mem = 0.0, cpu = 0.0
            for pid in s.pids ?? [s.pid] {
                guard let st = ProcStats.sample(pid) else { continue }
                mem += st.memMB
                if let prev = lastCPU[pid] {
                    let dt = now.timeIntervalSince(prev.at)
                    if dt > 0.5 { cpu += max(0, st.cpuS - prev.cpuS) / dt * 100 }
                }
                seen[pid] = (st.cpuS, now)
            }
            total += cpu
            let row = series(s.session)
            row.push(LiveSample(t: now, cpu: cpu, memMB: mem), limit: window)
            if let t = s.transcript, let a = try? FileManager.default.attributesOfItem(atPath: t), let n = a[.size] as? UInt64 {
                row.setWriting((lastSize[s.session]).map { n > $0 } ?? false)
                lastSize[s.session] = n
            }
        }
        lastCPU = seen
        if total.rounded() != totalCPU.rounded() { totalCPU = total }
    }
}

enum SessionState: Int, CaseIterable {
    case working, waiting, paused, sleeping, remote
    var title: String { [L("Trabajando ahora"), L("Esperando tu respuesta"), L("En pausa"), L("Durmiendo"), L("Control remoto")][rawValue] }
    var color: Color { [Color.green, Color.blue, Color.yellow, Color.gray, Color.teal][rawValue] }
}

extension Session {
    var isPaused: Bool { status == "en pausa" }
    /// Waiting for an answer is never "sleeping", however long ago it asked.
    /// `claude remote-control`: it waits for the user's other devices.
    var isRemote: Bool { status == "control remoto" }
    var state: SessionState { isRemote ? .remote : isPaused ? .paused : (needs_input == true ? .waiting : (isWorking ? .working : (isIdle ? .sleeping : .waiting))) }
}

enum SessionAction: String { case pause, resume, close, closeAll = "close-all" }

enum SessionFilter: String, CaseIterable { case all = "Todas", working = "Activas", waiting = "En espera", sleeping = "Dormidas" }
enum SessionSort: String, CaseIterable { case activity = "Actividad", memory = "Memoria", cost = "Costo", age = "Antigüedad" }

struct SessionsView: View {
    @EnvironmentObject var store: Store
    // @State, not @StateObject: the list must not redraw on every sample (rows observe their own series)
    @State private var live = LiveSampler()
    @State private var filter: SessionFilter = .all
    @State private var sort: SessionSort = .activity
    @State private var expanded: String?
    @State private var stopTarget: Orphan?
    @State private var pending: (SessionAction, Session)?
    @State private var toast: String?

    var sessions: [Session] { store.full?.agents.sessions ?? [] }

    func sorted(_ list: [Session]) -> [Session] {
        switch sort {
        // the snapshot's CPU, not the 2 s samples: rows must not jump around while you read them
        case .activity: return list.sorted { ($0.cpu + $0.children_cpu) > ($1.cpu + $1.children_cpu) }
        case .memory: return list.sorted { $0.totalMemMB > $1.totalMemMB }
        case .cost: return list.sorted { $0.usd > $1.usd }
        case .age: return list.sorted { $0.age_s > $1.age_s }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            HStack {
                Picker("", selection: $filter) {
                    ForEach(SessionFilter.allCases, id: \.self) { Text(L10n.text($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 380)
                Spacer()
                Picker("Ordenar", selection: $sort) {
                    ForEach(SessionSort.allCases, id: \.self) { Text(L10n.text($0.rawValue)).tag($0) }
                }
                .frame(maxWidth: 200)
            }
            ForEach(SessionState.allCases, id: \.self) { st in
                let rows = sorted(sessions.filter { $0.state == st })
                if !rows.isEmpty && (filter == .all || filter.rawValue == ["Activas", "En espera", "En espera", "Dormidas", ""][st.rawValue]) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            StatusDot(state: st, size: 8)
                            Text(st.title).font(.subheadline.weight(.semibold))
                            Text("\(rows.count)").font(.subheadline).foregroundStyle(.secondary)
                            if st == .sleeping {
                                let mb = rows.reduce(0) { $0 + $1.totalMemMB }
                                Text("· retienen \(fmtMem(mb))").font(.subheadline).foregroundStyle(.secondary)
                                Spacer()
                                if rows.contains(where: { !$0.isCodex && $0.idle_s >= 3 * 3600 }) {
                                    Button("Cerrar sesiones dormidas…") { Router.shared.showCloseIdle = true }
                                        .controlSize(.small)
                                }
                            }
                        }
                        .padding(.bottom, 8)
                        VStack(spacing: 0) {
                            ForEach(rows) { s in
                                SessionRow(s: s, live: live.series(s.session), expanded: expanded == s.session, act: { pending = ($0, s) }) {
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                        expanded = expanded == s.session ? nil : s.session
                                    }
                                }
                                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                                if s.id != rows.last?.id { Divider().padding(.leading, 56) }
                            }
                        }
                        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.card))
                    }
                }
            }
            if let orphans = store.full?.agents.orphans, !orphans.isEmpty { orphanList(orphans) }
            Text("Actividad en vivo cada 2 s (CPU y memoria de la sesión y todo lo que lanzó). * Costo equivalente a precio de la API.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: sessions.map { "\($0.session)\($0.status)" })
        .onAppear { live.start(sessions) }
        .onDisappear { live.stop() }
        .onChange(of: sessions.map(\.session)) { _, _ in live.update(sessions) }
        .onChange(of: store.full?.agents.sessions.map(\.tokens)) { _, _ in live.update(sessions) }
        .confirmationDialog(pendingTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { p in
            Button(pendingButton(p.0)) { Task { await run(p.0, p.1) } }
            Button("Cancelar", role: .cancel) {}
        } message: { p in Text(pendingMessage(p.0, p.1)) }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast).font(.callout).padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule).padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .confirmationDialog("¿Detener los programas de \(stopTarget?.project ?? "")?",
                            isPresented: Binding(get: { stopTarget != nil }, set: { if !$0 { stopTarget = nil } }),
                            presenting: stopTarget) { o in
            Button("Detener \(o.pids.count) procesos") { Task { await store.stop(pids: o.pids, starts: o.starts) } }
            Button("Cancelar", role: .cancel) {}
        } message: { o in Text("Se cierran de forma ordenada: \(o.names.joined(separator: ", ")).") }
    }

    private var pendingTitle: String {
        guard let (a, s) = pending else { return "" }
        let name = s.project.components(separatedBy: "/").last ?? s.project
        switch a {
        case .pause: return L("¿Pausar \(name)?")
        case .resume: return L("¿Reanudar \(name)?")
        case .close: return L("¿Cerrar la sesión \(name)?")
        case .closeAll: return L("¿Cerrar \(name) y todo lo que lanzó?")
        }
    }

    private func pendingButton(_ a: SessionAction) -> String {
        ["pause": L("Pausar"), "resume": L("Reanudar"), "close": L("Cerrar sesión"), "close-all": L("Cerrar todo")][a.rawValue]!
    }

    private func pendingMessage(_ a: SessionAction, _ s: Session) -> String {
        let working = s.state == .working ? L(" Está trabajando ahora: se interrumpirá lo que esté haciendo.") : ""
        switch a {
        case .pause:
            return L("La sesión se congela al instante: deja de usar CPU y de gastar tokens, pero conserva su memoria (\(fmtMem(s.totalMemMB))). Reanúdala cuando quieras.") + working
        case .resume:
            return L("Sigue exactamente donde quedó.")
        case .close:
            return L("Se cierra de forma ordenada y libera \(fmtMem(s.mem_mb)). La conversación queda guardada; te copio el comando para retomarla. Lo que lanzó (servidores, MCPs) se queda corriendo.") + working
        case .closeAll:
            return L("Cierra la sesión y detiene los \(s.children) procesos que lanzó (servidores, watchers, MCPs). Libera \(fmtMem(s.totalMemMB)). La conversación queda guardada.") + working
        }
    }

    private func run(_ a: SessionAction, _ s: Session) async {
        let root = store.root
        let data = await Task.detached { Store.run(root, ["session", a.rawValue, String(s.pid)]) }.value
        let res = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        var msg: String
        if res["ok"] as? Bool == true {
            msg = ["pause": L("Sesión en pausa"), "resume": L("Sesión reanudada"), "close": L("Sesión cerrada"), "close-all": L("Sesión y procesos cerrados")][a.rawValue]!
            if let cmd = res["resume"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cmd, forType: .string)
                msg += L(" · comando para retomarla copiado")
            }
        } else {
            msg = res["error"] as? String ?? L("No se pudo completar")
        }
        withAnimation(.spring) { toast = msg }
        store.refreshFull()
        try? await Task.sleep(for: .seconds(4))
        withAnimation(.easeOut) { toast = nil }
    }

    private var header: some View {
        let working = sessions.filter { $0.state == .working }.count
        let waiting = sessions.filter { $0.state == .waiting }.count
        let sleeping = sessions.filter { $0.state == .sleeping }.count
        let mem = sessions.reduce(0) { $0 + $1.totalMemMB }
        let stats = HStack(spacing: 26) {
            HeaderStat(value: Double(working), text: "\(working)", label: L("trabajando"), state: .working)
            HeaderStat(value: Double(waiting), text: "\(waiting)", label: L("esperando"), state: .waiting)
            HeaderStat(value: Double(sleeping), text: "\(sleeping)", label: L("durmiendo"), state: .sleeping)
            Divider().frame(height: 34)
            HeaderStat(value: Double(mem), text: fmtMem(mem), label: L("memoria total"))
            LiveCPUStat(live: live)
        }
        .fixedSize()
        // beside the chat they do not fit in one line; a row that cannot shrink pushes the whole window out
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 26) { stats; Divider().frame(height: 34); LimitsStrip().fixedSize() }
            VStack(alignment: .leading, spacing: 14) { stats; LimitsStrip().fixedSize() }
            VStack(alignment: .leading, spacing: 14) { stats; ScrollView(.horizontal, showsIndicators: false) { LimitsStrip().fixedSize() } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.card))
    }

    private func orphanList(_ orphans: [Orphan]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("Quedaron corriendo de sesiones ya cerradas", systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange).padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(orphans) { o in
                    HStack {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).frame(width: 30)
                        VStack(alignment: .leading) {
                            Text(o.project).font(.callout.weight(.medium))
                            Text("\(o.names.prefix(3).joined(separator: ", ")) · desde hace \(o.oldest)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(fmtMem(o.mem_mb)).monospacedDigit().foregroundStyle(.secondary)
                        Button("Detener") { stopTarget = o }.disabled(store.busyAction)
                    }
                    .padding(12)
                }
            }
            .background(.orange.opacity(0.07), in: .rect(cornerRadius: DS.Radius.card))
        }
    }
}

/// Real plan usage per account (5-hour window and week), the number that decides when Claude stops.
struct LimitsStrip: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let accs = store.full?.agents.limits?.accounts ?? [:]
        let keys = accs.keys.filter { accs[$0]?.windows != nil }.sorted()
        HStack(spacing: 16) {
            ForEach(keys, id: \.self) { k in
                let id = store.identity(k)
                let w = accs[k]?.windows ?? [:]
                HStack(spacing: 8) {
                    AccountAvatar(id: id, size: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(id.name).font(.caption.weight(.medium)).lineLimit(1)
                        ForEach([("five_hour", "5 h"), ("seven_day", L("sem"))], id: \.0) { key, lbl in
                            if let win = w[key] {
                                let c: Color = win.used_pct >= 90 ? .red : (win.used_pct >= 70 ? .orange : .green)
                                HStack(spacing: 4) {
                                    Text(lbl).font(DS.Typo.tiny).foregroundStyle(.secondary).lineLimit(1).fixedSize().frame(width: 22, alignment: .leading)
                                    ProgressView(value: Double(min(win.used_pct, 100)) / 100).tint(c).frame(width: 54)
                                    Text("\(win.used_pct)%").font(DS.Typo.tiny.weight(.semibold)).monospacedDigit().foregroundStyle(c)
                                }
                            }
                        }
                    }
                }
                .help("Límite del plan de \(id.name): ventana de 5 horas y semana. Al llegar al 100% Claude se detiene hasta el reinicio.")
            }
        }
    }
}

/// The header's live CPU, observed apart so the rest of the screen does not redraw with it.
struct LiveCPUStat: View {
    @ObservedObject var live: LiveSampler
    var body: some View {
        HeaderStat(value: live.totalCPU, text: String(format: "%.0f%%", live.totalCPU), label: L("CPU ahora"))
    }
}

struct HeaderStat: View {
    let value: Double
    let text: String
    let label: String
    var state: SessionState? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let state { StatusDot(state: state, size: 8) }
                Text(text).font(.title2.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText(value: value))
                    .animation(.snappy, value: value)
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Working: pulsing dot. Waiting: steady blue. Paused / sleeping: symbols.
/// The pulse is a layer animation, which macOS draws on its own. Anything SwiftUI animates forever
/// composes the whole screen again on every frame: `repeatForever` took ~40 % CPU and the symbol
/// effect `.pulse`, a whole core on a thread of its own.
struct StatusDot: View {
    let state: SessionState
    var size: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch state {
            case .working:
                PulsingDot(moving: !reduceMotion).frame(width: size * 1.1, height: size * 1.1)
            case .waiting:
                Image(systemName: "circle.fill").font(.system(size: size)).foregroundStyle(.blue)
            case .paused:
                Image(systemName: "pause.circle.fill").font(.system(size: size * 1.3)).foregroundStyle(.yellow)
            case .sleeping:
                Image(systemName: "moon.zzz.fill").font(.system(size: size * 1.2)).foregroundStyle(.gray)
            case .remote:
                Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: size * 1.2)).foregroundStyle(.teal)
            }
        }
        .frame(width: size * 2.4, height: size * 2.4)
    }
}

/// A plain path, not Swift Charts: a Chart per row rebuilt every 2 s was most of the screen's CPU.
struct Sparkline: View {
    let samples: [LiveSample]
    let color: Color
    var value: KeyPath<LiveSample, Double> = \.cpu
    var body: some View {
        let vals = samples.map { $0[keyPath: value] }
        let top = max(vals.max() ?? 1, value == \LiveSample.cpu ? 100 : 1)
        Canvas { ctx, size in
            guard vals.count > 1, top > 0 else { return }
            let step = size.width / CGFloat(vals.count - 1)
            var line = Path()
            for (i, v) in vals.enumerated() {
                let p = CGPoint(x: CGFloat(i) * step, y: size.height * (1 - CGFloat(min(v / top, 1))))
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .color(color.opacity(0.18)))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}

struct SessionRow: View {
    @EnvironmentObject var store: Store
    let s: Session
    @ObservedObject var live: LiveSeries
    let expanded: Bool
    var act: (SessionAction) -> Void = { _ in }
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        let id = s.isCodex ? AccountIdentity(key: ChatStore.codexAccount, info: nil) : store.identity(s.account)
        let samples = live.samples
        let cpuNow = samples.last?.cpu ?? (s.cpu + s.children_cpu)
        let memNow = samples.last.map { Int($0.memMB) } ?? s.totalMemMB
        let writing = live.writing
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                StatusDot(state: s.state).frame(width: 24)
                AccountAvatar(id: id, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(s.project.components(separatedBy: "/").last ?? s.project).font(.callout.weight(.semibold)).lineLimit(1)
                        if writing {
                            Label("escribiendo", systemImage: "pencil.line").font(DS.Typo.tiny.weight(.medium))
                                .foregroundStyle(.green).transition(.opacity.combined(with: .scale))
                        }
                    }
                    Text(subtitle(id)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(minWidth: 110, alignment: .leading).layoutPriority(1)
                Spacer(minLength: 0)
                Sparkline(samples: samples, color: s.state == .working ? .green : (s.state == .waiting ? .blue : .gray))
                    .frame(minWidth: 30, maxWidth: 130).frame(height: 30)
                    .help("CPU de los últimos minutos")
                metric(String(format: "%.0f%%", cpuNow), "CPU", width: 52, color: cpuNow >= 100 ? .red : (cpuNow >= 40 ? .orange : .primary))
                metric(fmtMem(memNow), L("memoria"), width: 72)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(s.isCodex ? fmtTokens(s.tokens) : fmtUSD(s.usd)).font(.callout.weight(.semibold)).monospacedDigit()
                    if live.tokensPerMin > 0 {
                        let r = live.tokensPerMin
                        Text("+\(fmtTokens(Int(r))) tokens/min").font(DS.Typo.tiny).foregroundStyle(.secondary).monospacedDigit()
                    } else {
                        Text(s.isCodex ? "tokens" : "costo*").font(DS.Typo.tiny).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 74, alignment: .trailing)
                HStack(spacing: 2) {
                    if s.interactive != true || s.isPaused {
                        Button { act(s.isPaused ? .resume : .pause) } label: {
                            Image(systemName: s.isPaused ? "play.fill" : "pause.fill")
                        }
                        .help(s.isPaused ? L("Reanudar") : L("Pausar: congela la sesión sin perder nada"))
                    }
                    Button { act(.close) } label: { Image(systemName: "xmark") }
                        .help("Cerrar la sesión (se puede retomar)")
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .opacity(hover || expanded ? 1 : 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
            .background(hover ? Color.primary.opacity(0.04) : .clear)
            .opacity(s.state == .sleeping && !expanded ? 0.7 : 1)
            .animation(.easeInOut, value: writing)

            if expanded {
                SessionDetail(s: s, act: act, samples: samples, id: id)
                    .padding(.horizontal, 16).padding(.bottom, 14).padding(.leading, 40)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func subtitle(_ id: AccountIdentity) -> String {
        var parts = [id.name]
        if let w = store.full?.agents.limits?.accounts?[s.account]?.windows {
            let five = w["five_hour"]?.used_pct, week = w["seven_day"]?.used_pct
            if let five, let week { parts[0] += L(" (5 h \(five)% · sem \(week)%)") }
        }
        if let m = s.model { parts.append(m.replacingOccurrences(of: "claude-", with: "")) }
        switch s.state {
        case .working: parts.append(L("abierta \(fmtAge(s.age_s))"))
        case .paused: parts.append(L("en pausa"))
        case .waiting: parts.append(L("sin actividad hace \(fmtAge(s.idle_s))"))
        case .sleeping: parts.append(L("durmiendo hace \(fmtAge(s.idle_s))"))
        case .remote: parts.append(L("espera a que te conectes desde otro dispositivo"))
        }
        return parts.joined(separator: " · ")
    }

    private func metric(_ v: String, _ label: String, width: CGFloat, color: Color = .primary) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(v).font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(color)
                .contentTransition(.numericText()).animation(.snappy, value: v)
            Text(label).font(DS.Typo.tiny).foregroundStyle(.secondary)
        }
        .frame(width: width, alignment: .trailing)
    }
}

struct SessionDetail: View {
    @EnvironmentObject var store: Store
    let s: Session
    var act: (SessionAction) -> Void = { _ in }
    let samples: [LiveSample]
    let id: AccountIdentity
    @State private var copied = false
    @State private var stopping: ChildProc?

    var recommendations: [String] {
        var r: [String] = []
        if s.state == .sleeping && s.idle_s > 3 * 3600 {
            r.append(L("Lleva \(fmtAge(s.idle_s)) sin usarse y retiene \(fmtMem(s.totalMemMB)). Ciérrala escribiendo /exit en su terminal; se puede retomar después."))
        }
        if s.context_tokens > 500_000 {
            r.append(L("Esta conversación es muy larga (\(fmtTokens(s.context_tokens)) tokens): cada mensaje tarda y gasta más. Escribe /compact en su terminal para resumirla, o empieza una nueva."))
        }
        let heavy = (s.children_detail ?? []).filter { $0.mem_mb > 400 }
        if !heavy.isEmpty && s.state != .working {
            r.append(L("Dejó corriendo \(heavy.map(\.name).prefix(2).joined(separator: ", ")) (\(fmtMem(heavy.reduce(0) { $0 + $1.mem_mb }))). Si ya no los usas, detenlos abajo."))
        }
        if let w = store.full?.agents.limits?.accounts?[s.account]?.windows?["seven_day"], w.used_pct >= 90 {
            r.append(L("La cuenta \(id.name) va al \(w.used_pct)% de su límite semanal: usa otra cuenta para tareas pesadas."))
        }
        return r
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Memoria, últimos 5 min").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Sparkline(samples: samples, color: .accentColor, value: \.memMB).frame(height: 54)
                }
                if !s.isCodex {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Largo de la conversación").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ProgressView(value: min(Double(s.context_tokens) / 1_000_000, 1))
                            .tint(s.context_tokens > 500_000 ? .orange : .blue)
                        Text("\(fmtTokens(s.context_tokens)) de 1 M tokens: la IA relee todo esto en cada mensaje · \(fmtTokens(s.tokens)) usados en total")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if s.interactive == true && s.state == .working {
                Label("Para detener solo lo que está haciendo sin cerrar la sesión, presiona Esc en su terminal.", systemImage: "keyboard")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !recommendations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recommendations, id: \.self) { r in
                        Label(r, systemImage: "lightbulb").font(.callout).foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10).background(.yellow.opacity(0.08), in: .rect(cornerRadius: 10))
            }
            if let kids = s.children_detail, !kids.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Programas que abrió (\(s.children))").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(kids) { k in
                        HStack {
                            Text(k.name).font(.callout).lineLimit(1)
                            Spacer()
                            Text(fmtMem(k.mem_mb)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            Button("Detener") { stopping = k }.buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                if s.interactive != true || s.isPaused {
                    Button { act(s.isPaused ? .resume : .pause) } label: {
                        Label(s.isPaused ? L("Reanudar") : L("Pausar"), systemImage: s.isPaused ? "play.fill" : "pause.fill")
                    }
                }
                Button { act(.close) } label: { Label("Cerrar sesión", systemImage: "xmark.circle") }
                if s.children > 0 {
                    Button { act(.closeAll) } label: { Label("Cerrar y detener lo que lanzó", systemImage: "xmark.octagon") }
                }
                Divider().frame(height: 16)
                if let cwd = s.cwd {
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: cwd)) } label: { Label("Abrir carpeta", systemImage: "folder") }
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(resumeCommand, forType: .string)
                    copied = true
                } label: { Label(copied ? "Copiado" : "Copiar comando para retomar", systemImage: copied ? "checkmark" : "doc.on.doc") }
                .help(resumeCommand)
            }
            .controlSize(.small)
        }
        .confirmationDialog("¿Detener \(stopping?.name ?? "")?", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
                            presenting: stopping) { k in
            Button("Detener") { Task { await store.stop(pids: [k.pid], starts: k.start.map { [String(k.pid): $0] }) } }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in Text("Se cierra de forma ordenada. Si la sesión lo necesita, lo volverá a abrir.") }
    }

    private var resumeCommand: String {
        let cd = s.cwd.map { "cd '\($0)' && " } ?? ""
        if s.isCodex { return cd + "codex resume \(s.session)" }
        let cfg = s.account == "personal" ? "" : "CLAUDE_CONFIG_DIR=~/.claude-\(s.account) "
        return cd + cfg + "claude --resume \(s.session)"
    }
}
