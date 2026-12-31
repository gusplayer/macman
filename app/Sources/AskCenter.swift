import AppKit
import Combine
import Observation
import SwiftUI

// Answering Claude Code from the island: its questions and its permissions. `macman-answer`, the
// hook, brings each one and waits; what the user picks goes back through that same connection and no
// other, so an answer cannot end up in another question. The terminal goes on asking all the while:
// if anything fails here, nothing is lost there.
//
// Only clicks answer; a question also the numbers and Return, if the island was opened from the keyboard.
// Never the voice, never several at once, never "always".

/// One question or permission, on its way.
@MainActor @Observable
final class AskItem: Identifiable {
    let request: AskRequest
    let session: LiveSession
    let at = Date()
    @ObservationIgnored let id: String
    let block: AskBlock?
    let bodyHeight: CGFloat
    fileprivate(set) var step = 0
    fileprivate(set) var picks: [Set<Int>]
    fileprivate(set) var over: String?            // answered, or no longer waiting: what the card says before it goes
    fileprivate(set) var applied = false          // the session went on after the answer: only then it is said to be done
    @ObservationIgnored fileprivate var sent: (at: Date, done: String)?
    /// When the buttons start to count. Never, until the card is on screen.
    @ObservationIgnored fileprivate(set) var shownAt = Date.distantFuture
    @ObservationIgnored fileprivate var waitingSince: Date?      // when its session began to wait for this
    @ObservationIgnored fileprivate var sawWaiting = false
    @ObservationIgnored private var answer: ((AskReply) -> Void)?
    @ObservationIgnored private var hangUp: (() -> Void)?

    init(id: String, _ request: AskRequest, _ session: LiveSession, answer: @escaping (AskReply) -> Void, hangUp: @escaping () -> Void) {
        (self.id, self.request, self.session, self.answer, self.hangUp) = (id, request, session, answer, hangUp)
        if case .questions(let q) = request.body { picks = q.map { _ in [] } } else { picks = [] }
        let whole = AskBody.height(request)
        bodyHeight = whole > AskCard.tallest ? AskCard.glimpse : whole
        block = request.block ?? (whole > AskCard.tallest ? .long : nil)
    }

    var questions: [AskQuestion] { if case .questions(let q) = request.body { return q }; return [] }
    var permission: AskPermission? { if case .permission(let p) = request.body { return p }; return nil }
    var fromAgent: Bool { request.agent != nil }
    var isLast: Bool { step >= questions.count - 1 }
    var isPicked: Bool { picks.indices.contains(step) && !picks[step].isEmpty }

    /// The first 500 ms do not count: the click was meant for what was there before.
    func settled(_ now: Date = Date()) -> Bool { over == nil && now.timeIntervalSince(shownAt) >= AskCenter.settle }

    /// One answer to one request, and only once.
    fileprivate func finish(_ kind: AskReply.Kind, _ picks: [[Int]]? = nil) -> Bool {
        guard let answer else { return false }
        answer(AskReply(id: id, kind: kind, picks: picks))
        release()
        return true
    }
    fileprivate func release() { hangUp?(); answer = nil; hangUp = nil }
}

@MainActor @Observable
final class AskCenter {
    static let shared = AskCenter()
    private(set) var items: [AskItem] = []        // without an answer, oldest first
    private(set) var page: AskItem?               // the one the island's page shows
    @ObservationIgnored private var sent: [AskItem] = []         // answered here, until their sessions go on
    @ObservationIgnored private var bag: Set<AnyCancellable> = []

    static let settle = 0.5, perSession = 4, most = 12
    static let grace = 3.0                        // what Claude Code takes, at most, to say it is waiting
    static let confirm = 4.0                      // and to go on after an answer

    private var island: IslandController { .shared }

    func start() {
        guard bag.isEmpty else { return }
        SessionWatch.shared.$sessions.receive(on: DispatchQueue.main)
            .sink { [weak self] s in MainActor.assumeIsolated { self?.sessionsChanged(s) } }.store(in: &bag)
    }

    /// What the row of a session offers to answer; its own question before one of its subagents'.
    func pending(_ s: LiveSession) -> AskItem? {
        let mine = items.filter { $0.session.sessionId == s.sessionId }
        return mine.first { !$0.fromAgent } ?? mine.first
    }
    /// The plain notice "it waits for you" is not needed: there is a card.
    func covers(_ s: LiveSession) -> Bool { items.contains { !$0.fromAgent && $0.session.sessionId == s.sessionId } }
    func others(_ item: AskItem) -> Int { items.filter { $0 !== item }.count }

    // MARK: they come

    /// nil: not for the island, and the helper is let go. `claude`: the process that runs the hook, as the kernel tells it.
    func receive(_ h: AskHello, claude: Int, sessions: [LiveSession], answer: @escaping (AskReply) -> Void, hangUp: @escaping () -> Void) -> AskItem? {
        guard let r = AskRequest(Data(h.input.utf8)), let s = sessions.first(where: { $0.pid == claude && $0.sessionId == r.session && $0.provider == .claude }) else { return nil }
        // A session asks one thing at a time, and approving in the terminal does not end the hook: a new one means
        // that the last was answered there. It is let go without a decision, never denied. A subagent's is different:
        // the terminal shows nothing while its hook waits, so nobody can have answered it. All of them wait.
        if r.agent == nil { for old in items where old.session.sessionId == r.session && !old.fromAgent { end(old, Self.gone) } }
        // While its hook waits the terminal of a subagent shows nothing: if it is not going to be told here either, let it go
        guard r.agent == nil || tells() else { return nil }
        guard items.count < Self.most, items.filter({ $0.session.sessionId == r.session }).count < Self.perSession else { return nil }
        let item = AskItem(id: h.id, r, s, answer: answer, hangUp: hangUp)
        items.append(item)
        show(item)
        Task { try? await Task.sleep(for: .seconds(Self.grace + 0.2)); sessionsChanged(island.model.sessions) }
        return item
    }

    /// Whether the user wants to be told now.
    @ObservationIgnored var tells: @MainActor () -> Bool = {
        let p = IslandController.shared.model.prefs
        return p.enabled && p.eventWaiting && !IslandController.quiet()
    }

    /// When it comes, and once more if nobody answers.
    func show(_ item: AskItem) {
        guard island.model.peek?.ask !== item else { return }
        guard tells() else { return }          // it waits in its row
        let asks = !item.questions.isEmpty, s = item.session
        // these two lines can end up in the Notification Center (the island may be out of sight): nothing of what Claude wrote
        island.show(IslandPeek(icon: asks ? "questionmark.bubble.fill" : "hand.raised.fill", color: .waits, title: Self.title(item), detail: asks ? L("Te hizo una pregunta") : L("Pide permiso para continuar"),
                               button: L("Contestar"), kind: .waits, sessions: [(s, 0)], ask: item, stillTrue: { item.over == nil }) { [weak self] in
            guard let self else { return }
            if item.over == nil { self.page = item; if self.island.openByVoice(.ask) { return } }
            self.island.visit(s)
        }, seconds: item.fromAgent ? AskLink.agentWait : min(30, 10 + Double(item.bodyHeight) / 20))
    }

    static func title(_ item: AskItem) -> String {
        if item.fromAgent { return L("Un subagente de \(item.session.label) pide permiso") }
        return item.questions.isEmpty ? L("\(item.session.label) pide permiso") : L("\(item.session.label) pregunta")
    }

    // MARK: and they go

    static var gone: String { L("Ya no espera respuesta") }

    /// The helper hung up: Esc in the terminal, its time is over or the session ended.
    func closed(_ item: AskItem, now: Date = Date()) {
        let waits = now.timeIntervalSince(item.at) > AskLink.wait - 5 && island.model.sessions.contains { $0.sessionId == item.session.sessionId && $0.isWaiting }
        end(item, waits ? L("Contesta en su terminal") : Self.gone)
    }

    /// Answered in the terminal: the session stops waiting. Its state is read from a file and can be a bit
    /// old, so only what was written after the question counts. A subagent's does not show there.
    func sessionsChanged(_ all: [LiveSession], now: Date = Date()) {
        for item in sent { follow(item, all.first { $0.sessionId == item.session.sessionId && $0.pid == item.session.pid }) }
        for item in items {
            guard let s = all.first(where: { $0.sessionId == item.session.sessionId && $0.pid == item.session.pid }) else { end(item, Self.gone); continue }
            if item.fromAgent { continue }
            if s.isWaiting {
                guard let t = s.since else { item.sawWaiting = true; continue }
                guard t.timeIntervalSince(item.at) > -1 else { continue }
                // it waits again, for something else: this was answered between two looks
                if let first = item.waitingSince, t > first, t.timeIntervalSince(item.at) > Self.grace { end(item, Self.gone); continue }
                (item.waitingSince, item.sawWaiting) = (t, true)
            } else if item.sawWaiting || s.status != nil && now.timeIntervalSince(item.at) > Self.grace { end(item, Self.gone) }
        }
    }

    private func end(_ item: AskItem, _ text: String) {
        guard item.over == nil else { return }
        items.removeAll { $0 === item }
        item.release()
        item.over = text
        leave(item)
    }

    /// The card says how it ended for a moment: what comes next must not get the second half of a double click.
    private func leave(_ item: AskItem, after seconds: Double = 1.2) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self else { return }
            if self.island.model.peek?.ask === item { self.island.dismissPeek() }
            else if self.page === item, self.island.model.page == .ask {
                if let next = self.items.first { self.open(next) } else { self.island.back() }
            }
        }
    }

    // MARK: the card

    func open(_ item: AskItem) {
        if page !== item || island.model.page != .ask { item.shownAt = .distantFuture }     // already there: it will not appear again
        page = item
        island.open(IslandPage.ask)
    }

    /// The card is on screen from now on, or shows something else.
    func appeared(_ item: AskItem, now: Date = Date()) { item.shownAt = now }

    func pick(_ option: Int, _ item: AskItem) {
        guard item.settled(), item.block == nil, item.questions.indices.contains(item.step), item.questions[item.step].options.indices.contains(option) else { return }
        if item.questions[item.step].multi { item.picks[item.step].formSymmetricDifference([option]) } else { item.picks[item.step] = [option] }
    }

    func move(_ by: Int, _ item: AskItem) {
        guard item.settled(), item.questions.indices.contains(item.step + by), by < 0 || item.isPicked else { return }
        item.step += by
        appeared(item)
    }

    func send(_ item: AskItem) {
        guard item.settled(), item.block == nil, !item.questions.isEmpty, item.isLast, item.picks.allSatisfy({ !$0.isEmpty }) else { return }
        reply(item, .answers, item.picks.map { $0.sorted() }, L("Claude ya tiene tu respuesta"))
    }

    /// Return, with the island opened from the keyboard: only for a question whose option is marked, and with the same half a second.
    /// A permission is not given with a key: it could be one that was meant for something else.
    func goOn() {
        guard let i = page, !i.questions.isEmpty else { return }
        i.isLast ? send(i) : move(1, i)
    }

    func allow(_ item: AskItem) {
        guard item.settled(), item.block == nil, item.permission != nil else { return }
        reply(item, .allow, nil, L("Permitido una vez"))
    }

    func deny(_ item: AskItem) {
        guard item.settled(), item.permission != nil else { return }
        reply(item, .deny, nil, L("Denegado"))
    }

    /// To the terminal, which has been asking the same all along (a subagent's appears now).
    func go(_ item: AskItem) {
        guard item.settled() else { return }
        end(item, L("Contesta en la terminal"))
        island.visit(item.session)
    }

    /// Sent is not applied: Claude Code asks some things anyway, and may have stopped waiting a moment before.
    /// So the card says what was done only when its session goes on. A subagent's does not show there: "sent" is all we know.
    private func reply(_ item: AskItem, _ kind: AskReply.Kind, _ picks: [[Int]]?, _ done: String) {
        guard item.over == nil, item.finish(kind, picks) else { return }
        items.removeAll { $0 === item }
        item.over = L("Enviado a Claude")
        guard !item.fromAgent else { return leave(item) }
        item.sent = (Date(), done)
        sent.append(item)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.confirm))
            guard let self, self.sent.contains(where: { $0 === item }) else { return }
            SessionWatch.shared.refresh()          // the notice of a change may be late: by what it says now
            self.unconfirmed(item)
        }
    }

    enum Outcome { case applied, next, late, asking, unknown }
    /// What became of an answer, by the state its session wrote after it. `waited`: it was seen waiting for this.
    static func outcome(_ s: LiveSession?, sent: Date, waited: Bool) -> Outcome {
        guard let s, let t = s.since else { return s?.isWaiting == true ? .asking : .unknown }
        // It waits again: for the next thing, or for this one, which it asks anyway. From here they look the same
        if t > sent { return s.isWaiting ? .next : .applied }
        return s.isWaiting ? .asking : (waited ? .late : .unknown)
    }

    private func follow(_ item: AskItem, _ s: LiveSession?) {
        guard let to = item.sent else { return }
        switch Self.outcome(s, sent: to.at, waited: item.sawWaiting) {
        case .applied: (item.over, item.applied) = (to.done, true)
        case .late: item.over = Self.gone          // it went on before the click
        case .next: break                          // "sent" is all we know; the new wait has its own notice
        case .asking, .unknown: return
        }
        sent.removeAll { $0 === item }
        leave(item)
    }

    func unconfirmed(_ item: AskItem) {
        guard let to = item.sent, sent.contains(where: { $0 === item }) else { return }
        sent.removeAll { $0 === item }
        let s = island.model.sessions.first { $0.sessionId == item.session.sessionId && $0.pid == item.session.pid }
        if let s, Self.outcome(s, sent: to.at, waited: item.sawWaiting) == .asking, !covers(s) {
            island.show(IslandPeek(icon: "bubble.left.fill", color: .waits, title: L("\(s.label) sigue esperando"), detail: L("Tu respuesta no bastó: contesta en su terminal"),
                                   button: L("Ir"), kind: .waits, sessions: [(s, 0)]) { [weak self] in self?.island.visit(s) }, seconds: 10)
        }
        leave(item, after: 0)
    }

    #if TESTING
    func forget() { items.forEach { $0.release() }; items = []; sent = []; page = nil }
    #endif
}

// MARK: - The door

/// Listens for the helpers. Off unless the user turned the feature on in some account.
@MainActor
final class AskServer {
    static let shared = AskServer()
    private var listening: DispatchSourceRead?
    private var path = ""
    private var waiting = 0
    /// The open sessions, once more if the one that asks is not there: it may have just been opened.
    var sessions: (_ claude: Int) -> [LiveSession] = { claude in
        if !SessionWatch.shared.sessions.contains(where: { $0.pid == claude }) { SessionWatch.shared.refresh() }
        return SessionWatch.shared.sessions
    }

    /// `folder` has to be the user's alone (0700). `helper`: the hash of the helper installed there.
    @discardableResult
    func start(_ folder: String, helper: Data?) -> Bool {
        stop()
        let path = folder + "/" + AskLink.socket
        guard var a = LineSocket.address(path), let own = PeerCode.own.identifier else { return false }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        let rc = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else { close(fd); return false }
        self.path = path
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "mac-care.answer", qos: .userInitiated))
        s.setEventHandler {
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            guard let peer = PeerCode(socket: c), AskLink.trusts(peer, own + AskLink.helperSuffix, hash: { helper }), let claude = parentPid(peer.pid) else { close(c); return }
            DispatchQueue.main.async { MainActor.assumeIsolated { AskServer.shared.talk(c, claude: Int(claude)) } }
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        listening = s
        return true
    }

    func stop() {
        guard let listening else { return }
        listening.cancel()
        self.listening = nil
        unlink(path)
    }

    private func talk(_ fd: Int32, claude: Int) {
        guard waiting < 2 * AskCenter.most else { close(fd); return }
        waiting += 1
        let line = LineSocket(fd: fd)
        var item: AskItem?, asked = false
        line.start(onLine: { d in
            guard !asked else { return line.close() }       // one request each
            asked = true
            guard IslandController.shared.model.prefs.enabled, let h = try? JSONDecoder().decode(AskHello.self, from: d) else { return line.close() }
            item = AskCenter.shared.receive(h, claude: claude, sessions: self.sessions(claude), answer: { line.send($0) }, hangUp: { line.close() })
            if item != nil { line.send(AskReply(id: h.id, kind: .seen)) } else { line.close() }
        }, onClose: { [weak self] in
            self?.waiting -= 1
            if let item { AskCenter.shared.closed(item) }
        })
        Task { try? await Task.sleep(for: .seconds(AskLink.seenWait)); if !asked { line.close() } }
    }
}
