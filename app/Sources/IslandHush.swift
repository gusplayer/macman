import Combine
import SwiftUI

// Not being interrupted. While a pomodoro is at work or there is a call, what can wait is held: "terminó" and
// the ordinary warnings of the Mac. When the quiet ends, one notice tells all of it together.
// It goes through anyway: a session that waits for the user, what is critical, the pomodoro itself and what
// was just asked for (those say `insists`). A warning held here still reaches the Notification Center, without
// a banner (AlertCenter.post).

/// The user's choices. They belong to no profile, like the battery one.
enum Quiet {
    static let focusKey = "islandQuietFocus", callKey = "islandQuietCall"
    static func on(_ key: String, _ d: UserDefaults = .standard) -> Bool { d.object(forKey: key) == nil || d.bool(forKey: key) }
}

/// What is waiting for the quiet to end. Pure, so the rules can be tested.
struct HeldNotices {
    private(set) var items: [IslandPeek] = []

    static func waits(_ p: IslandPeek) -> Bool { p.kind != .waits && !p.insists }

    mutating func add(_ p: IslandPeek) {
        if !p.inside.isEmpty { return p.inside.forEach { add($0) } }        // a summary nobody saw, held again
        if p.kind == .finished {
            let ids = Set(p.sessions.map(\.session.sessionId))
            forget(ids)                                                     // it finished twice: the last one
        } else {
            items.removeAll { $0.kind == .mac && ($0.note ?? $0.title) == (p.note ?? p.title) }     // the same thing, newer
        }
        items.append(p)
    }

    /// The user has been to these sessions.
    mutating func forget(_ ids: Set<String>) {
        items = items.compactMap { p in
            guard p.kind == .finished else { return p }
            var p = p
            p.sessions.removeAll { ids.contains($0.session.sessionId) }
            return p.sessions.isEmpty ? nil : p
        }
    }
    /// The open island has shown them.
    mutating func forgetFinished() { items.removeAll { $0.kind == .finished } }
    mutating func clear() { items = [] }

    /// What still matters: a session closed since then is no news.
    @MainActor static func current(_ items: [IslandPeek], _ live: [LiveSession]) -> [IslandPeek] {
        items.compactMap { p in
            guard p.kind == .finished else { return p.stillTrue() ? p : nil }
            var p = p
            p.sessions.removeAll { s in !live.contains { $0.sessionId == s.session.sessionId && !$0.isBusy && !$0.isWaiting } }
            return p.sessions.isEmpty ? nil : p
        }
    }

    static func text(sessions: Int, mac: Int) -> String {
        let s = sessions == 1 ? L("1 sesión terminó") : L("\(sessions) sesiones terminaron"), m = mac == 1 ? L("1 aviso del Mac") : L("\(mac) avisos del Mac")
        return sessions == 0 ? m : (mac == 0 ? s : L("\(s) y \(m)"))
    }
}

@MainActor
final class IslandHush {
    static let shared = IslandHush()
    var held = HeldNotices()
    fileprivate var bag: AnyCancellable?
}

extension IslandController {
    /// Something asks not to be interrupted. Quiet hours are another matter: those say nothing afterwards.
    var hush: Bool { inCall || (model.pomodoro?.working == true && Quiet.on(Quiet.focusKey)) }
    /// Some app that is not a dictation has the microphone open: the screen may be shared too, so a notice must not
    /// show what a session asks or the command it wants to run.
    var inCall: Bool { model.call != nil }

    /// true: it is not for now.
    func hold(_ p: IslandPeek) -> Bool {
        guard hush, HeldNotices.waits(p) else { return false }
        if p.kind != .finished || !isOpen { IslandHush.shared.held.add(p) }     // the open island already lists the sessions
        return true
    }

    /// The pomodoro, the call or a switch changed. On the next turn: what caused it tells its own thing first.
    func hushChanged() {
        guard !IslandHush.shared.held.items.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.hush else { return }
            // as they would be told now: with other preferences, or without the session that went on working
            let p = self.model.prefs, items = HeldNotices.current(IslandHush.shared.held.items, self.model.sessions)
                .filter { !Self.quiet() && ($0.kind == .finished ? p.eventFinished : p.eventAlerts || $0.note == nil) }
                .map { $0.kind == .finished ? self.finished($0.sessions) : $0 }
            IslandHush.shared.held.clear()
            // told now: their mark lasts from now on
            for s in items.flatMap(\.sessions) { self.model.done[s.session.sessionId] = Date() }
            if let p = self.meanwhile(items) { self.show(p, seconds: p.inside.isEmpty ? 6 : 10) }
        }
    }

    /// Everything held in one notice; one alone, as it was.
    private func meanwhile(_ items: [IslandPeek]) -> IslandPeek? {
        let sessions = items.flatMap(\.sessions)
        guard items.count > 1 || sessions.count > 1 else {
            var one = items.first
            one?.at = Date()          // or it would be too old to be told
            return one
        }
        var p = IslandPeek(icon: "tray.full.fill", color: .white, title: L("Mientras tanto"), detail: HeldNotices.text(sessions: sessions.count, mac: items.filter { $0.kind == .mac }.count), button: L("Ver")) { [weak self] in
            guard let self else { return }
            self.model.meanwhile = items
            _ = self.openByVoice(.meanwhile)
        }
        p.inside = items
        return p
    }

    /// With the island: the switches, the pomodoro that was going and the microphone.
    func startFocus() {
        IslandHush.shared.bag = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.watchCalls(); self?.hushChanged() } }
        CallWatch.shared.changed = { [weak self] in self?.callChanged() }
        CallWatch.shared.heard = { [weak self] in self?.heardAgain() }
        if model.prefs.enabled, let p = Pomodoro.kept() { set(p) } else { Pomodoro.keep(nil) }
    }
}

/// What was held, one by one, each with its own button.
struct MeanwhilePage: View {
    let model: IslandModel
    let controller: IslandController

    /// The sessions that are still open, and the warnings.
    static func rows(_ m: IslandModel) -> (sessions: [LiveSession], mac: [IslandPeek], count: Int) {
        let ids = m.meanwhile.flatMap(\.sessions).map(\.session.sessionId)
        let s = ids.compactMap { id in m.sessions.first { $0.sessionId == id } }, mac = m.meanwhile.filter { $0.kind == .mac }
        return (s, mac, s.count + mac.count)
    }

    var body: some View {
        let (sessions, mac, count) = Self.rows(model), list = VStack(spacing: 0) {
            ForEach(mac) { p in
                HStack(spacing: 8) {
                    Image(systemName: p.icon).font(.system(size: 12)).foregroundStyle(p.color).frame(width: 22).accessibilityHidden(true)
                    Text(p.title).lineLimit(1).layoutPriority(1)
                    Text(p.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    Spacer(minLength: 6)
                    IslandButton(p.button) { controller.close(); p.run() }.accessibilityLabel(p.button + ": " + p.title)
                }
                .frame(height: IslandMetrics.row)
            }
            ForEach(sessions) { IslandSessionRow(s: $0, model: model, controller: controller) }
        }
        PageHeader(L("Mientras tanto"), controller)
        if count > IslandMetrics.allRows { ScrollView { list } } else { list }
        Spacer(minLength: 0)
    }
}
