import AppKit
import SwiftUI

// The pomodoro of the island: a stretch of work, a short break, and a long one after every four.
// The break starts by itself; the next stretch waits for a click, so it never runs with nobody there.

struct Pomodoro: Equatable {
    enum Phase { case focus, rest, longRest }
    /// Minutes of each phase.
    struct Plan: Equatable { let focus: Int, rest: Int, longRest: Int }
    static let plans = [Plan(focus: 25, rest: 5, longRest: 15), Plan(focus: 50, rest: 10, longRest: 20), Plan(focus: 15, rest: 3, longRest: 10)]
    static let perSet = 4
    static let forgottenAfter: TimeInterval = 2 * 3600

    let plan: Plan
    private(set) var phase = Phase.focus
    private(set) var round = 1
    private(set) var end: Date?                  // nil: paused
    private var left: TimeInterval = 0           // while paused
    private var pausedAt: Date?

    init(_ plan: Plan, now: Date = Date()) {
        self.plan = plan
        end = now.addingTimeInterval(length)
    }

    var paused: Bool { end == nil }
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
    mutating func next(running: Bool, _ now: Date = Date()) {
        if phase == .focus { phase = round % Self.perSet == 0 ? .longRest : .rest } else { phase = .focus; round += 1 }
        (left, end, pausedAt) = (length, nil, now)
        if running { resume(now) }
    }
    /// Its time is up. If the Mac slept through the end, the break waits too.
    mutating func finish(_ now: Date = Date()) {
        next(running: phase == .focus && now.timeIntervalSince(end ?? now) < 60, now)
    }

    var title: String { phase == .focus ? L("Pomodoro \(round)") : (phase == .rest ? L("Descanso") : L("Descanso largo")) }
    var icon: String { paused ? "pause.fill" : (phase == .focus ? "timer" : "cup.and.saucer.fill") }
    var color: Color { phase == .focus ? Color(red: 1, green: 0.5, blue: 0.42) : .mint }
    /// Whole minutes, rounded up: it says 25 when it starts and 1 during the last one.
    func minutes(_ now: Date = Date()) -> Int { Int((remaining(now) / 60).rounded(.up)) }
    func clock(_ now: Date = Date()) -> String { let s = Int(remaining(now).rounded(.up)); return String(format: "%d:%02d", s / 60, s % 60) }
    /// When `minutes` changes, so what shows it is drawn once a minute.
    var ticks: Date { end.map { $0.addingTimeInterval(-Double(minutes()) * 60) } ?? Date() }
}

extension IslandController {
    func set(_ p: Pomodoro?) {
        model.pomodoro = p
        pomodoroEnd?.cancel()
        if let end = p?.end {
            pomodoroEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                if !Task.isCancelled { self?.pomodoroFinished() }
            }
        }
        update()
    }

    func changePomodoro(_ change: (inout Pomodoro) -> Void) {
        guard var p = model.pomodoro else { return }
        change(&p)
        set(p)
    }

    func startPomodoro(_ plan: Pomodoro.Plan) { set(Pomodoro(plan)); back() }
    func stopPomodoro() { set(nil); if model.page == .pomodoro { back() } }

    private func pomodoroFinished() {
        guard let was = model.pomodoro else { return }
        changePomodoro { $0.finish() }
        guard let p = model.pomodoro else { return }
        NSSound(named: "Glass")?.play()
        if was.phase == .focus {
            show(IslandPeek(icon: "cup.and.saucer.fill", color: p.color, title: L("\(was.title) terminado"), detail: L("Descansa \(Int(p.length / 60)) min"), button: L("Ver")) { [weak self] in
                _ = self?.openByVoice(.pomodoro)
            }, seconds: 12)
        } else {
            show(IslandPeek(icon: "timer", color: p.color, title: L("Se acabó el descanso"), detail: L("Empieza el siguiente cuando quieras"), button: L("Empezar")) { [weak self] in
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
        TimelineView(.periodic(from: p.ticks, by: 60)) { _ in
            let min = p.minutes()
            HStack(spacing: 4) {
                ZStack {
                    Circle().stroke(.white.opacity(0.2), lineWidth: 2)
                    Circle().trim(from: 0, to: p.remaining() / p.length).stroke(p.color, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                    if p.paused { Image(systemName: "pause.fill").font(.system(size: 6)) }
                }
                .frame(width: 14, height: 14)
                Text(verbatim: "\(min) min").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.paused ? .white.opacity(0.6) : p.color).lineLimit(1).minimumScaleFactor(0.7)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(p.title + ", " + L("quedan \(min) min") + (p.paused ? ", " + L("En pausa").lowercased() : ""))
        }
        .frame(width: IslandMetrics.pomodoroCell, alignment: .leading)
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

struct PomodoroPage: View {
    let model: IslandModel
    let controller: IslandController

    var body: some View {
        PageHeader(model.pomodoro?.title ?? "Pomodoro", controller)
        if let p = model.pomodoro { running(p) } else {
            HStack(spacing: 8) {
                ForEach(Pomodoro.plans, id: \.focus) { plan in
                    IslandTile(icon: "timer", title: L("\(plan.focus) min y \(plan.rest) de descanso"), help: L("Empezar: \(plan.focus) min de trabajo y \(plan.rest) de descanso")) { controller.startPomodoro(plan) }
                }
            }
            .frame(maxHeight: .infinity)
            note(L("Cada 4 pomodoros, un descanso más largo. La isla te avisa al cambiar."))
        }
    }

    @ViewBuilder private func running(_ p: Pomodoro) -> some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { t in
                Text(p.clock(t.date)).font(.system(size: 30, weight: .semibold, design: .rounded)).foregroundStyle(p.paused ? .white.opacity(0.6) : p.color)
                    .lineLimit(1).frame(width: 120)
                    .accessibilityLabel(L("quedan \(p.minutes(t.date)) min"))
            }
            IslandTile(icon: p.paused ? "play.fill" : "pause.fill", title: p.ready ? L("Empezar") : (p.paused ? L("Continuar") : L("Pausar")), help: p.paused ? L("Que siga la cuenta") : L("Parar la cuenta sin perderla")) {
                controller.changePomodoro { if $0.paused { $0.resume() } else { $0.pause() } }
            }
            IslandTile(icon: "forward.end.fill", title: p.phase == .focus ? L("Descansar ya") : L("Saltar descanso"), help: p.phase == .focus ? L("Terminar este pomodoro y empezar el descanso") : L("Empezar ya el siguiente pomodoro")) {
                controller.changePomodoro { $0.next(running: true) }
            }
            IslandTile(icon: "stop.fill", title: L("Terminar"), help: L("Quitar el pomodoro")) { controller.stopPomodoro() }
        }
        .frame(maxHeight: .infinity)
        let done = (p.round - 1) % Pomodoro.perSet + (p.phase == .focus ? 0 : 1), left = Pomodoro.perSet - done
        note(p.phase == .longRest ? L("Completaste 4 pomodoros.") : (left == 1 ? L("Falta 1 pomodoro para el descanso largo.") : L("Faltan \(left) pomodoros para el descanso largo.")))
    }

    /// Under the button that opened this page: a double click there must not press anything.
    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.85).frame(height: IslandMetrics.tools)
    }
}
