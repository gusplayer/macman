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

/// Its sides and its foot, for a hairline: the top is the edge of the screen. One plain color, because a gradient
/// is painted again, by the processor, on every frame in which the island changes size.
struct IslandEdge: Shape {
    var bottom: CGFloat
    var animatableData: CGFloat { get { bottom } set { bottom = newValue } }
    func path(in r: CGRect) -> Path {
        let e = IslandMetrics.ear, b = min(bottom, r.height / 2), top = r.minY + e
        return Path { p in
            p.move(to: CGPoint(x: r.minX + e, y: top))
            p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - b))
            p.addQuadCurve(to: CGPoint(x: r.minX + e + b, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX - e - b, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - b), control: CGPoint(x: r.maxX - e, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX - e, y: top))
        }
    }
}

struct IslandRoot: View {
    let surface: IslandSurface
    let model: IslandModel
    let controller: IslandController
    let store: Store

    var body: some View {
        let shape = IslandShape(bottom: surface.mode == .compact ? 10 : 24)
        VStack(spacing: 0) {
            if surface.mode != .hidden {
                ZStack(alignment: .top) {
                    shape.fill(.black)
                    VStack(spacing: 0) {
                        bar.frame(height: strip)
                        content
                    }
                    .padding(.horizontal, IslandMetrics.ear)
                }
                .frame(width: surface.size.width, height: surface.size.height, alignment: .top)
                // over a black window the island still has an edge
                .overlay { IslandEdge(bottom: surface.mode == .compact ? 10 : 24).stroke(.white.opacity(0.13), lineWidth: 2).opacity(surface.mode == .compact ? 0 : 1).allowsHitTesting(false) }
                .clipShape(shape)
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
            if surface.mode == .expanded {        // the pages below already have the figures
                IslandTabs(model: model, controller: controller, notch: surface.geo.notch.width).transition(.reveal)
            } else if model.prefs.simple {
                // a notice comes alone: what was there is not what matters now
                if surface.mode != .peek { SimpleBar(model: model).transition(.opacity.animation(IslandMotion.fade)) }
            } else {
                if let t = model.media {
                    MediaArt(track: t, size: IslandMetrics.mediaCell).padding(.trailing, model.prefs.left.isEmpty && model.pomodoro == nil ? 0 : IslandMetrics.between)
                        .accessibilityHidden(false).accessibilityLabel((t.playing ? L("Suena: ") : L("En pausa: ")) + t.title)
                }
                if let p = model.pomodoro { PomodoroCell(p: p).padding(.trailing, model.prefs.left.isEmpty ? 0 : IslandMetrics.between) }
                WingSide(items: model.prefs.left, model: model)
                Spacer(minLength: 0)          // the notch, when there is one
                WingSide(items: model.prefs.right, model: model)
                if let c = model.call { MicMark(call: c).padding(.leading, model.prefs.right.isEmpty ? 0 : IslandMetrics.between) }
                if let t = model.media { MediaWave(playing: t.playing).frame(width: IslandMetrics.mediaCell).padding(.leading, model.prefs.right.isEmpty && model.call == nil ? 0 : IslandMetrics.between) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, surface.mode == .expanded ? 10 : IslandMetrics.edge)
        .contentShape(Rectangle())
        .onTapGesture { controller.tapBar(surface) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Abrir o cerrar la isla") { controller.tapBar(surface) }
        .opacity((surface.mode == .dictation || surface.mode == .reply) && surface.geo.notch.width == 0 ? 0 : 1)
    }

    private var strip: CGFloat { IslandMetrics.bar(surface.mode, model, notch: surface.geo.notch, bar: surface.geo.barHeight) }
    /// What there is under the strip once the island has its size.
    private var room: CGSize { CGSize(width: max(0, surface.size.width - 2 * IslandMetrics.ear), height: max(0, surface.size.height - strip)) }

    @ViewBuilder private var content: some View {
        switch surface.mode {
        case .peek: if let a = model.peek?.ask, model.peek?.veiled == false { AskCard(item: a, controller: controller).settled(room).id(a.id).transition(.opacity) } else if let p = model.peek { PeekView(peek: p, controller: controller).settled(room).id(p.id).transition(.reveal) }
        case .dictation: DictationHUD(model: model, controller: controller).settled(room).transition(.reveal)
        case .expanded: ExpandedView(model: model, controller: controller, store: store).settled(room).transition(.reveal)
        case .reply: if let r = model.reply { ReplyView(reply: r, controller: controller).settled(room).transition(.reveal) }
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
        case .memory, .cpu, .disk, .battery: gauge(GaugeReading(wing, model))
        // no percentage, so no face
        case .swap: item("arrow.triangle.swap", String(format: "%.1f GB", live.swapGB), .ok, "Swap")
        case .network: item("arrow.down", fmtRate(live.netDown), .ok, L("Descarga"))
        }
    }

    @ViewBuilder private func gauge(_ g: GaugeReading) -> some View {
        if model.prefs.style == .icon { item(g.icon, g.value, g.level, g.name) } else {
            HStack(spacing: 3) {
                Text(g.mood.face).font(.system(size: 14)).fixedSize()
                VStack(alignment: .leading, spacing: -1) {
                    Text(g.short).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                    if model.prefs.style == .face { Text(g.value).font(.system(size: 11, weight: .semibold)).foregroundStyle(g.level == .ok ? .white : g.level.color) }
                }
                .lineLimit(1).minimumScaleFactor(0.7)      // 100% fits where 99% does
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(g.name), \(g.value), \(g.mood.words)")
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

    private var sessions: some View {
        HStack(spacing: 4) {
            SessionLogos(model: model, size: 15)
            VStack(alignment: .leading, spacing: -1) {
                Text("LLM").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                Text("\(model.count.n)").font(.system(size: 11, weight: .semibold)).foregroundStyle(model.countColor).rolls(model.count.n)
            }
            .lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.spokenCount)
    }
}

/// A measure of the Mac that is a part of a whole.
@MainActor
struct GaugeReading {
    let short: String, icon: String, name: String, value: String, level: Level, mood: Mood

    init(_ w: IslandWing, _ model: IslandModel) {
        let live = LiveStats.shared
        var part: Double?, load: Double?
        switch w {
        case .cpu: (short, icon, name, level, part) = ("CPU", "cpu", L("Procesador"), live.cpuLevel, live.cpuPct.map { Double($0) / 100 })
        case .disk: (short, icon, name, level, part) = ("SSD", "internaldrive", L("Disco ocupado"), live.diskLevel, live.diskTotalGiB > 0 ? 1 - live.diskFreeGiB / live.diskTotalGiB : nil)
        case .battery:
            let b = live.battery
            (short, icon, name, part) = (L("Bat."), b?.charging == true ? "bolt.fill" : "battery.75percent", L("Batería"), b.map { Double($0.pct) / 100 })
            level = (b?.pct ?? 100) <= 15 && b?.charging != true ? .busy : .ok
            load = 1 - Double(b?.pct ?? 100) / 100          // it is the charge that is left: a full battery is the relaxed one
        default: (short, icon, name, level, part) = ("RAM", "memorychip", L("Memoria RAM usada"), live.memLevel, live.memTotalGB > 0 ? live.memUsedGB / live.memTotalGB : 0)
        }
        value = part.map { "\(Int(($0 * 100).rounded()))%" } ?? "–"
        mood = Mood(level, load: load ?? part ?? 0, faces: model.prefs.faces)
    }
}

/// Whose sessions are counted, with a mark when some answer is ready.
struct SessionLogos: View {
    let model: IslandModel, size: CGFloat
    var body: some View {
        let shown = model.shownProviders, bad = model.doneBadly
        HStack(spacing: 2) {
            if shown.contains(.claude) { ProviderBadge(isCodex: false, size: size) }
            if shown.contains(.codex) { ProviderBadge(isCodex: true, size: size) }
        }
        .opacity(model.count.kind == .open ? 0.5 : 1)
        .overlay(alignment: .bottomTrailing) {
            if !model.done.isEmpty { Image(systemName: bad ? "exclamationmark.circle.fill" : "checkmark.circle.fill").font(.system(size: 8)).foregroundStyle(.black, bad ? .orange : .green).background(.black, in: .circle).offset(x: 3, y: 2).transition(.pop()) }
        }
        .animation(IslandMotion.page, value: model.done.isEmpty)
    }
}

extension IslandModel {
    /// The color says what is counted; blue: they wait for the user; white: at work; green: finished; dimmed: only open.
    var countColor: Color {
        switch count.kind {
        case .waiting: return .waits
        case .busy: return .white
        case .done: return doneBadly ? .orange : .green
        case .open: return .white.opacity(0.6)
        }
    }
    var spokenCount: String {
        let (n, kind) = count
        return [L("\(n) sesiones de IA esperan tu respuesta"), L("\(n) sesiones de IA trabajando"), L("\(n) sesiones de IA terminaron"),
                L("\(n) sesiones de IA abiertas, sin actividad")][kind == .waiting ? 0 : (kind == .busy ? 1 : (kind == .done ? 2 : 3))]
            + (!done.isEmpty && kind != .done ? L("; \(done.count) terminaron") : "") + (doneBadly ? L("; alguna se detuvo por un error") : "")
    }
}

// MARK: - One event

/// One thing at a time: what it is, in a circle of its color, and two lines. All of it can be pressed; two
/// fingers up put it away.
struct PeekView: View {
    let peek: IslandPeek
    let controller: IslandController
    var body: some View { if let t = peek.text { QuotedPeek(peek: peek, text: t, controller: controller) } else { plain } }
    private var plain: some View {
        PeekCard(peek: peek, controller: controller) {
            HStack(spacing: 12) {
                PeekIcon(peek: peek)
                VStack(alignment: .leading, spacing: 1) {
                    Text(peek.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(peek.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 0)
                PeekEnd(peek: peek, controller: controller)
            }
            .frame(height: 58)
        }
    }
}

struct PeekIcon: View {
    let peek: IslandPeek
    static let size: CGFloat = 34
    var body: some View {
        Image(systemName: peek.icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(peek.color)
            .frame(width: Self.size, height: Self.size).background(peek.color.opacity(0.18), in: .circle).accessibilityHidden(true)
    }
}

/// Where it leads, or the button of what it does.
struct PeekEnd: View {
    let peek: IslandPeek
    let controller: IslandController
    var body: some View {
        if peek.acts { IslandButton(peek.button) { controller.press(peek) } }
        else { Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.4)).accessibilityHidden(true) }
    }
}

/// Pressed whole, except when its button changes something: that is not done with a stray click.
struct PeekCard<Content: View>: View {
    let peek: IslandPeek
    let controller: IslandController
    @ViewBuilder let content: () -> Content
    @State private var hover = false
    var body: some View {
        ZStack(alignment: .topLeading) {
            if peek.acts { padded } else {
                Button { controller.press(peek) } label: { padded.background(.white.opacity(hover ? 0.08 : 0), in: .rect(cornerRadius: 16)).contentShape(Rectangle()) }
                    .buttonStyle(.islandWide).accessibilityLabel((peek.text?.spoken ?? peek.title + ". " + peek.detail) + ". " + peek.button)
            }
            if hover {          // where macOS puts it on its notifications
                Button { controller.dismissPeek() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white).frame(width: 18, height: 18).background(Color(white: 0.3), in: .circle)
                        .padding(4).contentShape(Rectangle())
                }
                .buttonStyle(.island).offset(x: 1, y: 3).help("Descartar").transition(.pop())
            }
        }
        .padding(.horizontal, 6)
        .onHover { h in withAnimation(IslandMotion.page) { hover = h } }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Descartar") { controller.dismissPeek() }
    }
    private var padded: some View { content().padding(.leading, 10).padding(.trailing, 14).frame(maxWidth: .infinity, alignment: .leading) }
}

extension IslandController {
    func press(_ p: IslandPeek) { dismissPeek(); p.run() }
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
        .buttonStyle(.island)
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
func sessionText(_ s: LiveSession, done: Bool, failed: Bool = false, now: Date = Date()) -> String {
    let time = s.since.map { fmtSpan(max(0, Int(now.timeIntervalSince($0)))) }
    if done, !s.isWaiting, !s.isBusy { return (failed ? L("Se detuvo") : L("Terminó")) + (time.map { L(" hace ") + $0 } ?? "") }
    let what = s.isWaiting ? (waitText(s.waitingFor).hasPrefix(L("Pide")) ? L("Pide permiso") : L("Te espera")) : (s.isBusy ? L("Trabajando") : L("Inactiva"))
    return what + (time.map { " · " + $0 } ?? "")
}

/// The row leads to what was said in it; its end, to where the session is.
struct IslandSessionRow: View {
    let s: LiveSession
    let model: IslandModel
    let controller: IslandController
    @State private var hover = false
    var body: some View {
        let done = model.done[s.sessionId] != nil && !s.isWaiting && !s.isBusy, quiet = !s.isWaiting && !s.isBusy && !done, lost = model.lost == s.sessionId
        let failed = done && model.failure(s) != nil, line = model.line(s), full = model.nearlyFull(s)
        let ask = AskCenter.shared.pending(s)       // it can be answered here
        let hint = model.hint(s), what = lost ? L("No encuentro su ventana") : (ask?.fromAgent == true ? L("Un subagente pide permiso") : sessionText(s, done: done, failed: failed))
        HStack(spacing: 8) {
            Button { if let ask { AskCenter.shared.open(ask) } else { controller.openTalk(s) } } label: {
                HStack(spacing: 8) {
                    ProviderBadge(isCodex: s.provider == .codex, size: 18).opacity(quiet ? 0.5 : 1)
                        .overlay(alignment: .bottomTrailing) {      // blue bubble: it waits for you; green check: it finished. At work, the runner says it
                            if !quiet, !s.isBusy {
                                Image(systemName: s.isWaiting ? "bubble.left.fill" : (failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")).font(.system(size: 9))
                                    .foregroundStyle(s.isWaiting ? Color.waits : (failed ? .orange : .green)).padding(1).background(.black, in: .circle).offset(x: 4, y: 3)
                            }
                        }
                        .frame(width: 22)
                    Text(s.label).lineLimit(1).foregroundStyle(.white.opacity(quiet && !hover ? 0.75 : 1)).layoutPriority(1)
                    if let hint { Text(hint).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).frame(minWidth: 44, alignment: .leading) }
                    RowLine(text: line)
                    if let full { ContextMark(part: full) }
                    if s.isBusy, ask == nil { PixelRunner(pixel: 1.5, seed: s.pid) }
                    Text(what).font(.system(size: 11, weight: s.isWaiting ? .semibold : .medium)).fixedSize()
                        .foregroundStyle(lost || failed ? Color.orange : (s.isWaiting || ask != nil ? .waits : (done ? .green : .white.opacity(s.isBusy ? 0.9 : 0.6))))
                }
                .frame(height: IslandMetrics.row)
                .contentShape(Rectangle())
            }
            .buttonStyle(.islandWide)
            .help(help(ask != nil))
            .accessibilityLabel(spoken(ask != nil, hint, what))
            // bright only on what asks for something
            Button { if let ask { AskCenter.shared.open(ask) } else { controller.visit(s) } } label: {
                Group {
                    if s.isWaiting || ask != nil {
                        Text(ask == nil ? "Ir" : "Contestar").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                            .fixedSize().padding(.horizontal, 10).padding(.vertical, 4).background(Color.waits.opacity(hover ? 0.85 : 1), in: .capsule)
                    } else {
                        Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(hover ? 0.9 : 0.35)).frame(width: 22)
                    }
                }
                .frame(height: IslandMetrics.row)
                .contentShape(Rectangle())
            }
            .buttonStyle(.island)
            .help("Abrir su terminal")
            .accessibilityLabel(L("Ir a \(s.label)")).accessibilityHidden(ask != nil)      // the row does the same
        }
        .padding(.leading, 4).padding(.trailing, 6)
        .background(.white.opacity(model.selected == s.sessionId ? 0.16 : (hover ? 0.08 : 0)), in: .rect(cornerRadius: 8))
        .overlay { if model.selected == s.sessionId { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.5)) } }      // the one Return goes to
        .onHover { hover = $0 }
        .padding(.horizontal, -4)
    }

    /// With the shortcut, on the one it goes to.
    private func help(_ asks: Bool) -> String {
        let text: String = asks ? L("\(s.label), en \(s.project). Ver qué pide y contestar aquí") : model.help(s)
        guard s.isWaiting, model.ordered.first?.sessionId == s.sessionId, let key = HotKeys.shared.hint(.next) else { return text }
        return text + "\n\n" + key
    }
    private func spoken(_ asks: Bool, _ hint: String?, _ what: String) -> String {
        let name: String = asks ? L("Contestar a \(s.label)") : (model.canRead(s) ? L("Leer \(s.label)") : L("Ir a \(s.label)"))
        return [name, hint, what].compactMap { $0 }.joined(separator: ", ") + model.spoken(s)
    }
}

/// Every open session; the ones that do not fit are reached by scrolling.
struct IslandSessionsPage: View {
    let model: IslandModel
    let controller: IslandController
    var body: some View {
        PageHeader(model.sessions.count == 1 ? L("1 sesión abierta") : L("\(model.sessions.count) sesiones abiertas"), controller, more: L("Abrir en Macman"), .agents)
        if model.sessions.count > IslandMetrics.allRows { ScrollViewReader { p in ScrollView { list }.onChange(of: model.selected) { _, id in if let id { p.scrollTo(id) } } } } else { list }
        Spacer(minLength: 0)
    }
    private var list: some View { VStack(spacing: 0) { ForEach(model.ordered) { IslandSessionRow(s: $0, model: model, controller: controller) } } }
}

/// The open island: a page at a time, that comes in from the side the user goes to.
struct ExpandedView: View {
    let model: IslandModel
    let controller: IslandController
    let store: Store
    var body: some View {
        ZStack(alignment: .top) {
            IslandPageView(page: model.page, model: model, controller: controller, store: store).id(model.page).transition(.turn(model.forward))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct IslandPageView: View {
    let page: IslandPage                // its own: the one that leaves must not turn into the one that comes
    let model: IslandModel
    let controller: IslandController
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: IslandMetrics.gap) {
            switch page {
            case .power: power
            case .awake: awake
            case .pomodoro: PomodoroPage(model: model, controller: controller)
            case .time: ActiveTimePage(controller: controller)
            case .music: MediaPage(model: model, controller: controller)
            case .sessions: IslandSessionsPage(model: model, controller: controller)
            case .meanwhile: MeanwhilePage(model: model, controller: controller)
            case .profiles: ProfilesPage(model: model, controller: controller)
            case .memory, .cpu: AppsPage(byCPU: page == .cpu, model: model, controller: controller, store: store)
            case .disk: DiskPage(controller: controller)
            case .scan: ScanPage(controller: controller)
            case .ask: AskPage(controller: controller)
            case .limits: LimitsPage(model: model, controller: controller, store: store)
            case .talk: TalkPage(model: model, controller: controller)
            case .main:
                sessions
                tools
            case .mac:
                if model.prefs.widgets.isEmpty { Text("Elige qué tarjetas ver en Ajustes → Isla").foregroundStyle(.white.opacity(0.5)).frame(height: IslandMetrics.row) } else {
                    HStack(spacing: 8) { ForEach(model.prefs.widgets) { w in WidgetView(widget: w, store: store, open: w.page == nil && w.section == nil ? nil : { controller.open(w) }) } }
                        .frame(height: IslandMetrics.widget)
                }
                tools
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, IslandMetrics.bottom)
    }

    @ViewBuilder private var tools: some View {
        let l = model.tools(on: page)
        if !l.isEmpty {
            HStack(spacing: 8) { ForEach(Array(l.enumerated()), id: \.element) { i, t in
                Group { if t == .pomodoro, let p = model.pomodoro { PomodoroTool(p: p) { controller.use(t) } } else if t == .mic { MicTool(call: model.call) { controller.use(t) } } else { ToolButton(tool: t, awake: t == .awake ? model.awakeUntil : nil) { controller.use(t) } } }
                    .environment(\.keyHint, model.keyboard ? i + 1 : nil)
            } }
                .frame(height: IslandMetrics.tools)
        }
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
                    .environment(\.keyHint, model.keyboard ? KeepAwake.choices.firstIndex { $0.title == c.title }.map { $0 + 1 } : nil)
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

/// The top of the open island: what there is to see. A dot says where something asks for the user. What is wrong
/// with the Mac is said in words on its page, and on any of them if it cannot wait: pressing it leads to what solves it.
struct IslandTabs: View {
    let model: IslandModel
    let controller: IslandController
    let notch: CGFloat
    @Namespace private var space
    private var live: LiveStats { .shared }

    var body: some View {
        let s = IslandSummary(mem: live.memLevel, disk: live.diskLevel, cpuBusy: live.cpuBusy), waiting = model.sessions.contains(where: \.isWaiting)
        HStack(spacing: 2) {
            ForEach(model.tabs, id: \.self) { t in tab(t, dot: t == .main && waiting ? .waits : (t == .mac && s.level > .ok ? s.level.color : nil)) }
            Spacer(minLength: notch)
            if let p = s.page, s.level == .danger || model.tab == .mac {
                let here = p == model.page
                IslandButton(s.text, tint: s.level.color, main: true) { controller.open(p) }.disabled(here).opacity(here ? 0.5 : 1).help("Ver el detalle").transition(.pop(.trailing))
            }
            Button { controller.open(.profiles) } label: {
                Image(systemName: model.prefs.profile == .normal ? "gearshape" : model.prefs.profile.icon).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).frame(width: 30).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.island).help("Perfil \(model.prefs.profile.title). Cambiarlo o personalizar la isla").accessibilityLabel("Perfil \(model.prefs.profile.title). Cambiarlo o personalizar la isla")
        }
    }

    private func tab(_ t: IslandPage, dot: Color?) -> some View {
        let on = model.tab == t
        return Button { controller.open(t) } label: {
            Image(systemName: t.tabIcon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(on ? 1 : 0.45))
                .frame(width: 34, height: 22)
                .background { if on { Capsule().fill(.white.opacity(0.18)).matchedGeometryEffect(id: "tab", in: space) } }
                .overlay(alignment: .topTrailing) { if let dot { Circle().fill(dot).frame(width: 6, height: 6).offset(x: -5, y: 1) } }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.island)
        .help(t.tabTitle).accessibilityLabel(t.tabTitle + (t == .main && dot != nil ? ", " + model.spokenCount : "")).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct PageHeader: View {
    let title: String, controller: IslandController, more: String?, section: Section
    init(_ title: String, _ controller: IslandController, more: String? = nil, _ section: Section = .home) {
        self.title = title; self.controller = controller; self.more = more; self.section = section
    }
    var body: some View {
        HStack {
            Button { controller.back() } label: { Label(title, systemImage: "chevron.left").frame(maxHeight: .infinity).contentShape(Rectangle()) }.buttonStyle(.island).accessibilityLabel(L("Volver. ") + title)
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
            .overlay(alignment: .topLeading) { KeyHint() }
            .contentShape(Rectangle())
        }
        .buttonStyle(.island)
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

    private struct Reading { var title: String; var value: String; var detail: String; var level = Level.ok; var fraction: Double?; var codex: Bool?; var note: String? }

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
            // the one closest to stopping what is open, not the one with most room: that one is on its page
            guard let l = store.full?.agents.limits, let a = Limits.matters(l.rows(IslandController.shared.model.sessions)) else { return Reading(title: L("Cuenta de IA"), value: "–", detail: L("sin datos de límites")) }
            let id = store.identity(a.key), open = a.sessions == 1 ? L("1 sesión") : (a.sessions > 1 ? L("\(a.sessions) sesiones") : L("usado"))
            return Reading(title: id.name, value: "\(a.used)%", detail: a.next?.text() ?? (a.used == 0 ? L("sin usar") : L("sin fecha")), level: a.level, fraction: Double(a.used) / 100, codex: id.isCodex, note: l.age() ?? open)
        case .topApp:
            guard let a = store.apps.first else { return Reading(title: L("Lo que más usa"), value: "–", detail: "") }
            return Reading(title: L("Lo que más usa"), value: friendlyApp(a.app), detail: fmtMem(a.memory_mb))
        case .spend:
            return Reading(title: L("IA, últimas 5 h"), value: fmtUSD(store.full?.agents.claude["5h"]?.usd ?? 0), detail: L("equivalente en la API"))
        case .uptime:
            let h = Int(ProcessInfo.processInfo.systemUptime / 3600)
            return Reading(title: L("Encendido"), value: h >= 48 ? L("\(h / 24) días") : "\(h) h", detail: h > 72 ? L("reiniciar lo refresca") : "")
        case .active:
            guard let t = ActiveTimeLog.shared.time ?? store.full?.active, t.on || t.today.secs > 0 else { return Reading(title: L("Tu tiempo hoy"), value: "–", detail: L("sin datos")) }
            return Reading(title: L("Tu tiempo hoy"), value: fmtHours(t.today.secs), detail: t.today.first.map { L("desde las \(fmtTime($0))") } ?? "")
        }
    }

    var body: some View {
        let r = reading, label = "\(r.title): \(r.value)\(r.note.map { " " + $0 } ?? ""), \(r.detail)" + (r.level == .ok ? "" : ", \(r.level.spoken)")
        if let open {
            Button(action: open) { card(r).contentShape(Rectangle()) }
                .buttonStyle(.island).onHover { hover = $0 }
                .help(widget == .account ? "Ver todas tus cuentas de IA y cuál tiene más margen" : "Ver el detalle")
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
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(r.value).font(.system(size: 16, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
                if let n = r.note { Text(n).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.85) }
            }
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
