import AppKit
import SwiftUI

// The home screen answers three questions, in this order: how is the Mac, what should I do and what is going
// on. Each problem is said once: the one with the big button is not repeated in the list.

/// What the user should do right now, as one button.
struct PrimaryAction {
    let title: String
    let icon: String
    let solves: String        // the action of the advice it stands for
    let run: () -> Void
}

enum HomeTasks {
    static let shown = 3

    /// The list under the headline: the scan's findings when there is one, the engine's advice otherwise.
    static func list(_ items: [AdviceItem], solved: String?, notificationsOff: Bool, island: Bool) -> [AdviceItem] {
        var out = items.filter { $0.action != solved || solved == nil }
        if solved == "clean" { out.removeAll { $0.id == "disk" } }
        // closing those is what helps with "many sessions"
        if solved == "close-idle" || items.contains(where: { $0.id == "sleeping" }) { out.removeAll { $0.id == "many-sessions" } }
        if notificationsOff {        // the island gives the same warnings
            out.append(AdviceItem(id: "notifications", severity: island ? "low" : "medium", title: L("Las notificaciones están apagadas"),
                                  text: L("Sin ellas no verás un aviso si el Mac está por bloquearse."), impact: nil, action: "notifications", args: nil))
        }
        return out.enumerated().sorted { ($1.element.level, $0.offset) < ($0.element.level, $1.offset) }.map(\.element)
    }
}

struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var care: CareStore
    @ObservedObject private var router = Router.shared
    @ObservedObject private var alerts = AlertCenter.shared
    @AppStorage("islandEnabled") private var island = false
    @State private var showAll = false
    private var scan: ScanStore { .shared }

    private var primary: PrimaryAction? {
        guard let h = store.health else { return nil }
        let sleeping = (store.full?.agents.sessions ?? []).filter(\.isCloseable)
        if h.diskLevel > .ok {
            return PrimaryAction(title: L("Liberar espacio"), icon: "internaldrive", solves: "clean") { router.open(.space); router.triggerClean = true }
        }
        if h.memory.pressure != "normal" && !sleeping.isEmpty {
            let mb = sleeping.reduce(0) { $0 + $1.totalMemMB }
            return PrimaryAction(title: L("Cerrar sesiones dormidas (\(fmtMem(mb)))"), icon: "moon.zzz", solves: "close-idle") { router.showCloseIdle = true }
        }
        if h.memory.pressure != "normal" {
            return PrimaryAction(title: L("Ver qué consume"), icon: "gauge.with.dots.needle.67percent", solves: "") { router.open(.performance) }
        }
        return nil
    }

    var body: some View {
        if let h = store.health, let st = store.status {
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                HomeHero(status: st, mood: Mood(st.level, load: h.memoryFraction, faces: IslandController.shared.model.prefs.faces), action: primary)
                PausedStrip(boxed: true)
                facts(h)
                tasks
                happening
                IslandInvite()
            }
            .task { await loadProtection() }
        }
    }

    // MARK: How it is, in three figures

    private func facts(_ h: Health) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Fact(title: L("Velocidad"), value: [L("Bien"), L("Exigido"), L("Al límite")][speedLevel(h).rawValue], level: speedLevel(h),
                 help: L("Memoria \(h.memoryUsedText) · procesador \(cpuState(h))")) { router.open(.performance) }
            Divider().padding(.vertical, DS.Space.m)
            Fact(title: L("Espacio"), value: L("\(fmtDisk(h.disk_gb.free)) libres"), level: h.diskLevel,
                 help: L("de \(fmtDisk(h.disk_gb.total))")) { router.open(.space) }
            Divider().padding(.vertical, DS.Space.m)
            Fact(title: L("Protección"), value: protectionText, level: protectionLevel,
                 help: L("Sistema, red, claves y agentes")) { router.open(.protection) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .surface()
    }

    // MARK: What to do

    private var items: [AdviceItem] {
        HomeTasks.list(scan.result?.items ?? store.full?.advice ?? [], solved: primary?.solves, notificationsOff: alerts.denied, island: island)
    }

    private var tasks: some View {
        let all = items, some = showAll ? all : Array(all.prefix(HomeTasks.shown))
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Text(scan.running ? "Escaneando este Mac…" : "Qué puedes mejorar").font(.headline)
                if scan.result != nil, !scan.running {
                    Text("Escaneado \(relative(scan.at.timeIntervalSince1970))").font(DS.Typo.meta).foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.Space.s)
                Button(scan.result == nil ? "Escanear" : "Volver a escanear") { scan.run() }
                    .buttonStyle(.borderless).foregroundStyle(.tint).disabled(scan.running)
                    .help("Disco, memoria, sesiones de IA, seguridad y proyectos. Solo mira: no borra ni cierra nada.")
            }
            .padding(.horizontal, DS.Space.xs)
            VStack(alignment: .leading, spacing: 0) {
                if let e = scan.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange).padding(.vertical, DS.Space.m) }
                if all.isEmpty {
                    Label(store.full == nil && scan.result == nil ? "Buscando qué mejorar…" : "Nada pendiente", systemImage: store.full == nil && scan.result == nil ? "ellipsis" : "checkmark")
                        .foregroundStyle(.secondary).padding(.vertical, DS.Space.l)
                }
                ForEach(some) { a in
                    AdviceRow(item: a)
                    if a.id != some.last?.id { Divider().padding(.leading, AdviceRow.indent) }
                }
                if all.count > HomeTasks.shown {
                    Button(showAll ? "Ver menos" : "Ver \(all.count - HomeTasks.shown) más") { withAnimation(.snappy) { showAll.toggle() } }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).font(.callout)
                        .padding(.leading, AdviceRow.indent).padding(.bottom, DS.Space.m)
                }
                if let n = scan.result?.note, !n.isEmpty, showAll || all.count <= HomeTasks.shown {
                    Text(n).font(DS.Typo.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, AdviceRow.indent).padding(.bottom, DS.Space.m)
                }
            }
            .padding(.horizontal, DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sweeping(scan.running)
            .surface()
            .animation(.snappy, value: all.map(\.id))
        }
    }

    // MARK: What is going on

    private var happening: some View {
        VStack(spacing: 0) {
            if let a = store.full?.agents, !a.sessions.isEmpty {
                let working = a.sessions.filter(\.isWorking).count
                HomeLine(icon: "sparkles", title: a.sessions.count == 1 ? L("1 sesión de IA") : L("\(a.sessions.count) sesiones de IA"),
                         detail: working == 0 ? L("ninguna trabajando") : L("\(working) trabajando"), open: { router.open(.agents) }) { AccountsUse() }
            }
            HomeLine(icon: "sparkles.rectangle.stack", title: "Smart Care", detail: careText, open: care.latest == nil ? nil : { router.showReport = true }) {
                if care.running { ProgressView().controlSize(.small) }
                // the button says it when it also deletes
                Button(care.running ? "Revisando…" : (Prefs.careAutoClean ? "Limpiar y revisar" : "Revisar ahora")) { Task { await care.run(root: store.root) } }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).disabled(care.running)
            }
            .help(Prefs.careAutoClean ? "Limpia lo que se regenera solo, revisa el Mac completo y te deja un informe. Corre sola una vez por semana."
                  : "Revisa el Mac completo y te deja un informe. Corre sola una vez por semana.")
            .task { await care.load(root: store.root) }
            .onReceive(NotificationCenter.default.publisher(for: .smartCareFinished)) { _ in Task { await care.load(root: store.root) } }
            if let last = alerts.history.first(where: { $0.level != "info" || $0.isResolved }) {
                HomeLine(icon: "bell", title: L("Último aviso"), detail: last.title, open: { router.openAlerts() }) {
                    Text(relative(last.ts)).font(DS.Typo.meta).foregroundStyle(.secondary).fixedSize()
                }
            }
        }
    }

    private var careText: String {
        guard let r = care.latest else { return L("Revisión semanal, sola") }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let when = f.date(from: r.date).map { relative($0.timeIntervalSince1970) } ?? r.date
        return (r.freed_mb ?? 0) > 0 ? L("\(when), liberó \(fmtDisk(mb: r.freed_mb ?? 0))") : when
    }

    // MARK: Protection

    // The same numbers as the Smart Care report when there is one; a fresh audit once per launch otherwise.
    @State private var security: [String: Int]?
    private var counts: [String: Int]? { care.latest?.security?.counts ?? security }
    private var protectionLevel: Level {
        guard let s = counts else { return .ok }
        return (s["high"] ?? 0) > 0 || (s["medium"] ?? 0) > 0 ? .busy : .ok
    }
    private var protectionText: String {
        guard let s = counts else { return L("Revisando…") }
        let high = s["high"] ?? 0, med = s["medium"] ?? 0
        return high > 0 ? L("\(high) por revisar") : (med > 0 ? L("\(med) mejoras posibles") : L("Todo en orden"))
    }
    private func loadProtection() async {
        if care.latest == nil { await care.load(root: store.root) }
        guard security == nil, care.latest?.security == nil else { return }
        let root = store.root
        let data = await Task.detached { Store.run(root, ["security"]) }.value
        if let data, let a = try? JSONDecoder().decode(Audit.self, from: data) { security = a.counts }
    }
}

// MARK: - Pieces

/// The face of the island, the state in words and the one thing to do about it.
private struct HomeHero: View {
    let status: Status
    let mood: Mood
    let action: PrimaryAction?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.l) { face; words.fixedSize(horizontal: true, vertical: false); Spacer(minLength: DS.Space.l); button }
            HStack(alignment: .top, spacing: DS.Space.l) { face; VStack(alignment: .leading, spacing: DS.Space.m) { words; button } }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.65), value: mood.face)
        .animation(.snappy, value: status.title)
    }

    private var face: some View {
        ZStack {
            Halo(color: NSColor(status.level.color)).frame(width: 108, height: 108)
            Text(mood.face).font(.system(size: 52)).id(mood.face).transition(.scale(scale: 0.5).combined(with: .opacity))
        }
        .frame(width: 76, height: 84)
        .accessibilityHidden(true)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(status.title).font(DS.Typo.hero).contentTransition(.opacity)
            Text(status.reasons.isEmpty ? L("Memoria, procesador y disco están bien.") : status.reasons.joined(separator: "\n"))
                .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var button: some View {
        if let action {
            Button(action: action.run) { Label(action.title, systemImage: action.icon) }
                .buttonStyle(.borderedProminent).controlSize(.extraLarge).fixedSize()
        }
    }
}

/// A soft light behind the face. It breathes twice when the screen opens and when the state changes, and then it
/// rests: for ever, it made macOS compose the whole window again and again (35 % of a core). Still with Reduce Motion.
private struct Halo: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: NSColor
    func makeNSView(context: Context) -> Light { Light() }
    func updateNSView(_ v: Light, context: Context) { v.set(color, moving: !reduceMotion) }

    final class Light: EndlessView {
        private let glow = CAGradientLayer()
        private var color = NSColor.clear, moving = false, due = true
        override init(frame: NSRect) {
            super.init(frame: frame)
            glow.type = .radial
            glow.startPoint = CGPoint(x: 0.5, y: 0.5); glow.endPoint = CGPoint(x: 1, y: 1)
            layer?.addSublayer(glow)
        }
        required init?(coder: NSCoder) { nil }

        func set(_ c: NSColor, moving m: Bool) {
            guard c != color || m != moving else { return }
            (color, moving, due) = (c, m, true)
            effectiveAppearance.performAsCurrentDrawingAppearance(paint)
            if !m { glow.removeAnimation(forKey: "breath") }
            needsLayout = true
        }
        override func viewDidMoveToWindow() { due = true; super.viewDidMoveToWindow() }
        override func paint() { glow.colors = [0.42, 0.16, 0].map { color.withAlphaComponent($0).cgColor } }
        override func place() {
            glow.frame = bounds
            guard moving, due, window != nil, bounds.width > 0 else { return }
            due = false
            let size = CABasicAnimation(keyPath: "transform.scale"), light = CABasicAnimation(keyPath: "opacity")
            size.fromValue = 1; size.toValue = 1.18
            light.fromValue = 0.7; light.toValue = 1
            let g = CAAnimationGroup()
            g.animations = [size, light]
            g.duration = 1.4; g.autoreverses = true; g.repeatCount = 2
            g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.opacity = 0.7
            glow.add(g, forKey: "breath")
        }
    }
}

private struct Fact: View {
    let title: String
    let value: String
    let level: Level
    let help: String
    let open: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                HStack(spacing: 6) {
                    Text(title).font(.callout).foregroundStyle(.secondary)
                    if level > .ok { StatusMark(level: level) }
                }
                Text(value).font(DS.Typo.metric).lineLimit(1).minimumScaleFactor(0.7)
                    .contentTransition(.numericText()).animation(.snappy, value: value)
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(hover ? 0.05 : 0), in: .rect(cornerRadius: DS.Radius.card, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

/// One line of what is going on: it opens where the detail is.
private struct HomeLine<Trailing: View>: View {
    let icon: String
    let title: String
    let detail: String
    let open: (() -> Void)?
    @ViewBuilder var trailing: Trailing
    @State private var hover = false
    var body: some View {
        HStack(spacing: DS.Space.m) {
            Button { open?() } label: {
                HStack(spacing: DS.Space.m) {
                    Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                    Text(title).lineLimit(1).layoutPriority(1).contentTransition(.numericText())
                    Text(detail).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: DS.Space.s)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(open == nil)
            trailing
        }
        .font(.callout)
        .padding(.horizontal, DS.Space.l)
        .frame(height: 40)
        .background(.primary.opacity(hover && open != nil ? 0.05 : 0), in: .rect(cornerRadius: DS.Radius.row, style: .continuous))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

/// Each account with how much of its limit is gone: the window closest to the end.
private struct AccountsUse: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let accs = store.full?.agents.limits?.accounts ?? [:]
        HStack(spacing: DS.Space.m) {
            ForEach(accs.keys.filter { accs[$0]?.windows != nil }.sorted(), id: \.self) { k in
                let five = accs[k]?.windows?["five_hour"]?.usedNow ?? 0, week = accs[k]?.windows?["seven_day"]?.usedNow ?? 0, most = max(five, week)
                let name = store.identity(k).name
                HStack(spacing: 5) {
                    AccountAvatar(id: store.identity(k), size: 16)
                    Text("\(most)%").font(DS.Typo.meta).monospacedDigit().foregroundStyle(most >= 90 ? AnyShapeStyle(.red) : most >= 70 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
                .fixedSize()
                .help("\(name): 5 h \(five)%, semana \(week)%")
                .accessibilityElement(children: .ignore).accessibilityLabel("\(name): 5 h \(five)%, semana \(week)%")
            }
        }
    }
}

/// One thing to do: what it is, what is gained and its button. A click on it tells the rest.
struct AdviceRow: View {
    static let indent: CGFloat = 20 + DS.Space.m
    @EnvironmentObject var store: Store
    @ObservedObject private var router = Router.shared
    let item: AdviceItem
    @State private var open = false
    @State private var confirmStop = false

    var body: some View {
        HStack(alignment: open ? .top : .center, spacing: DS.Space.m) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(alignment: .top, spacing: DS.Space.m) {
                    Image(systemName: item.level == .ok ? item.quietSymbol : item.symbol)
                        .foregroundStyle(item.level == .ok ? AnyShapeStyle(.secondary) : AnyShapeStyle(item.color))
                        .frame(width: 20).accessibilityLabel(item.level == .ok ? "Mejora" : "Importante")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).lineLimit(open ? nil : 1)
                        if open {
                            Text(item.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                .transition(.opacity)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if let i = item.impact { Text(i).font(.callout).foregroundStyle(.secondary).fixedSize() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "" : item.text)
            Button(item.verb, action: act).accessibilityLabel("\(item.verb): \(item.title)").fixedSize()
        }
        .padding(.vertical, DS.Space.m)
        .confirmationDialog("¿Detener lo que quedó corriendo?", isPresented: $confirmStop) {
            Button("Detener") { Task { await store.stop(pids: item.args?.pids ?? [], starts: item.args?.starts) } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Se cierra de forma ordenada. Si lo necesitas, se vuelve a abrir desde su proyecto.") }
    }

    private func act() {
        switch item.action {
        case "close-idle": router.showCloseIdle = true
        case "stop": confirmStop = true
        case "clean": router.open(.space); router.triggerClean = true
        case "notifications": URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension").map { _ = NSWorkspace.shared.open($0) }
        case "open": router.open(item.args?.section.flatMap(Section.init(rawValue:)) ?? .home)
        default:
            router.pendingQuestion = item.question
            router.showChat = true
        }
    }
}

private extension AdviceItem {
    /// What it is about. Only what is urgent has a color.
    var quietSymbol: String {
        switch action {
        case "clean": return "internaldrive"
        case "close-idle": return "moon.zzz"
        case "stop": return "stop.circle"
        case "notifications": return "bell.slash"
        case "open": return "arrow.up.forward.square"
        default: return "lightbulb"
        }
    }
}
