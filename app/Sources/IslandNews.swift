import AppKit
import SwiftUI

// What the notices about sessions say: the question or the command that waits, what Claude says it did, why it
// stopped. And when they are said again: a question nobody answered, and what happened while the user was away.

/// What a notice quotes. Only the island shows it: what goes out as a notification says what it always did.
struct PeekText: Equatable {
    var title: String
    var aside: String?                 // beside the title, if it fits
    var body: [String]                 // one text of up to four lines, or a line for each session
    var small: String?
    var code = false
    var quotes = false                 // something of it was written in a session: not for others to see

    static let width: CGFloat = 540, maxLines = 4, top: CGFloat = 40, bottom: CGFloat = 14, indent: CGFloat = 34
    var lines: Int { body.count == 1 ? Self.maxLines : 1 }
    var spoken: String { ([title] + body + [small].compactMap { $0 }).joined(separator: ". ") }
    /// Time to notice it and to read it.
    var seconds: Double { min(20, max(8, 3 + Double(body.reduce(0) { $0 + $1.count } + (small?.count ?? 0)) / 15)) }

    @MainActor func height(width: CGFloat) -> CGFloat {
        let w = width - 2 * IslandMetrics.ear - 28 - Self.indent - 8
        func tall(_ s: String, _ font: NSFont, _ most: Int) -> CGFloat {
            let line = ceil(font.ascender - font.descender + font.leading)
            let box = (s as NSString).boundingRect(with: CGSize(width: w, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
            return min(max(1, (box.height / (font.ascender - font.descender + font.leading)).rounded()), CGFloat(most)) * line
        }
        let f = code ? NSFont.monospacedSystemFont(ofSize: 11, weight: .medium) : NSFont.systemFont(ofSize: 12, weight: .medium)
        let parts = body.map { tall($0, f, lines) } + [small].compactMap { $0 }.map { tall($0, .systemFont(ofSize: 11), 2) }
        return Self.top + parts.reduce(0, +) + 4 * CGFloat(max(0, parts.count - 1)) + Self.bottom
    }
}

extension PeekText {
    init(_ s: LiveSession, _ ask: SessionTail.Ask, again: Bool = false) {
        let place = s.title == nil ? nil : s.project, who = s.short
        switch ask {
        case .question(let q):
            var small = q.options.joined(separator: "  ·  ")
            if q.count > 1 { small = L("1 de \(q.count) preguntas") + (small.isEmpty ? "" : ": " + small) }
            self.init(title: again ? L("\(who) sigue esperando") : L("\(who) pregunta"), aside: [place, q.header].compactMap { $0 }.joined(separator: " · "), body: [essence(q.text)], small: small.isEmpty ? nil : small)
        case .plan(let plan):
            self.init(title: again ? L("\(who) sigue esperando") : L("\(who) tiene un plan"), aside: place, body: [plan ?? L("Revísalo y dile si sigue.")], small: plan == nil ? nil : L("Revísalo y dile si sigue."))
        case .permission(let calls):
            self.init(title: again ? L("\(who) sigue esperando permiso") : L("\(who) pide permiso"), aside: place, body: calls.prefix(3).map { clipped($0.what, 400) },
                      small: calls.count == 1 ? calls[0].note : L("Es una de estas \(calls.count): no dice cuál"), code: true)
        }
        if aside?.isEmpty == true { aside = nil }
        quotes = true
    }
}

/// A notice with a text under its title.
struct QuotedPeek: View {
    let peek: IslandPeek, text: PeekText
    let controller: IslandController
    let press: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: peek.icon).font(.system(size: 18)).foregroundStyle(peek.color).frame(width: 24).accessibilityHidden(true)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(text.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).layoutPriority(1)
                        if let a = text.aside { RowLine(text: a, least: 40) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle()).onTapGesture(perform: press)
                IslandButton(peek.button, run: press)
                PeekClose(controller: controller)
            }
            .frame(height: PeekText.top)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(text.body.enumerated()), id: \.offset) { _, t in
                    Text(verbatim: t).font(.system(size: text.code ? 11 : 12, weight: .medium, design: text.code ? .monospaced : .default)).lineLimit(text.lines)
                }
                if let s = text.small { Text(verbatim: s).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(2) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, PeekText.indent).padding(.trailing, 8)
            .contentShape(Rectangle()).onTapGesture(perform: press)
        }
        .padding(.leading, 18).padding(.trailing, 10)
    }
}

struct PeekClose: View {
    let controller: IslandController
    var body: some View {
        Button { controller.dismissPeek() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).accessibilityLabel("Descartar")
    }
}

// MARK: - When to say it again. Pure, with tests

/// A question is told when it comes and, at most, twice more: after five minutes without an answer, and when
/// the user comes back to the Mac. A permission, after one minute: nobody documents it, but those left alone
/// are rejected at two.
struct WaitReminders {
    static func after(_ s: LiveSession) -> Double { asksPermission(s.waitingFor) ? 60 : 300 }
    private struct Told { var at: Date, again = false, back = false }
    private var told: [String: Told] = [:]
    private static func key(_ s: LiveSession) -> String { s.sessionId + "|" + String(s.statusUpdatedAt ?? 0) }      // another question is another one

    /// Those that have waited long enough. Also learns the ones that were already waiting and forgets the answered ones.
    /// `here`: someone touched the Mac just now. A question waits for that; a permission would expire first.
    mutating func due(_ waiting: [LiveSession], now: Date, here: Bool = true) -> [LiveSession] {
        let keys = Set(waiting.map(Self.key))
        if !told.isEmpty || !keys.isEmpty { told = told.filter { keys.contains($0.key) } }
        return waiting.filter { s in
            var t = told[Self.key(s)] ?? Told(at: now)
            let due = !t.again && now.timeIntervalSince(t.at) >= Self.after(s) && (here || asksPermission(s.waitingFor))
            if due { t.again = true }
            told[Self.key(s)] = t
            return due
        }
    }

    /// Those the summary of the return may name: it takes the place of the reminder.
    mutating func back(_ waiting: [LiveSession], now: Date) -> [LiveSession] {
        waiting.filter { s in
            var t = told[Self.key(s)] ?? Told(at: now)
            defer { told[Self.key(s)] = t }
            guard !t.back else { return false }
            t.back = true; t.again = true
            return true
        }
    }
}

/// Tells when the user comes back after a while without touching the Mac.
struct AwayWatch {
    static let gap = 300.0
    private var last: Date?                 // the last key, click or move that was seen

    /// When they left, once they are back. Nothing is counted while the screen sleeps: it looks at how far the last touch jumped.
    mutating func back(idle: Double, now: Date, locked: () -> Bool) -> Date? {
        let touch = now.addingTimeInterval(-idle)
        guard let left = last else { last = touch; return nil }
        guard touch.timeIntervalSince(left) >= Self.gap else { last = max(left, touch); return nil }
        // a real touch, not the clock after a sleep, and with the password already typed
        guard idle < 60, !locked() else { return nil }
        last = touch
        return left
    }
}

/// Seconds since the last key, click or move of the real devices. Needs no permission.
func idleSeconds() -> Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) }
func screenLocked() -> Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }

/// What the controller remembers about its notices.
@MainActor final class IslandNews {
    var waits = WaitReminders(), away = AwayWatch()
    var ended: [(session: LiveSession, seconds: Int, at: Date)] = []       // for the summary of the return
}

// MARK: - The notices

extension IslandController {
    /// Reads the session's transcript, if it has one, and goes on. `ready`: what should be there already.
    private func look(_ s: LiveSession, ready: @escaping @Sendable (SessionTail) -> Bool, then: @escaping @MainActor () -> Void) {
        guard s.provider == .claude, UUID(uuidString: s.logId ?? s.sessionId) != nil else { return then() }
        Task {
            if let n = await SessionReader.shared.note(s, ready: ready) { model.notes[s.sessionId] = n }
            then()
        }
    }

    func tellWaiting(_ s: LiveSession, again: Bool = false) {
        let reason = s.waitingFor
        if again, let item = AskCenter.shared.pending(s), !item.fromAgent { return AskCenter.shared.show(item) }
        look(s, ready: { $0.ask(reason) != nil }) { [weak self] in
            guard let self, self.model.waits(s), !AskCenter.shared.covers(s) else { return }          // answered meanwhile, or its card is here
            let p = self.waiting(s, again: again)
            self.show(p, seconds: p.seconds)
            guard p.text == nil, self.model.quotes, self.model.notes[s.sessionId] != nil else { return }
            // the first question of a new session can take seconds to be on disk: the notice does not wait for it
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                guard self.model.waits(s), let n = await SessionReader.shared.note(s) else { return }
                self.model.notes[s.sessionId] = n
                let full = self.waiting(s, again: again)
                if full.text != nil, self.model.waits(s), !AskCenter.shared.covers(s) { self.complete(p.id, with: full) }
            }
        }
    }

    func tellFinished(_ s: LiveSession, _ seconds: Int) {
        let visible = isInFront(s)
        news.ended = (news.ended + [(s, seconds, Date())]).suffix(30)
        look(s, ready: { $0.said != nil || $0.failure != nil || $0.interrupted }) { [weak self] in
            guard let self else { return }
            if self.model.note(s)?.tail.interrupted == true {            // the user stopped it: there is nothing to tell
                self.model.done[s.sessionId] = nil
                self.news.ended.removeAll { $0.session.sessionId == s.sessionId }
                return
            }
            guard self.model.done[s.sessionId] != nil, !visible, self.model.prefs.eventFinished, !Self.quiet() else { return }
            let p = self.finished([(s, seconds)])
            self.show(p, seconds: p.seconds)
        }
    }

    func waiting(_ s: LiveSession, again: Bool = false) -> IslandPeek {
        var p = IslandPeek(icon: "bubble.left.fill", color: .waits, title: again ? L("\(s.label) sigue esperando") : L("\(s.label) espera tu respuesta"),
                           detail: (s.title == nil ? "" : s.project + " · ") + waitText(s.waitingFor), button: L("Ir"), kind: .waits, sessions: [(s, 0)],
                           stillTrue: { [weak self] in self?.model.waits(s) == true }) { [weak self] in self?.visit(s) }
        if model.quotes, let ask = model.note(s)?.tail.ask(s.waitingFor) { p.text = PeekText(s, ask, again: again) }
        p.seconds = p.text?.seconds ?? p.seconds
        return p
    }

    func finished(_ all: [(session: LiveSession, seconds: Int)], ago: String? = nil) -> IslandPeek {
        var seen: Set<String> = []
        let l = all.filter { seen.insert($0.session.sessionId).inserted }, bad = l.filter { model.failure($0.session) != nil }.count
        let icon = bad == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", color = bad == 0 ? Color.green : .orange
        if l.count == 1 {
            let s = l[0].session, why = model.failure(s)?.text()
            let detail = capitalized([s.title == nil || why != nil ? nil : s.project, why, L("trabajó ") + fmtSpan(l[0].seconds), ago].compactMap { $0 }.joined(separator: " · "), if: s.title == nil || why != nil)
            var p = IslandPeek(icon: icon, color: color, title: why == nil ? L("\(s.short) terminó") : L("\(s.short) se detuvo"), detail: detail,
                               button: L("Ir"), kind: .finished, sessions: l) { [weak self] in self?.visit(s) }
            if let why {              // not a quote: also with the text off
                p.text = PeekText(title: p.title, aside: s.title == nil ? nil : s.project, body: [capitalized(why, if: true)], small: capitalized([L("trabajó ") + fmtSpan(l[0].seconds), ago].compactMap { $0 }.joined(separator: " · "), if: true))
            } else if model.quotes, let said = model.note(s)?.tail.said { p.text = PeekText(title: p.title, body: [said], small: detail, quotes: true) }
            p.seconds = max(p.text?.seconds ?? p.seconds, why == nil ? 0 : 10)
            return p
        }
        var p = IslandPeek(icon: icon, color: color, title: bad == 0 ? L("\(l.count) sesiones terminaron") : (bad == l.count ? L("\(bad) sesiones se detuvieron") : L("\(l.count) sesiones pararon, \(bad) por un error")),
                           detail: l.map(\.session.label).joined(separator: ", "), button: L("Ver"), kind: .finished, sessions: l) { [weak self] in _ = self?.openByVoice(.sessions) }
        if model.quotes || bad > 0 {
            p.text = PeekText(title: p.title, body: l.prefix(PeekText.maxLines).map { model.failure($0.session) != nil ? stopped($0.session) : $0.session.short + (model.line($0.session).map { ": " + $0 } ?? "") }, small: more(l.count), quotes: model.quotes)
            p.seconds = p.text!.seconds
        }
        return p
    }

    private func stopped(_ s: LiveSession) -> String { L("\(s.short) se detuvo") + (model.failure(s).map { ": " + $0.text() } ?? "") }
    private func more(_ n: Int) -> String? { n > PeekText.maxLines ? L("y \(n - PeekText.maxLines) más") : nil }
    private func capitalized(_ s: String, if ok: Bool) -> String { ok ? s.prefix(1).uppercased() + s.dropFirst() : s }

    /// With every reading of the Mac (5 s): a question that nobody answered, and the return of the user.
    func newsTick(idle: Double = idleSeconds(), now: Date = Date(), locked: () -> Bool = screenLocked) {
        guard model.prefs.enabled else { return }
        let waiting = model.sessions.filter(\.isWaiting)
        if let left = news.away.back(idle: idle, now: now, locked: locked) { return welcome(since: left, waiting, now: now) }
        let due = news.waits.due(waiting, now: now, here: idle < 60)
        guard !due.isEmpty, !isOpen, model.prefs.eventWaiting, !Self.quiet() else { return }
        for s in due where !isInFront(s) { tellWaiting(s, again: true) }
    }

    private func welcome(since left: Date, _ all: [LiveSession], now: Date) {
        let waiting = news.waits.back(all, now: now).filter { _ in model.prefs.eventWaiting }
        // as they are now: the last time each one stopped, if it is not at it again
        let ended = news.ended.enumerated().compactMap { i, e -> (session: LiveSession, seconds: Int, at: Date)? in
            guard model.prefs.eventFinished, e.at >= left, !news.ended[(i + 1)...].contains(where: { $0.session.sessionId == e.session.sessionId }),
                  let s = model.sessions.first(where: { $0.sessionId == e.session.sessionId }), !s.isBusy, !s.isWaiting else { return nil }
            return (s, e.seconds, e.at)
        }
        news.ended = []
        // their marks run out by themselves: from now, not from when nobody was here
        ended.forEach { model.done[$0.session.sessionId] = now }
        guard !Self.quiet(), !isOpen, waiting.count + ended.count > 0 else { return }
        if waiting.count + ended.count == 1, isInFront((waiting.first ?? ended.first?.session)!) { return }
        if ended.isEmpty, waiting.count == 1, AskCenter.shared.covers(waiting[0]) { return tellWaiting(waiting[0], again: true) }
        Task {
            for s in waiting + ended.map(\.session) where s.provider == .claude && model.note(s) == nil { if let n = await SessionReader.shared.note(s) { model.notes[s.sessionId] = n } }
            guard !isOpen else { return }
            sumUp(summary(waiting.filter { model.waits($0) }, ended, now: now))
        }
    }

    func summary(_ waiting: [LiveSession], _ ended: [(session: LiveSession, seconds: Int, at: Date)], now: Date = Date()) -> IslandPeek {
        if ended.isEmpty, waiting.count == 1 { return self.waiting(waiting[0], again: true) }
        if waiting.isEmpty, ended.count == 1 { return finished([(ended[0].session, ended[0].seconds)], ago: L("hace \(fmtSpan(max(0, Int(now.timeIntervalSince(ended[0].at)))))")) }
        let bad = ended.filter { model.failure($0.session) != nil }.count, good = ended.count - bad
        let counts = [waiting.isEmpty ? nil : (waiting.count == 1 ? L("1 te espera") : L("\(waiting.count) te esperan")),
                      good == 0 ? nil : (good == 1 ? L("1 terminó") : L("\(good) terminaron")), bad == 0 ? nil : (bad == 1 ? L("1 se detuvo") : L("\(bad) se detuvieron"))].compactMap { $0 }.joined(separator: " · ")
        var p = IslandPeek(icon: waiting.isEmpty ? (bad > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill") : "bubble.left.fill", color: waiting.isEmpty ? (bad > 0 ? .orange : .green) : .waits,
                           title: L("Mientras no estabas"), detail: counts, button: L("Ver"), kind: waiting.isEmpty ? .finished : .waits,
                           sessions: waiting.map { ($0, 0) } + ended.map { ($0.session, $0.seconds) }) { [weak self] in _ = self?.openByVoice(.sessions) }
        func says(_ s: LiveSession) -> String { model.line(s).map { ": " + $0 } ?? "" }
        let lines = waiting.map { L("\($0.short) espera") + says($0) } + ended.map { model.failure($0.session) != nil ? stopped($0.session) : L("\($0.session.short) terminó") + says($0.session) }
        p.text = PeekText(title: p.title, aside: counts, body: Array(lines.prefix(PeekText.maxLines)), small: more(lines.count), quotes: model.quotes)
        p.seconds = p.text!.seconds
        return p
    }

    /// After every change of the sessions.
    func newsChanged() {
        let alive = Set(model.sessions.map(\.sessionId))
        if model.notes.contains(where: { !alive.contains($0.key) }) { model.notes = model.notes.filter { alive.contains($0.key) } }
        // answered in its terminal: the notice goes, unless the pointer is on it
        if let p = model.peek, p.kind == .waits, !p.stillTrue(), !p.sessions.contains(where: { model.waits($0.session) }), !surfaces.contains(where: { $0.mode == .peek && $0.pointerInside }) { dismissPeek() }
        if isOpen { readNotes() }
    }

    /// What the rows of the open island say: once for each change of a session; of the ones at work, their context.
    func readNotes() {
        let l = (model.page == .sessions ? model.ordered : model.rows).filter { $0.provider == .claude && ($0.isBusy || model.note($0) == nil || $0.isWaiting && model.line($0) == nil) }
        guard !l.isEmpty else { return }
        Task { for s in l { if let n = await SessionReader.shared.note(s), n != model.notes[s.sessionId] { model.notes[s.sessionId] = n } } }
    }
}

// MARK: - The rows of the open island

extension IslandModel {
    /// Whether the notices and the rows show what was written. In a call the screen may be shared.
    var quotes: Bool { prefs.eventText && call == nil }
    /// What was read of it, if its state is still the one it had.
    func note(_ s: LiveSession) -> SessionNote? { notes[s.sessionId].flatMap { $0.since == s.statusUpdatedAt ? $0 : nil } }
    func waits(_ s: LiveSession) -> Bool { sessions.contains { $0.sessionId == s.sessionId && $0.isWaiting && $0.statusUpdatedAt == s.statusUpdatedAt } }
    /// Why its last turn ended badly.
    func failure(_ s: LiveSession) -> SessionTail.Failure? { s.isBusy || s.isWaiting ? nil : note(s)?.tail.failure }
    /// Some of the ones that just ended did it with an error.
    var doneBadly: Bool { !done.isEmpty && sessions.contains { done[$0.sessionId] != nil && failure($0) != nil } }

    /// What it asks or did, in one line.
    func line(_ s: LiveSession) -> String? {
        if let f = failure(s) { return f.text().prefix(1).uppercased() + f.text().dropFirst() }          // nothing of what was written
        guard quotes, let t = note(s)?.tail else { return nil }
        guard s.isWaiting else { return s.isBusy ? nil : t.said }
        switch t.ask(s.waitingFor) {
        case .question(let q): return lastQuestion(q.text) ?? q.text
        case .plan: return L("tiene un plan listo")
        case .permission(let calls): return calls.count == 1 ? calls[0].what.replacingOccurrences(of: "\n", with: " ") : nil
        case nil: return nil
        }
    }

    /// The help of its row: where it goes, then what did not fit.
    func help(_ s: LiveSession) -> String {
        var out = [L("\(s.label), en \(s.project). Abrir su pestaña")]
        if quotes, s.isWaiting, let ask = note(s)?.tail.ask(s.waitingFor) {
            let t = PeekText(s, ask)
            out += [t.body.joined(separator: "\n"), t.small].compactMap { $0 }
        } else if let l = line(s) { out.append(l) }
        if let c = contextText(s) { out.append(c) }
        return out.joined(separator: "\n\n")
    }

    /// The same for VoiceOver, after its state.
    func spoken(_ s: LiveSession) -> String { [line(s), contextText(s)].compactMap { $0 }.map { ". " + $0 }.joined() }

    func nearlyFull(_ s: LiveSession) -> Double? { notes[s.sessionId]?.full.flatMap { $0 >= SessionNote.nearlyFull ? min($0, 1) : nil } }
    func contextText(_ s: LiveSession) -> String? {
        nearlyFull(s).map { L("Contexto casi lleno: \(Int(($0 * 100).rounded())) %. Al llenarse, Claude resume lo anterior y puede olvidar detalles.") }
    }
}

extension LiveSession {
    /// Its name with room left for what is said about it.
    var short: String { clipped(label, 34) }
}

/// In one line there is no room for what leads to the question.
func lastQuestion(_ q: String) -> String? {
    guard q.count > 60 else { return nil }
    var last: String?
    q.enumerateSubstrings(in: q.startIndex..., options: .bySentences) { s, _, _, _ in
        if let s = s?.trimmingCharacters(in: .whitespaces), s.hasSuffix("?") { last = s }
    }
    return last
}

/// In the space the row has left; with too little, nothing (its help says it all).
struct RowLine: View {
    let text: String?
    var least: CGFloat = 70
    var body: some View {
        if let text {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1).frame(minWidth: least, idealWidth: least, maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 6)
            }
        } else { Spacer(minLength: 6) }
    }
}

/// The context of a session, when little is left.
struct ContextMark: View {
    let part: Double
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 2)
            Circle().trim(from: 0, to: part).stroke(.yellow, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .frame(width: 9, height: 9)
    }
}
