import SwiftUI

// What the island answers to an order about the pomodoro (VoicePomodoro.swift).

extension IslandController {
    /// Does it and says so. nil: it was not about a pomodoro after all.
    func pomodoro(_ o: PomodoroOrder, heard: String) -> IslandReply? {
        let was = model.pomodoro, day = PomodoroDay.today()
        func say(_ text: String, _ icon: String = "timer", _ actions: [IslandReply.Action] = []) -> IslandReply {
            IslandReply(heard: heard, icon: icon, color: model.pomodoro?.color ?? Pomodoro.work, text: text, actions: actions)
        }
        let undo = IslandReply.Action(title: L("Deshacer"), undoes: true) { [weak self] in self?.dismissReply(); PomodoroDay.keep(day); self?.set(was) }
        func then(_ title: String, _ o: PomodoroOrder, undoes: Bool = false) -> IslandReply.Action {
            .init(title: title, undoes: undoes) { [weak self] in if let r = self?.pomodoro(o, heard: heard) { self?.answer(r) } }
        }
        func state(_ p: Pomodoro) -> String {
            if p.ready { return L("El siguiente pomodoro espera a que lo empieces.") }
            guard let end = p.end else { return L("**\(p.title)**, en pausa: quedan \(p.minutes()) min.") }
            return L("**\(p.title)**: quedan \(p.minutes()) min, hasta las \(end.formatted(date: .omitted, time: .shortened)).")
        }
        guard model.prefs.enabled else {
            if o == .left(named: false) { return nil }
            return say(L("El pomodoro vive en la isla, y está oculta."), "timer", [.init(title: L("Abrir Ajustes")) { [weak self] in self?.dismissReply(); Router.shared.openSettings(.island) }])
        }
        if case .start(let focus, let rest) = o {
            if let was, was.phase == .focus, !was.ready {
                let new = IslandReply.Action(title: L("Empezar otro")) { [weak self] in self?.set(nil); if let r = self?.pomodoro(o, heard: heard) { self?.answer(r) } }
                return say(L("Ya hay uno. ") + state(was), was.icon, was.paused ? [then(L("Continuar"), .resume), new] : [new])
            }
            if was == nil || focus != nil {
                let plan = focus.map { Pomodoro.plan(focus: $0, rest: rest) } ?? Pomodoro.plans[0]
                startPomodoro(plan)
                return say(L("Pomodoro de **\(plan.focus) min**, hasta las \(model.pomodoro?.end?.formatted(date: .omitted, time: .shortened) ?? "–"). Luego, \(plan.rest) de descanso.")
                           + (Quiet.on(Quiet.focusKey) ? L(" Guardo los avisos que pueden esperar.") : ""), "timer", [undo])
            }
        }
        if o == .howLong {
            let choices = Set((Pomodoro.plans + [Pomodoro.own()]).map(\.focus)).sorted()
            return say(L("¿De cuántos minutos? Puede ser de \(Pomodoro.focusRange.lowerBound) a \(Pomodoro.focusRange.upperBound)."), "timer", choices.map { then("\($0) min", .start(focus: $0, rest: nil)) })
        }
        if o == .today {
            return say(day.count == 0 ? L("Hoy todavía no has terminado ninguno.") : (day.count == 1 ? L("Hoy llevas **1 pomodoro**, \(fmtSpan(day.minutes * 60)).") : L("Hoy llevas **\(day.count) pomodoros**, \(fmtSpan(day.minutes * 60)).")), "checkmark.circle.fill")
        }
        guard let p = was else {
            if o == .left(named: false) { return nil }
            return say(L("No hay ningún pomodoro en marcha."), "timer", [.init(title: L("Empezar uno")) { [weak self] in self?.dismissReply(); _ = self?.openByVoice(.pomodoro) }])
        }
        switch o {
        case .pause:
            if p.paused { return say(state(p), p.icon, [then(p.ready ? L("Empezar") : L("Continuar"), .resume)]) }
            changePomodoro { $0.pause() }
            // "para el pomodoro" may also mean to end it: the button is there
            return say(state(model.pomodoro ?? p), "pause.fill", [then(L("Continuar"), .resume, undoes: true), then(L("Terminar"), .stop)])
        case .resume:
            guard p.paused else { return say(state(p), p.icon) }
            changePomodoro { $0.resume() }
            return say(state(model.pomodoro ?? p), "play.fill", [undo])
        case .skip, .start:
            if p.phase == .focus, !p.ready { return say(L("No estás en un descanso. ") + state(p), p.icon) }
            if p.ready { changePomodoro { $0.resume() } } else { skipPhase() }
            return say(state(model.pomodoro ?? p), "timer", [undo])
        case .stop:
            stopPomodoro()
            let now = PomodoroDay.today()
            return say(L("Quité el pomodoro.") + (now.count > 0 ? " " + now.text + "." : ""), "stop.fill", [undo])
        default: return say(state(p), p.icon)
        }
    }
}
