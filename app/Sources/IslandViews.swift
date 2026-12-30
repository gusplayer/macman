import SwiftUI

/// Black shape that grows out of the notch: concave corners at the top, round ones below.
struct IslandShape: Shape {
    var bottom: CGFloat
    var animatableData: CGFloat { get { bottom } set { bottom = newValue } }
    func path(in r: CGRect) -> Path {
        let e = IslandMetrics.ear, b = min(bottom, r.height / 2)
        return Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.minX + e, y: r.minY + e), control: CGPoint(x: r.minX + e, y: r.minY))
            p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - b))
            p.addQuadCurve(to: CGPoint(x: r.minX + e + b, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX - e - b, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - b), control: CGPoint(x: r.maxX - e, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX - e, y: r.minY + e))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - e, y: r.minY))
            p.closeSubpath()
        }
    }
}

struct IslandRoot: View {
    let surface: IslandSurface
    let model: IslandModel
    let controller: IslandController
    let store: Store

    var body: some View {
        VStack(spacing: 0) {
            if surface.mode != .hidden {
                ZStack(alignment: .top) {
                    IslandShape(bottom: surface.mode == .compact ? 10 : 22).fill(.black)
                    VStack(spacing: 0) {
                        bar.frame(height: surface.geo.barHeight)
                        content
                    }
                    .padding(.horizontal, IslandMetrics.ear)
                }
                .frame(width: surface.size.width, height: surface.size.height, alignment: .top)
                .clipShape(IslandShape(bottom: surface.mode == .compact ? 10 : 22))
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)        // it is always black, like the notch
        .foregroundStyle(.white)
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .monospacedDigit()
    }

    /// The strip at the height of the menu bar: a wing on each side of the notch.
    private var bar: some View {
        HStack(spacing: 0) {
            if surface.mode == .expanded {        // the cards below already have the figures
                SummaryBar(model: model, controller: controller, notch: surface.geo.notch.width)
            } else {
                if let t = model.media {
                    MediaArt(track: t, size: IslandMetrics.mediaCell).padding(.trailing, model.prefs.left.isEmpty && model.pomodoro == nil ? 0 : IslandMetrics.between)
                        .accessibilityHidden(false).accessibilityLabel((t.playing ? L("Suena: ") : L("En pausa: ")) + t.title)
                }
                if let p = model.pomodoro { PomodoroCell(p: p).padding(.trailing, model.prefs.left.isEmpty ? 0 : IslandMetrics.between) }
                WingSide(items: model.prefs.left, model: model)
                Spacer(minLength: 0)          // the notch, when there is one
                WingSide(items: model.prefs.right, model: model)
                if let t = model.media { MediaWave(playing: t.playing).frame(width: IslandMetrics.mediaCell).padding(.leading, model.prefs.right.isEmpty ? 0 : IslandMetrics.between) }
            }
        }
        .padding(.horizontal, surface.mode == .expanded ? 14 : IslandMetrics.edge)
        .contentShape(Rectangle())
        .onTapGesture { controller.tapBar(surface) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Abrir o cerrar la isla") { controller.tapBar(surface) }
        .opacity((surface.mode == .dictation || surface.mode == .reply) && surface.geo.notch.width == 0 ? 0 : 1)
    }

    @ViewBuilder private var content: some View {
        switch surface.mode {
        case .peek: if let p = model.peek { PeekView(peek: p, controller: controller).transition(.opacity) }
        case .dictation: DictationHUD(model: model, controller: controller).transition(.opacity)
        case .expanded: ExpandedView(model: model, controller: controller, store: store).transition(.opacity)
        case .reply: if let r = model.reply { ReplyView(reply: r, controller: controller).transition(.opacity) }
        case .hidden, .compact: EmptyView()
        }
    }
}

// MARK: - Beside the notch

struct WingSide: View {
    let items: [IslandWing]
    let model: IslandModel
    var body: some View {
        HStack(spacing: IslandMetrics.between) {
            ForEach(items) { WingView(wing: $0, model: model).frame(width: IslandMetrics.cell($0, model), alignment: .leading) }
        }
    }
}

struct WingView: View {
    let wing: IslandWing
    let model: IslandModel
    private var live: LiveStats { .shared }

    var body: some View {
        switch wing {
        case .sessions: sessions
        case .memory: gauge("RAM", "memorychip", live.memTotalGB > 0 ? live.memUsedGB / live.memTotalGB : 0, live.memLevel, L("Memoria RAM usada"))
        case .cpu: gauge("CPU", "cpu", live.cpuPct.map { Double($0) / 100 }, live.cpuLevel, L("Procesador"))
        case .disk: gauge("SSD", "internaldrive", live.diskTotalGiB > 0 ? 1 - live.diskFreeGiB / live.diskTotalGiB : nil, live.diskLevel, L("Disco ocupado"))
        case .battery:
            let charging = live.battery?.charging == true, low = (live.battery?.pct ?? 100) <= 15 && !charging
            // it is the charge that is left: a full battery is the relaxed one
            gauge(L("Bat."), charging ? "bolt.fill" : "battery.75percent", live.battery.map { Double($0.pct) / 100 }, low ? .busy : .ok, L("Batería"),
                  load: 1 - Double(live.battery?.pct ?? 100) / 100)
        // no percentage, so no face
        case .swap: item("arrow.triangle.swap", String(format: "%.1f GB", live.swapGB), .ok, "Swap")
        case .network: item("arrow.down", fmtRate(live.netDown), .ok, L("Descarga"))
        }
    }

    @ViewBuilder private func gauge(_ short: String, _ icon: String, _ part: Double?, _ level: Level, _ name: String, load: Double? = nil) -> some View {
        let value = part.map { "\(Int(($0 * 100).rounded()))%" } ?? "–", mood = Mood(level, load: load ?? part ?? 0, faces: model.prefs.faces)
        if model.prefs.style == .icon { item(icon, value, level, name) } else {
            HStack(spacing: 3) {
                Text(mood.face).font(.system(size: 14)).fixedSize()
                VStack(alignment: .leading, spacing: -1) {
                    Text(short).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                    if model.prefs.style == .face { Text(value).font(.system(size: 11, weight: .semibold)).foregroundStyle(level == .ok ? .white : level.color) }
                }
                .lineLimit(1).minimumScaleFactor(0.7)      // 100% fits where 99% does
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name), \(value), \(mood.words)")
        }
    }

    private func item(_ icon: String, _ value: String, _ level: Level, _ name: String) -> some View {
        HStack(spacing: 4) {
            // the shape changes with the level, not only the color
            Image(systemName: level == .ok ? icon : level.symbol).font(.system(size: 11)).foregroundStyle(level == .ok ? Color.white.opacity(0.7) : level.color)
            Text(value).lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(value), \(level.spoken)")
    }

    @ViewBuilder private var sessions: some View {
        let (n, kind) = model.count, shown = model.shownProviders, done = model.done.count
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                if shown.contains(.claude) { ProviderBadge(isCodex: false, size: 15) }
                if shown.contains(.codex) { ProviderBadge(isCodex: true, size: 15) }
            }
            .opacity(kind == .open ? 0.5 : 1)
            .overlay(alignment: .bottomTrailing) {        // some answer is ready
                if done > 0 { Image(systemName: "checkmark.circle.fill").font(.system(size: 8)).foregroundStyle(.black, .green).background(.black, in: .circle).offset(x: 3, y: 2) }
            }
            // the color says what is counted; blue: they wait for the user; white: at work; green: finished; dimmed: only open
            VStack(alignment: .leading, spacing: -1) {
                Text("LLM").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                Text("\(n)").font(.system(size: 11, weight: .semibold)).foregroundStyle(kind == .waiting ? Color.waits : (kind == .busy ? .white : (kind == .done ? .green : Color.white.opacity(0.6))))
            }
            .lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([L("\(n) sesiones de IA esperan tu respuesta"), L("\(n) sesiones de IA trabajando"), L("\(n) sesiones de IA terminaron"),
                             L("\(n) sesiones de IA abiertas, sin actividad")][kind == .waiting ? 0 : (kind == .busy ? 1 : (kind == .done ? 2 : 3))]
                            + (done > 0 && kind != .done ? L("; \(done) terminaron") : ""))
    }
}

// MARK: - One event

struct PeekView: View {
    let peek: IslandPeek
    let controller: IslandController
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: peek.icon).font(.system(size: 18)).foregroundStyle(peek.color).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(peek.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(peek.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { press() }              // the text too, not only the button
            IslandButton(peek.button) { press() }
            Button { controller.dismissPeek() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 28, height: 28).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).accessibilityLabel("Descartar")
        }
        .padding(.leading, 18).padding(.trailing, 10)
        .frame(height: 58)
    }
    private func press() { controller.dismissPeek(); peek.run() }
}

struct IslandButton: View {
    let title: String
    let run: () -> Void
    @State private var hover = false
    private let tint: Color?, main: Bool, quiet: Bool
    /// `main`: the one thing to do now, on a bright color. `quiet`: it is there, but nothing asks for it.
    init(_ title: String, tint: Color? = nil, main: Bool = false, quiet: Bool = false, run: @escaping () -> Void) {
        self.title = title; self.tint = tint; self.main = main; self.quiet = quiet; self.run = run
    }
    var body: some View {
        Button(action: run) {
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(main ? .black : .white.opacity(quiet && !hover ? 0.7 : 1))
                .background(tint?.opacity(main && hover ? 0.85 : 1) ?? .white.opacity(hover ? 0.28 : (quiet ? 0.08 : 0.16)), in: .capsule)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - Dictating

struct DictationHUD: View {
    let model: IslandModel
    let controller: IslandController

    var body: some View {
        HStack(spacing: 12) {
            if let note = model.dictationNote {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(note).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    if let t = model.dictation?.undelivered { Text(t).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(2) }
                }
                Spacer(minLength: 8)
                if model.dictation?.undelivered != nil { IslandButton(L("Copiar")) { controller.copyUndelivered() } }
                close { controller.clearNote() }
            } else if model.dictation?.phase == .transcribing {
                ProgressView().controlSize(.small)
                tail
                Spacer(minLength: 0)
            } else {
                VoiceBars(level: model.dictation?.level ?? 0, color: model.dictation?.forOrder == true ? .blue : .red)
                tail
                Spacer(minLength: 8)
                if let start = model.recordingSince {
                    Text(start, style: .timer).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).fixedSize()
                }
                if model.dictation?.handsFree == true {        // no key to let go of
                    if model.dictation?.forOrder == true { IslandButton(L("Escribir"), quiet: true) { DictationStore.shared.send(.cancel); controller.write() } }
                    IslandButton(L("Listo")) { DictationStore.shared.send(.toggle) }
                }
                close { DictationStore.shared.send(.cancel) }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 66)
    }

    /// The end of the text is what matters while speaking.
    private var tail: some View {
        let t = model.dictation?.partial ?? ""
        return Text(t.isEmpty ? (model.dictation?.forOrder == true ? L("Dime qué hago…") : L("Te escucho…")) : t)
            .font(.system(size: 13)).foregroundStyle(t.isEmpty ? .white.opacity(0.5) : .white)
            .lineLimit(2).truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func close(_ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).padding(6).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).accessibilityLabel("Cancelar")
    }
}

struct VoiceBars: View {
    let level: Float
    var color = Color.red
    private static let shape: [CGFloat] = [0.45, 0.8, 1, 0.7, 0.5]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                Capsule().fill(color).frame(width: 3, height: 5 + 21 * CGFloat(level) * Self.shape[i])
            }
        }
        .frame(width: 28, height: 28)
        .animation(.easeOut(duration: 0.1), value: level)
        .accessibilityLabel("Grabando")
    }
}

// MARK: - Open

/// What a session is doing and since when.
func sessionText(_ s: LiveSession, done: Bool, now: Date = Date()) -> String {
    let time = s.since.map { fmtSpan(max(0, Int(now.timeIntervalSince($0)))) }
    if done, !s.isWaiting, !s.isBusy { return L("Terminó") + (time.map { L(" hace ") + $0 } ?? "") }
    let what = s.isWaiting ? (waitText(s.waitingFor).hasPrefix(L("Pide")) ? L("Pide permiso") : L("Te espera")) : (s.isBusy ? L("Trabajando") : L("Inactiva"))
    return what + (time.map { " · " + $0 } ?? "")
}

/// The whole row goes to the session.
struct IslandSessionRow: View {
    let s: LiveSession
    let model: IslandModel
    let controller: IslandController
    @State private var hover = false
    var body: some View {
        let done = model.done[s.sessionId] != nil && !s.isWaiting && !s.isBusy, quiet = !s.isWaiting && !s.isBusy && !done, lost = model.lost == s.sessionId
        let hint = model.hint(s), what = lost ? L("No encuentro su ventana") : sessionText(s, done: done)
        Button { controller.visit(s) } label: {
            HStack(spacing: 8) {
                ProviderBadge(isCodex: s.provider == .codex, size: 18).opacity(quiet ? 0.5 : 1)
                    .overlay(alignment: .bottomTrailing) {      // blue bubble: it waits for you; white: at work; green check: it finished
                        if !quiet {
                            Image(systemName: s.isWaiting ? "bubble.left.fill" : (done ? "checkmark.circle.fill" : "circle.fill")).font(.system(size: s.isWaiting || done ? 9 : 7))
                                .foregroundStyle(s.isWaiting ? Color.waits : (done ? .green : .white)).padding(1).background(.black, in: .circle).offset(x: 4, y: 3)
                        }
                    }
                    .frame(width: 22)
                Text(s.label).lineLimit(1).foregroundStyle(.white.opacity(quiet && !hover ? 0.75 : 1)).layoutPriority(1)
                if let hint { Text(hint).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).frame(minWidth: 44, alignment: .leading) }
                Spacer(minLength: 6)
                Text(what).font(.system(size: 11, weight: s.isWaiting ? .semibold : .medium)).fixedSize()
                    .foregroundStyle(lost ? Color.orange : (s.isWaiting ? .waits : (done ? .green : .white.opacity(s.isBusy ? 0.9 : 0.6))))
                Text("Ir").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(quiet && !hover ? 0.7 : 1))
                    .padding(.horizontal, 10).padding(.vertical, 5).background(.white.opacity(hover ? 0.28 : (quiet ? 0.08 : 0.16)), in: .capsule)
            }
            .padding(.horizontal, 4)
            .frame(height: IslandMetrics.row)
            .background(.white.opacity(hover ? 0.08 : 0), in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .padding(.horizontal, -4)
        .help("\(s.label), en \(s.project). Abrir su pestaña")
        .accessibilityLabel(L("Ir a \(s.label)") + (hint.map { ", \($0)" } ?? "") + ", " + what)
    }
}

/// Every open session; the ones that do not fit are reached by scrolling.
struct IslandSessionsPage: View {
    let model: IslandModel
    let controller: IslandController
    var body: some View {
        PageHeader(model.sessions.count == 1 ? L("1 sesión abierta") : L("\(model.sessions.count) sesiones abiertas"), controller, more: L("Abrir en Macman"), .agents)
        if model.sessions.count > IslandMetrics.allRows { ScrollView { list } } else { list }
        Spacer(minLength: 0)
    }
    private var list: some View { VStack(spacing: 0) { ForEach(model.ordered) { IslandSessionRow(s: $0, model: model, controller: controller) } } }
}

struct ExpandedView: View {
    let model: IslandModel
    let controller: IslandController
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: IslandMetrics.gap) {
            switch model.page {
            case .power: power
            case .awake: awake
            case .pomodoro: PomodoroPage(model: model, controller: controller)
            case .sessions: IslandSessionsPage(model: model, controller: controller)
            case .profiles: ProfilesPage(model: model, controller: controller)
            case .memory, .cpu: AppsPage(byCPU: model.page == .cpu, model: model, controller: controller, store: store)
            case .disk: DiskPage(controller: controller)
            case .scan: ScanPage(controller: controller)
            case .main:
                if !model.prefs.widgets.isEmpty {
                    HStack(spacing: 8) { ForEach(model.prefs.widgets) { w in WidgetView(widget: w, store: store, open: w.page == nil && w.section == nil ? nil : { controller.open(w) }) } }
                        .frame(height: IslandMetrics.widget)
                }
                sessions
                if let t = model.media { MediaCard(track: t, controller: controller) }
                if !model.tools.isEmpty {
                    HStack(spacing: 8) { ForEach(model.tools) { t in
                        if t == .pomodoro, let p = model.pomodoro { PomodoroTool(p: p) { controller.use(t) } } else { ToolButton(tool: t, awake: t == .awake ? model.awakeUntil : nil) { controller.use(t) } }
                    } }
                        .frame(height: IslandMetrics.tools)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, IslandMetrics.bottom)
    }

    @ViewBuilder private var sessions: some View {
        let rows = model.rows
        VStack(spacing: 0) {
            if rows.isEmpty {
                if model.sessions.isEmpty { Text("No hay sesiones de IA abiertas")
                    .foregroundStyle(.white.opacity(0.5)).frame(height: IslandMetrics.row) }
            }
            ForEach(rows) { IslandSessionRow(s: $0, model: model, controller: controller) }
            if model.more > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 11)).foregroundStyle(.white.opacity(0.4)).frame(width: 22).accessibilityHidden(true)
                    Text(model.moreText).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                    Spacer(minLength: 6)
                    IslandButton(L("Ver todas"), quiet: true) { controller.open(IslandPage.sessions) }
                }
                .frame(height: IslandMetrics.row)
            }
        }
    }

    @ViewBuilder private var awake: some View {
        PageHeader(L("Mantener despierto"), controller)
        HStack(spacing: 8) {
            ForEach(KeepAwake.choices, id: \.title) { c in
                IslandTile(icon: c.seconds == nil ? "infinity" : "cup.and.saucer.fill", title: c.title, help: L("Mantener despierto: \(c.title)")) { controller.stayAwake(c.seconds) }
            }
            if model.awakeUntil != nil {
                IslandTile(icon: "moon.fill", title: L("Ya puede dormir"), help: L("Dejar que el Mac se duerma como siempre"), tint: .yellow) { KeepAwake.shared.stop(); controller.back() }
            }
        }
        .frame(maxHeight: .infinity)
        Text(model.powerError ?? model.awakeUntil.map { $0 == .distantFuture ? L("Despierto hasta que lo quites.") : L("Despierto \(awakeText($0)) más. Elige otro tiempo para cambiarlo.") }
             ?? L("La pantalla no se apagará sola. Con batería, gasta más."))
            .font(.system(size: 11)).foregroundStyle(model.powerError == nil ? .white.opacity(0.6) : .orange).frame(height: IslandMetrics.tools)
    }

    @ViewBuilder private var power: some View {
        PageHeader(L("Reposo, reiniciar o apagar"), controller)
        HStack(spacing: 8) {
            ForEach(PowerAction.allCases) { a in
                let sure = model.armed == a
                IslandTile(icon: a.icon, title: sure ? L("¿\(a.title)? Pulsa otra vez") : a.title, help: sure ? L("Confirmar: \(a.help)") : a.help,
                           background: sure ? .red.opacity(0.75) : nil) { controller.power(a) }
            }
        }
        .frame(maxHeight: .infinity)
        Text(model.powerError ?? PowerAction.note(busy: model.sessions.filter(\.isBusy).count))
            .font(.system(size: 11)).foregroundStyle(model.powerError == nil ? .white.opacity(0.6) : .orange)
            .lineLimit(1).minimumScaleFactor(0.85)
            // under the button that opened this page: a double click there must not press anything
            .frame(height: IslandMetrics.tools)
    }
}

struct ToolButton: View {
    let tool: IslandTool
    let awake: Date?            // until when, if this is that button and it is on
    let run: () -> Void
    var body: some View {
        if let awake {
            TimelineView(.periodic(from: .now, by: 15)) { t in
                let left = awakeText(awake, now: t.date)
                IslandTile(icon: tool.icon, title: left, help: awake == .distantFuture ? L("El Mac no se duerme hasta que lo quites. Pulsa para cambiarlo") : L("El Mac no se duerme durante \(left) más. Pulsa para cambiarlo"), tint: .yellow, run: run)
            }
        } else {
            let mb = tool == .clean ? CleanEstimate.shared.plan?.safeMB ?? 0 : 0
            IslandTile(icon: tool.icon, title: mb >= 500 ? L("Liberar ") + fmtDisk(mb: mb) : tool.title, help: tool.help, run: run)
        }
    }
}

/// The top of the open island: how the Mac is in a few words and what solves it.
struct SummaryBar: View {
    let model: IslandModel
    let controller: IslandController
    let notch: CGFloat
    private var live: LiveStats { .shared }

    var body: some View {
        let waiting = model.ordered.filter(\.isWaiting)
        let s = IslandSummary(mem: live.memLevel, disk: live.diskLevel, cpuBusy: live.cpuBusy, waiting: waiting.count, busy: model.sessions.filter(\.isBusy).count)
        let mood = Mood(s.level, load: live.memTotalGB > 0 ? live.memUsedGB / live.memTotalGB : 0, faces: model.prefs.faces)
        HStack(spacing: 6) {
            if s.waits { Image(systemName: "bubble.left.fill").font(.system(size: 13)).foregroundStyle(Color.waits).accessibilityHidden(true) }
            else { Text(mood.face).font(.system(size: 14)).fixedSize().accessibilityHidden(true) }
            Text(s.text).font(.system(size: 12, weight: .semibold)).foregroundStyle(s.waits ? Color.waits : (s.level == .ok ? .white : s.level.color)).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: notch)
            if s.waits, let first = waiting.first {
                IslandButton(waiting.count == 1 ? L("Ir") : L("Ir a la primera"), tint: .waits, main: true) { controller.visit(first) }.accessibilityLabel("Ir a \(first.label)")
            } else if let p = s.page {
                if p != model.page {
                    // with what it would free, once measured; until then, to the page that measures it
                    let mb = CleanEstimate.shared.plan?.safeMB ?? 0
                    if p != .disk { IslandButton(L("Ver apps"), tint: s.level.color, main: true) { controller.open(p) } }
                    else if mb >= 500 { IslandButton(L("Liberar ") + fmtDisk(mb: mb), tint: s.level.color, main: true) { controller.use(.clean) } }
                    else { IslandButton(L("Ver qué ocupa"), tint: s.level.color, main: true) { controller.open(p) } }
                }
            } else {
                // what was beside the notch and no card repeats
                ForEach((model.prefs.left + model.prefs.right).filter { w in w != .sessions && !model.prefs.widgets.contains { $0.rawValue == w.rawValue } }.prefix(2)) {
                    WingView(wing: $0, model: model).frame(width: IslandMetrics.cell($0, model), alignment: .leading)
                }
            }
            Button { controller.open(.profiles) } label: {
                Image(systemName: model.prefs.profile == .normal ? "gearshape" : model.prefs.profile.icon).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).frame(width: 28).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Perfil \(model.prefs.profile.title). Cambiarlo o personalizar la isla").accessibilityLabel("Perfil \(model.prefs.profile.title). Cambiarlo o personalizar la isla")
        }
    }
}

struct PageHeader: View {
    let title: String, controller: IslandController, more: String?, section: Section
    init(_ title: String, _ controller: IslandController, more: String? = nil, _ section: Section = .home) {
        self.title = title; self.controller = controller; self.more = more; self.section = section
    }
    var body: some View {
        HStack {
            Button { controller.back() } label: { Label(title, systemImage: "chevron.left").frame(maxHeight: .infinity).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(L("Volver. ") + title)
            Spacer()
            if let more { IslandButton(more, quiet: true) { controller.leave(to: section) } }
        }
        .frame(height: 30)
    }
}

/// What uses most memory or CPU, and a button to close what can be closed.
struct AppsPage: View {
    let byCPU: Bool
    let model: IslandModel
    let controller: IslandController
    @ObservedObject var store: Store

    var body: some View {
        let list = IslandController.appRows(store.apps, byCPU: byCPU, order: model.appOrder)
        let cores = max(1, ProcessInfo.processInfo.processorCount)
        PageHeader(byCPU ? L("Lo que más procesador usa") : L("Lo que más memoria usa"), controller, more: L("Ver todo"), .performance)
        VStack(spacing: 0) {
            if store.apps.isEmpty { ProgressView().controlSize(.small).frame(height: IslandMetrics.row) }
            ForEach(list.prefix(IslandMetrics.pageRows)) { a in
                HStack(spacing: 8) {
                    AppIcon(app: a.app, bundle: a.bundle, size: 18).frame(width: 22).accessibilityHidden(true)
                    Text(friendlyApp(a.app)).lineLimit(1)
                    Spacer(minLength: 6)
                    // of the whole Mac, like the card
                    Text(byCPU ? "\(Int((Double(a.cpu_pct) / Double(cores)).rounded()))%" : fmtMem(a.memory_mb)).foregroundStyle(.white.opacity(0.7))
                    ZStack(alignment: .trailing) {
                        Color.clear                     // keeps the figures in one column
                        if model.closing.contains(a.app) { Text("Cerrando…").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)) }
                        else if model.stillOpen.contains(a.app) { Text("Sigue abierta").font(.system(size: 11)).foregroundStyle(.orange).fixedSize().help("Puede estar preguntándote si guardas algo") }
                        else if isQuittable(a), !model.hosts.contains(a.bundle ?? "") {
                            let sure = model.armedQuit == a.app
                            IslandButton(sure ? L("¿Seguro?") : L("Cerrar"), tint: sure ? .red.opacity(0.75) : nil) { controller.quit(a) }
                                .accessibilityLabel(sure ? "Confirmar: cerrar \(friendlyApp(a.app))" : "Cerrar \(friendlyApp(a.app))")
                        }
                    }
                    .frame(width: 74)
                }
                .frame(height: IslandMetrics.row)
            }
        }
        Spacer(minLength: 0)
    }
}

/// What can be deleted without losing anything, and what the swap takes.
struct DiskPage: View {
    let controller: IslandController
    private var live: LiveStats { .shared }
    private var estimate: CleanEstimate { .shared }

    var body: some View {
        let safe = (estimate.plan?.safe ?? []).sorted { $0.mb > $1.mb }, swap = live.swapGB >= 2
        PageHeader(L("Disco: \(fmtDisk(live.diskFreeGiB)) libres"), controller, more: L("Ver todo"), .space)
        VStack(spacing: 0) {
            if let plan = estimate.plan, plan.safeMB > 0 {
                row("sparkles", L("Se puede borrar sin perder nada"), fmtDisk(mb: plan.safeMB)) { IslandButton(L("Liberar")) { controller.use(.clean) } }
            } else if estimate.running {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Midiendo qué se puede borrar…").foregroundStyle(.white.opacity(0.6)); Spacer() }
                    .frame(height: IslandMetrics.row)
            } else {
                row("sparkles", estimate.failed ? L("No pude medir qué se puede borrar") : L("No queda nada que se regenere solo"), "") { EmptyView() }
            }
            ForEach(safe.prefix(IslandMetrics.pageRows - (swap ? 2 : 1)), id: \.key) { c in
                row(nil, c.label, fmtDisk(mb: c.mb)) { EmptyView() }
            }
            if swap {
                row("memorychip", L("Lo usa la memoria que no cabe en la RAM"), fmtDisk(live.swapGB)) { IslandButton(L("Ver apps")) { controller.open(IslandPage.memory) } }
            }
        }
        Spacer(minLength: 0)
    }

    private func row(_ icon: String?, _ title: String, _ value: String, @ViewBuilder _ button: () -> some View) -> some View {
        HStack(spacing: 8) {
            ZStack { Color.clear; if let icon { Image(systemName: icon).font(.system(size: 12)) } }.frame(width: 22).accessibilityHidden(true)
            Text(title).lineLimit(1).foregroundStyle(.white.opacity(icon == nil ? 0.6 : 1))
            Spacer(minLength: 6)
            Text(value).foregroundStyle(.white.opacity(0.7))
            ZStack(alignment: .trailing) { Color.clear; button() }.frame(width: 74)
        }
        .frame(height: IslandMetrics.row)
    }
}

struct IslandTile: View {
    let icon: String, title: String, help: String
    var tint = Color.white
    var background: Color?
    let run: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: run) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 15)).foregroundStyle(tint).frame(height: 20)      // symbols differ in height: the words stay in line
                Text(title).font(.system(size: 11)).foregroundStyle(background == nil ? .white.opacity(0.8) : (tint == .black ? .black : .white)).lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(background ?? .white.opacity(hover ? 0.18 : 0.08), in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct WidgetView: View {
    let widget: IslandWidget
    @ObservedObject var store: Store
    var open: (() -> Void)?          // nil: there is nothing more to see
    @State private var hover = false
    private var live: LiveStats { .shared }

    private struct Reading { var title: String; var value: String; var detail: String; var level = Level.ok; var fraction: Double?; var codex: Bool? }

    private var reading: Reading {
        switch widget {
        case .memory:
            // what is used goes first everywhere: beside the notch, on the cards and in their bars
            let part = live.memTotalGB > 0 ? live.memUsedGB / live.memTotalGB : 0
            return Reading(title: L("Memoria RAM"), value: L("\(Int((part * 100).rounded()))% usada"), detail: String(format: L("%.1f de %.0f"), live.memUsedGB, live.memTotalGB) + [" GB", L(" · exigida"), L(" · al límite")][live.memLevel.rawValue],
                           level: live.memLevel, fraction: part)
        case .cpu:
            return Reading(title: L("Procesador"), value: live.cpuPct.map { L("\($0)% usado") } ?? "–", detail: L("\(ProcessInfo.processInfo.processorCount) núcleos"),
                           level: live.cpuLevel, fraction: Double(live.cpuPct ?? 0) / 100)
        case .disk:
            let part = live.diskTotalGiB > 0 ? 1 - live.diskFreeGiB / live.diskTotalGiB : 0, free = fmtDisk(live.diskFreeGiB)
            let detail = live.diskMinutesLeft.map { L("\(free) · lleno en ~\($0) min") } ?? L("\(free) libres de \(fmtDisk(live.diskTotalGiB).dropLast(3))")
            return Reading(title: L("Disco"), value: L("\(Int((part * 100).rounded()))% lleno"), detail: detail, level: live.diskLevel, fraction: part)
        case .swap: return Reading(title: "Swap", value: String(format: "%.1f GB", live.swapGB), detail: L("memoria en disco"))
        case .network: return Reading(title: L("Red"), value: "↓ " + fmtRate(live.netDown), detail: "↑ " + fmtRate(live.netUp))
        case .battery:
            guard let b = live.battery else { return Reading(title: L("Batería"), value: "–", detail: L("sin batería")) }
            return Reading(title: L("Batería"), value: "\(b.pct)%", detail: b.charging ? L("conectada") : L("en uso"),
                           level: b.pct <= 15 && !b.charging ? .busy : .ok, fraction: Double(b.pct) / 100)
        case .account:
            guard let a = store.full?.agents.limits?.best else { return Reading(title: L("Cuenta de IA"), value: "–", detail: L("sin datos de límites")) }
            return Reading(title: store.identity(a.key).name, value: L("\(a.used)% usado"), detail: L("5 h \(a.five)% · semana \(a.week)%"),
                           level: a.used >= 90 ? .danger : (a.used >= 70 ? .busy : .ok), fraction: Double(a.used) / 100, codex: store.identity(a.key).isCodex)
        case .topApp:
            guard let a = store.apps.first else { return Reading(title: L("Lo que más usa"), value: "–", detail: "") }
            return Reading(title: L("Lo que más usa"), value: friendlyApp(a.app), detail: fmtMem(a.memory_mb))
        case .spend:
            return Reading(title: L("IA, últimas 5 h"), value: fmtUSD(store.full?.agents.claude["5h"]?.usd ?? 0), detail: L("equivalente en la API"))
        case .uptime:
            let h = Int(ProcessInfo.processInfo.systemUptime / 3600)
            return Reading(title: L("Encendido"), value: h >= 48 ? L("\(h / 24) días") : "\(h) h", detail: h > 72 ? L("reiniciar lo refresca") : "")
        case .active:
            guard let t = store.full?.active, t.on || t.today.secs > 0 else { return Reading(title: L("Tu tiempo hoy"), value: "–", detail: L("sin datos")) }
            return Reading(title: L("Tu tiempo hoy"), value: fmtHours(t.today.secs), detail: t.today.first.map { L("desde las \(fmtTime($0))") } ?? "")
        }
    }

    var body: some View {
        let r = reading, label = "\(r.title): \(r.value), \(r.detail)" + (r.level == .ok ? "" : ", \(r.level.spoken)")
        if let open {
            Button(action: open) { card(r).contentShape(Rectangle()) }
                .buttonStyle(.plain).onHover { hover = $0 }
                .help(widget == .account ? "\(r.title): tu cuenta de IA con más margen ahora. Ver todas" : "Ver el detalle")
                .accessibilityLabel(label)
        } else {
            card(r).accessibilityElement(children: .ignore).accessibilityLabel(label)
        }
    }

    private func card(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if let c = r.codex { ProviderBadge(isCodex: c, size: 12) }
                ViewThatFits(in: .horizontal) {        // a long account name: its first word, better than half of the second
                    Text(r.title).lineLimit(1)
                    Text(r.title.split(separator: " ").first.map(String.init) ?? "").lineLimit(1)
                }
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                Spacer(minLength: 0)
                if r.level != .ok { LevelDot(level: r.level, size: 8) }
                if open != nil { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(hover ? 0.9 : 0.4)) }
            }
            Text(r.value).font(.system(size: 16, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
            Text(r.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(alignment: .bottomLeading) {
            if let f = r.fraction {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(r.level == .ok ? Color.white.opacity(0.55) : r.level.color).frame(width: max(3, (g.size.width - 20) * min(max(f, 0), 1)))
                    }
                    .frame(width: g.size.width - 20, height: 3)
                    .offset(x: 10, y: g.size.height - 8)
                }
            }
        }
        .background(.white.opacity(hover ? 0.18 : 0.08), in: .rect(cornerRadius: 12))
    }
}

func fmtRate(_ kb: Int) -> String { kb >= 1000 ? String(format: "%.1f MB/s", Double(kb) / 1000) : "\(kb) KB/s" }

// MARK: - Settings

struct IslandSettings: View {
    @State private var p = IslandPrefs.load()
    @State private var faces = IslandPrefs.load().faces.joined()
    @AppStorage("islandBatteryAuto") private var batteryAuto = false

    var body: some View {
        Group {
            SwiftUI.Section {
                Toggle("Mostrar la isla", isOn: $p.enabled)
                Text("Un panel junto al notch (o arriba, en una pantalla sin notch) con lo que elijas. Pasa el puntero para abrirlo; un clic lo deja fijo.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if p.enabled {
                SwiftUI.Section("Perfil") {
                    IslandPreview(prefs: p)
                    Picker("Perfil", selection: Binding(get: { p.profile }, set: { p = p.switching(to: $0) })) {
                        ForEach(IslandProfile.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    HStack {
                        Text(p.profile.help + L(" Lo que cambies abajo se guarda en este perfil.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Restablecer") { p = p.restored }.disabled(p == p.restored).help("Dejar el perfil \(p.profile.title) como venía")
                    }
                    Toggle("Usar «Batería» al desconectar el cargador", isOn: $batteryAuto)
                }
                SwiftUI.Section("Cuándo y dónde") {
                    Picker("Mostrar", selection: $p.always) { Text("Siempre").tag(true); Text("Solo cuando pase algo").tag(false) }
                    Picker("Pantalla", selection: $p.screen) { Text("Todas").tag("all"); Text("Solo la que tiene notch").tag("notch"); Text("Solo la principal").tag("main") }
                    Picker("Abrir", selection: $p.hover) { Text("Al pasar el puntero o con un clic").tag(true); Text("Solo con un clic").tag(false) }
                    Toggle("También en pantalla completa", isOn: $p.fullscreen)
                }
                SwiftUI.Section("Cerrada: arrastra para elegir qué se ve y en qué orden") {
                    ChipBoard(kind: "wing", names: [L("Izquierda"), L("Derecha")], zones: [p.left, p.right], all: IslandWing.allCases, max: IslandWing.maxPerSide, title: \.title) {
                        var q = p; q.left = $0[0]; q.right = $0[1]; p = q
                    }
                    Picker("Estilo", selection: $p.style) { ForEach(IslandStyle.allCases) { Text($0.title).tag($0) } }
                    if p.style != .icon {
                        TextField("Caras (cinco emojis)", text: $faces)
                            .onChange(of: faces) { _, v in if IslandPrefs.valid(faces: v.map(String.init)) { p.faces = v.map(String.init) } }
                        Text(IslandPrefs.valid(faces: faces.map(String.init)) ? zip(p.faces, Mood.words).map { $0 + " " + $1 }.joined(separator: " · ")
                             : L("Escribe cinco emojis seguidos, de «poco usado» a «al límite»."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("También puedes pedírselo al asistente: «pon la batería a la izquierda», «usa gatos en vez de caras».")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Pedírselo") { Router.shared.showChat = true }
                    }
                }
                SwiftUI.Section("Abierta") {
                    ChipBoard(kind: "widget", names: [L("Tarjetas")], zones: [p.widgets], all: IslandWidget.allCases, max: IslandWidget.maxCount, title: \.title) { p.widgets = $0[0] }
                }
                SwiftUI.Section {
                    ChipBoard(kind: "tool", names: [L("Botones")], zones: [p.tools], all: IslandTool.allCases, max: IslandTool.maxCount, title: \.title) { p.tools = $0[0] }
                }
                SwiftUI.Section("Lo que suena") {
                    Toggle("Mostrar la música o el video que está sonando", isOn: $p.media)
                    Text("La carátula con la isla cerrada; el título y los controles al abrirla. Vale para Spotify, YouTube en el navegador y otras apps. Se lee en tu Mac: no se guarda ni se envía. Un botón deja la canción o el video de YouTube bajo la isla, en tres tamaños.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                SwiftUI.Section("Avisarme en la isla") {
                    Toggle("Una sesión de Claude espera mi respuesta", isOn: $p.eventWaiting)
                    Toggle("Una sesión de Claude termina una tarea larga", isOn: $p.eventFinished)
                    Toggle("Avisos del Mac (lo crítico llega además como notificación)", isOn: $p.eventAlerts)
                }
            }
        }
        .onChange(of: p) { old, v in
            v.save()
            if old.profile != v.profile || old.faces != v.faces, faces != v.faces.joined() { faces = v.faces.joined() }
        }
        // changed from the chat while this is on screen
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            let now = IslandPrefs.load()
            if now != p { p = now; faces = now.faces.joined() }
        }
    }
}
