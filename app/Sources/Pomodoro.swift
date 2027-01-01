import AppKit
import SwiftUI

// The pomodoro of the island: a stretch of work, a short break, and a long one after every four.
// The break starts by itself; the next stretch waits for a click, so it never runs with nobody there.
// Only the finished ones count, for the dots, the long break and today's total. Leaving one early counts
// from 90 % on: 23 of 25 min are a pomodoro, 5 s are not.

struct Pomodoro: Equatable, Codable {
    enum Phase: String, Codable { case focus, rest, longRest }
    /// Minutes of each phase.
    struct Plan: Equatable, Codable {
        let focus: Int, rest: Int, longRest: Int
        init(focus: Int, rest: Int, longRest: Int) { self.focus = focus; self.rest = rest; self.longRest = longRest }
        /// Only the two that are chosen: the long break is three short ones, up to half an hour.
        init(focus: Int, rest: Int) {
            let f = min(max(focus, Pomodoro.focusRange.lowerBound), Pomodoro.focusRange.upperBound), r = min(max(rest, Pomodoro.restRange.lowerBound), Pomodoro.restRange.upperBound)
            self.init(focus: f, rest: r, longRest: max(r, min(30, r * 3)))
        }
    }
    static let plans = [Plan(focus: 25, rest: 5, longRest: 15), Plan(focus: 50, rest: 10, longRest: 20), Plan(focus: 15, rest: 3, longRest: 10)]
    static let focusRange = 5...120, restRange = 1...60
    static let perSet = 4
    static let forgottenAfter: TimeInterval = 2 * 3600
    static let nearlyDone = 0.9

    let plan: Plan
    private(set) var phase = Phase.focus
    private(set) var done = 0                    // the finished ones; a skipped one is not
    private(set) var end: Date?                  // nil: paused
    private var left: TimeInterval = 0           // while paused
    private var pausedAt: Date?

    init(_ plan: Plan, now: Date = Date()) {
        self.plan = plan
        end = now.addingTimeInterval(length)
    }

    var paused: Bool { end == nil }
    /// The stretch of work is running: the time not to be interrupted.
    var working: Bool { phase == .focus && !paused }
    /// The number of the one going on, or of the last one finished.
    var round: Int { done + (phase == .focus ? 1 : 0) }
    /// How many of the set are finished, for the dots.
    var inSet: Int { phase == .longRest ? Self.perSet : done % Self.perSet }
    var length: TimeInterval { Double(phase == .focus ? plan.focus : (phase == .rest ? plan.rest : plan.longRest)) * 60 }
    /// A stretch of work that has not begun: it waits for the user after a break.
    var ready: Bool { paused && phase == .focus && left == length }
    func remaining(_ now: Date = Date()) -> TimeInterval { max(0, end?.timeIntervalSince(now) ?? left) }
    func forgotten(_ now: Date = Date()) -> Bool { pausedAt.map { now.timeIntervalSince($0) > Self.forgottenAfter } ?? false }

    mutating func pause(_ now: Date = Date()) {
        guard !paused else { return }
        (left, end, pausedAt) = (remaining(now), nil, now)
    }
    mutating func resume(_ now: Date = Date()) {
        guard paused else { return }
        (end, pausedAt) = (now.addingTimeInterval(left), nil)
    }
    /// The minutes worked, if leaving it now counts as finished.
    func counted(_ now: Date = Date()) -> Int? {
        let worked = length - remaining(now)
        return phase == .focus && worked >= length * Self.nearlyDone ? Int(worked / 60) : nil
    }
    /// On to the next phase before its time. The minutes worked, if that one counts as finished.
    @discardableResult mutating func next(running: Bool, _ now: Date = Date()) -> Int? {
        let worked = counted(now)
        move(worked != nil, running: running, now)
        return worked
    }
    /// Its time is up. If the Mac slept through the end, nobody was here: it does not count, and the break waits too.
    @discardableResult mutating func finish(_ now: Date = Date()) -> Int? {
        let here = now.timeIntervalSince(end ?? now) < 60, counts = phase == .focus && here
        move(counts, running: phase == .focus && here, now)
        return counts ? plan.focus : nil
    }
    private mutating func move(_ counts: Bool, running: Bool, _ now: Date) {
        if counts { done += 1 }
        phase = phase != .focus ? .focus : (counts && done % Self.perSet == 0 ? .longRest : .rest)
        (left, end, pausedAt) = (length, nil, now)
        if running { resume(now) }
    }

    var title: String { phase == .focus ? L("Pomodoro \(round)") : (phase == .rest ? L("Descanso") : L("Descanso largo")) }
    var icon: String { ready ? "play.fill" : paused ? "pause.fill" : (phase == .focus ? "timer" : "cup.and.saucer.fill") }
    var color: Color { phase == .focus ? Self.work : .mint }
    static let work = Color(red: 1, green: 0.5, blue: 0.42)
    /// Whole minutes, rounded up: it says 25 when it starts and 1 during the last one.
    func minutes(_ now: Date = Date()) -> Int { Int((remaining(now) / 60).rounded(.up)) }
    func clock(_ now: Date = Date()) -> String { let s = Int(remaining(now).rounded(.up)); return String(format: "%d:%02d", s / 60, s % 60) }
    /// When `minutes` changes, so what shows it is drawn once a minute.
    var ticks: Date { end.map { $0.addingTimeInterval(-Double(minutes()) * 60) } ?? Date() }
}

/// Kept in the settings: the user's own times, the one going on and the ones of today.
extension Pomodoro {
    static func own(_ d: UserDefaults = .standard) -> Plan {
        Plan(focus: d.object(forKey: "pomodoroWork") as? Int ?? 45, rest: d.object(forKey: "pomodoroBreak") as? Int ?? 10)
    }

    /// The one that starts with these minutes of work: the user's own times first, then those that come with it.
    static func plan(focus: Int, rest: Int?, _ d: UserDefaults = .standard) -> Plan {
        if let rest { return Plan(focus: focus, rest: rest) }
        return ([own(d)] + plans).first { $0.focus == focus } ?? Plan(focus: focus, rest: Int((Double(focus) / 5).rounded()))
    }

    static func keep(_ p: Pomodoro?, _ d: UserDefaults = .standard) {
        if let p, let data = try? JSONEncoder().encode(p) { d.set(data, forKey: "pomodoroNow") } else { d.removeObject(forKey: "pomodoroNow") }
    }

    /// The one that was going when the app closed (an update opens it again): only if it has not ended meanwhile.
    static func kept(_ d: UserDefaults = .standard, now: Date = Date()) -> Pomodoro? {
        guard let data = d.data(forKey: "pomodoroNow"), let p = try? JSONDecoder().decode(Pomodoro.self, from: data),
              min(p.plan.focus, p.plan.rest, p.plan.longRest) > 0, p.end.map({ $0 > now }) ?? !p.forgotten(now) else { return nil }
        return p
    }
}

struct PomodoroDay: Codable, Equatable {
    var day: String, count = 0, minutes = 0

    static func today(_ d: UserDefaults = .standard, now: Date = Date()) -> PomodoroDay {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now), day = "\(c.year!)-\(c.month!)-\(c.day!)"
        let kept = d.data(forKey: "pomodoroDay").flatMap { try? JSONDecoder().decode(PomodoroDay.self, from: $0) }
        return kept?.day == day ? kept! : PomodoroDay(day: day)
    }
    static func add(_ minutes: Int, _ d: UserDefaults = .standard, now: Date = Date()) {
        var t = today(d, now: now)
        t.count += 1; t.minutes += minutes
        keep(t, d)
    }
    static func keep(_ t: PomodoroDay, _ d: UserDefaults = .standard) { if let data = try? JSONEncoder().encode(t) { d.set(data, forKey: "pomodoroDay") } }
    var text: String { count == 1 ? L("Hoy: 1 pomodoro · \(fmtSpan(minutes * 60))") : L("Hoy: \(count) pomodoros · \(fmtSpan(minutes * 60))") }
}

extension IslandController {
    func set(_ p: Pomodoro?) {
        model.pomodoro = p
        Pomodoro.keep(p)
        pomodoroEnd?.cancel()
        if let end = p?.end {
            pomodoroEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                if !Task.isCancelled { self?.pomodoroFinished() }
            }
        }
        update()
        hushChanged()
    }

    func changePomodoro(_ change: (inout Pomodoro) -> Void) {
        guard var p = model.pomodoro else { return }
        change(&p)
        set(p)
    }

    func startPomodoro(_ plan: Pomodoro.Plan) { set(Pomodoro(plan)); back() }
    func stopPomodoro() { if let min = model.pomodoro?.counted() { PomodoroDay.add(min) }; set(nil); if model.page == .pomodoro { back() } }
    func skipPhase() { changePomodoro { if let min = $0.next(running: true) { PomodoroDay.add(min) } } }

    private func pomodoroFinished() {
        guard let was = model.pomodoro else { return }
        var counted: Int?
        changePomodoro { counted = $0.finish() }
        guard let p = model.pomodoro else { return }
        if let counted { PomodoroDay.add(counted) }
        if !inCall { NSSound(named: "Glass")?.play() }      // an open microphone would pick it up
        if was.phase == .focus {
            let min = Int(p.length / 60)
            show(IslandPeek(icon: "cup.and.saucer.fill", color: p.color, title: counted == nil ? L("El pomodoro acabó con el Mac dormido") : L("\(was.title) terminado"),
                            detail: counted == nil ? L("No cuenta. Descansa \(min) min cuando quieras") : L("Descansa \(min) min"), button: L("Ver"), insists: true, stillTrue: { [weak self] in self?.model.pomodoro == p }) { [weak self] in
                _ = self?.openByVoice(.pomodoro)
            }, seconds: 12)
        } else {
            show(IslandPeek(icon: "timer", color: p.color, title: L("Se acabó el descanso"), detail: L("Empieza el siguiente cuando quieras"), button: L("Empezar"), insists: true, acts: true, stillTrue: { [weak self] in self?.model.pomodoro == p }) { [weak self] in
                // it may be pressed late, with another one already going
                if self?.model.pomodoro == p { self?.changePomodoro { $0.resume() } }
            }, seconds: 20)
        }
    }
}

/// Beside the notch, while there is one: how much is left, as a ring and in minutes.
struct PomodoroCell: View {
    let p: Pomodoro
    var body: some View {
        HStack(spacing: 4) { PomodoroRing(p: p, size: 14); PomodoroMinutes(p: p) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(p.title + ", " + L("quedan \(p.minutes()) min") + (p.paused ? ", " + L("En pausa").lowercased() : ""))
            .frame(width: IslandMetrics.pomodoroCell, alignment: .leading)
    }
}

/// Drawn once a minute, like the minutes.
struct PomodoroRing: View {
    let p: Pomodoro, size: CGFloat
    var body: some View {
        TimelineView(.periodic(from: p.ticks, by: 60)) { _ in
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: size / 7)
                Circle().trim(from: 0, to: p.remaining() / p.length).stroke(p.color, style: StrokeStyle(lineWidth: size / 7, lineCap: .round)).rotationEffect(.degrees(-90))
                // the shape tells work from rest, not only the color
                if p.paused || p.phase != .focus { Image(systemName: p.icon).font(.system(size: size * 0.43)).foregroundStyle(p.color) }
            }
            .frame(width: size, height: size)
        }
    }
}

struct PomodoroMinutes: View {
    let p: Pomodoro
    var body: some View {
        TimelineView(.periodic(from: p.ticks, by: 60)) { _ in
            let min = p.minutes()
            Text(verbatim: "\(min) min").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.paused ? .white.opacity(0.6) : p.color).lineLimit(1).minimumScaleFactor(0.7).rolls(min)
        }
    }
}

/// Its button on the open island.
struct PomodoroTool: View {
    let p: Pomodoro
    let run: () -> Void
    var body: some View {
        TimelineView(.periodic(from: p.ticks, by: 60)) { _ in
            IslandTile(icon: p.icon, title: p.ready ? L("Empezar") : "\(p.minutes()) min", help: p.title + ": " + L("quedan \(p.minutes()) min") + L(". Pulsa para pausarlo o terminarlo"), tint: p.color, run: run)
        }
    }
}

/// One way to split the time: the minutes of work are what tells them apart.
struct PlanTile: View {
    let plan: Pomodoro.Plan
    var own = false              // the user's times, from the settings
    let run: () -> Void
    @State private var hover = false
    var body: some View {
        let help = L("Empezar: \(plan.focus) min de trabajo y \(plan.rest) de descanso") + (own ? L(". Son tus tiempos: se cambian en Ajustes → Isla") : "")
        Button(action: run) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: "\(plan.focus)").font(.system(size: 28, weight: .semibold, design: .rounded)).foregroundStyle(Pomodoro.work)
                    Text(verbatim: "min").font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                }
                Text(L("y \(plan.rest) de descanso")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(hover ? 0.18 : 0.08), in: .rect(cornerRadius: 12))
            .overlay(alignment: .topTrailing) { if own { Image(systemName: "slider.horizontal.3").font(.system(size: 9)).foregroundStyle(.white.opacity(0.5)).padding(7) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .help(help).accessibilityLabel(help)
    }
}

struct PomodoroPage: View {
    let model: IslandModel
    let controller: IslandController

    var body: some View {
        let today = PomodoroDay.today()
        PageHeader(model.pomodoro?.title ?? "Pomodoro", controller, more: model.pomodoro == nil ? L("Tus tiempos") : nil, .settings)
        if let p = model.pomodoro { running(p, today) } else {
            HStack(spacing: 8) {
                ForEach(Array(Pomodoro.plans.enumerated()), id: \.offset) { _, plan in
                    PlanTile(plan: plan) { controller.startPomodoro(plan) }
                }
                PlanTile(plan: Pomodoro.own(), own: true) { controller.startPomodoro(Pomodoro.own()) }
            }
            .frame(maxHeight: .infinity)
            note(today.count > 0 ? today.text : L("Cada 4 pomodoros, un descanso más largo. La isla te avisa al cambiar."))
        }
    }

    @ViewBuilder private func running(_ p: Pomodoro, _ today: PomodoroDay) -> some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { t in
                VStack(spacing: 4) {
                    Text(p.clock(t.date)).font(.system(size: 30, weight: .semibold, design: .rounded)).foregroundStyle(p.paused ? .white.opacity(0.6) : p.color).lineLimit(1)
                    Capsule().fill(.white.opacity(0.12)).frame(width: 104, height: 3)
                        .overlay(alignment: .leading) { Capsule().fill(p.color.opacity(p.paused ? 0.5 : 1)).frame(width: max(3, 104 * (1 - p.remaining(t.date) / p.length)), height: 3) }
                    Text(p.end.map { L("Fin ") + $0.formatted(date: .omitted, time: .shortened) } ?? (p.ready ? L("Cuando quieras") : L("En pausa")))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(width: 120)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("quedan \(p.minutes(t.date)) min") + (p.paused ? ", " + L("En pausa").lowercased() : ""))
            }
            IslandTile(icon: p.paused ? "play.fill" : "pause.fill", title: p.ready ? L("Empezar") : (p.paused ? L("Continuar") : L("Pausar")), help: p.paused ? L("Que siga la cuenta") : L("Parar la cuenta sin perderla"),
                       tint: p.paused ? .black : .white, background: p.paused ? p.color : nil) {
                controller.changePomodoro { if $0.paused { $0.resume() } else { $0.pause() } }
            }
            IslandTile(icon: "forward.end.fill", title: p.phase == .focus ? L("Descansar ya") : L("Saltar descanso"), help: p.phase == .focus ? L("Terminar este pomodoro y empezar el descanso") : L("Empezar ya el siguiente pomodoro")) {
                controller.skipPhase()
            }
            IslandTile(icon: "stop.fill", title: L("Terminar"), help: L("Quitar el pomodoro")) { controller.stopPomodoro() }
        }
        .frame(maxHeight: .infinity)
        let done = p.inSet
        HStack(spacing: 5) {
            ForEach(0..<Pomodoro.perSet, id: \.self) { i in
                Circle().fill(i < done ? Pomodoro.work : .white.opacity(0.15)).frame(width: 7, height: 7)
                    .overlay { if i == done, p.phase == .focus { Circle().stroke(Pomodoro.work, lineWidth: 1.5) } }
            }
            .accessibilityHidden(true)
            note(p.phase == .longRest ? L("Completaste 4 pomodoros.") : L("\(done) de 4 para el descanso largo")).padding(.leading, 4)
            if today.count > 0 { note("·  " + today.text) }
        }
    }

    /// Under the button that opened this page: a double click there must not press anything.
    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.85).frame(height: IslandMetrics.tools)
    }
}
