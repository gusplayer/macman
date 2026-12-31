import AppKit
import Combine
import SwiftUI

// Carrying out a spoken order and answering on the island. The voice alone never shuts down, closes
// or deletes anything: those show a button, and nothing happens until it is pressed.

struct IslandReply: Identifiable {
    struct Action: Identifiable { let id = UUID(); let title: String; var tint: Color?; var undoes = false; let run: @MainActor () -> Void }
    let id = UUID()
    let heard: String                  // what was understood, so a mistake is seen at once
    var icon = "checkmark.circle.fill"
    var color = Color.green
    var text: String
    var thinking = false
    var actions: [Action] = []

    /// How long it stays: time to read it, and more if it waits for an answer.
    var seconds: Double { max(actions.isEmpty ? 4 : 12, min(30, 3 + Double(text.count) / 14)) }

    /// The sessions counted here, so the figure is always the same one.
    static func count(_ all: [LiveSession]) -> String {
        guard !all.isEmpty else { return L("No hay sesiones de IA abiertas.") }
        func names(_ l: [LiveSession]) -> String { l.prefix(4).map(\.project).joined(separator: ", ") + (l.count > 4 ? "…" : "") }
        let busy = all.filter(\.isBusy), waiting = all.filter(\.isWaiting), quiet = all.count - busy.count - waiting.count
        var parts: [String] = []
        if !waiting.isEmpty { parts.append(L("\(waiting.count) te espera\(waiting.count == 1 ? "" : "n") (\(names(waiting)))")) }
        if !busy.isEmpty { parts.append(L("\(busy.count) trabajando (\(names(busy)))")) }
        if quiet > 0 { parts.append(L("\(quiet) sin actividad")) }
        return "**\(all.count) \(all.count == 1 ? L("sesión abierta") : L("sesiones abiertas"))**: " + parts.joined(separator: ", ") + "."
    }

    static let maxLines = 8
    @MainActor func height(width: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let plain = String(inlineMarkdown(text).characters)
        let box = (plain as NSString).boundingRect(with: CGSize(width: width - 100, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let line = font.ascender - font.descender + font.leading
        return 12 + 15 + 3 + min((box.height / line).rounded(), CGFloat(Self.maxLines)) * 17 + (actions.isEmpty ? 0 : 34) + 14
    }
}

func inlineMarkdown(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
}

struct ReplyView: View {
    let reply: IslandReply
    let controller: IslandController
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if reply.thinking { ProgressView().controlSize(.small) } else { Image(systemName: reply.icon).font(.system(size: 18)).foregroundStyle(reply.color) }
            }
            .frame(width: 24, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("«\(reply.heard)»").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1).frame(height: 15)
                Text(inlineMarkdown(reply.text)).font(.system(size: 13)).lineLimit(IslandReply.maxLines)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !reply.actions.isEmpty {
                    HStack(spacing: 8) { ForEach(reply.actions) { a in IslandButton(a.title, tint: a.tint, run: a.run) } }.padding(.top, 6)
                }
            }
            Button { controller.dismissReply() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).padding(6).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).accessibilityLabel(reply.thinking ? "Cancelar" : "Descartar")
        }
        .padding(.horizontal, 18).padding(.top, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The user's own Claude or ChatGPT, for what is not a known order. Same tools and limits as the chat:
/// it can look, not change. Its conversation can be carried on in the app.
@MainActor
final class VoiceAssistant {
    static let shared = VoiceAssistant()
    let chat = ChatStore(root: Store.shared.root)
    private var last = Date.distantPast
    private var before: [(at: Date, heard: String, answer: String)] = []     // orders the assistant did not see
    static let memory: TimeInterval = 600      // how long the conversation goes on
    private var bag: AnyCancellable?
    private var settling = false               // the user has the answer; it is still writing its last sentence
    private var turn = 0

    static var isOff: Bool { UserDefaults.standard.string(forKey: "aiMode") == "off" }

    /// `update` gets what it is doing and, at the end, the answer.
    func ask(_ text: String, limits: [String: AccountLimit], update: @escaping @MainActor (_ text: String, _ done: Bool, _ failed: Bool) -> Void) {
        stop()
        let mine = turn
        guard chat.running else { return start(text, limits: limits, update: update) }
        Task {
            // cut in the middle of a turn, it believes afterwards that something failed
            for _ in 0..<60 where chat.running { try? await Task.sleep(for: .milliseconds(100)) }
            guard mine == turn else { return }
            settling = false
            stop()
            start(text, limits: limits, update: update)
        }
    }

    private func start(_ text: String, limits: [String: AccountLimit], update: @escaping @MainActor (_ text: String, _ done: Bool, _ failed: Bool) -> Void) {
        settling = false
        // a question soon after another one is about the same thing
        if Date().timeIntervalSince(last) > Self.memory || !ChatStore.ready(chat.account, limits) {
            if let a = ChatStore.best(limits) { chat.account = a }
            chat.newConversation()
        }
        chat.model = "haiku"               // an answer while the user waits
        var shown = ""
        bag = chat.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.bag != nil, let m = self.chat.messages.last else { return }
                if m.sessions != nil {                         // enough to ask the user: its last sentence only repeats it
                    self.bag = nil
                    self.last = Date()
                    self.settling = true
                    return update("", true, false)
                }
                if self.chat.running {
                    let now = m.tools.last ?? L("pensando")
                    guard now != shown else { return }      // not on every word that arrives
                    shown = now
                    update(now.prefix(1).uppercased() + now.dropFirst() + "…", false, false)
                } else if m.role != .user {
                    self.bag = nil
                    self.last = Date()
                    update(m.text.trimmingCharacters(in: .whitespacesAndNewlines), true, m.role == .notice)
                }
            }
        }
        let recap = Self.recap(before)
        before = []
        chat.send(text, note: recap + L("Pregunta hecha con la voz (puede tener palabras mal oídas). La respuesta se lee en una franja pequeña: máximo dos frases cortas, sin listas y sin contar lo que vas a hacer. Si propones un cambio de la isla, el botón Aplicar sale justo debajo."))
    }

    /// What was said and done without it, so "ciérrala" makes sense.
    func remember(_ heard: String, _ answer: String) { before = before.suffix(5) + [(Date(), heard, answer)] }

    static func recap(_ l: [(at: Date, heard: String, answer: String)], now: Date = Date()) -> String {
        let recent = l.filter { now.timeIntervalSince($0.at) < memory }
        return recent.isEmpty ? "" : L("Hace un momento, también con la voz: ") + recent.map { "«\($0.heard)» → \($0.answer)" }.joined(separator: "; ") + ". "
    }

    func stop() {
        bag = nil
        turn += 1
        if chat.running, !settling { chat.stop() }
    }
}

extension IslandController {
    static let orderExamples = L("«Pon el modo reunión», «mantén el Mac despierto dos horas», «empieza un pomodoro de 40 minutos», «llévame a» y un proyecto, «dile a» un proyecto «que corra las pruebas», «abre Claude en» un proyecto, «escanea mi Mac» o cualquier pregunta sobre tu Mac.")

    /// What the user said while holding the order key.
    func order(_ said: String) {
        VoiceAssistant.shared.stop()
        let pending = model.reply
        dismissReply()
        guard !said.trimmingCharacters(in: .whitespaces).isEmpty else {
            return answer(IslandReply(heard: "…", icon: "mic.slash.fill", color: .orange, text: L("No te oí. Mantén la tecla mientras hablas.")))
        }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var told = L("hecho")
        func say(_ text: String, _ icon: String = "checkmark.circle.fill", _ color: Color = .green, _ actions: [IslandReply.Action] = []) {
            told = text
            answer(IslandReply(heard: said, icon: icon, color: color, text: text, actions: actions))
        }
        func awake(_ secs: Double?) { let r = awakeReply(secs, heard: said); told = r.text; answer(r) }
        switch VoiceOrder.parse(said, sessions: model.ordered, apps: apps.compactMap(\.localizedName), projects: CodeProjects.shared.list,
                                language: DictationStore.shared.config.locale.hasPrefix("en") ? "en" : "es") {
        case .nothing: return
        case .yes:
            // the voice alone never confirms: the same question again
            guard var p = pending, !p.thinking, p.actions.contains(where: { $0.tint != nil }) else { return askAssistant(said) }
            if !p.text.hasPrefix(L("Confírmalo")) { p.text = L("Confírmalo con el botón. ") + p.text }
            return answer(p)
        case .undo:
            guard let u = lastUndo, Date().timeIntervalSince(u.at) < 120 else { return askAssistant(said) }
            u.run()
            say(L("Deshecho."), "arrow.uturn.backward.circle.fill")
        case .help: say(L("Puedes decir: ") + Self.orderExamples, "mic.fill", .white)
        case .profile(let p):
            let before = model.prefs.profile
            guard p != before else { return say(L("Ya estás en el perfil \(p.title)."), p.icon) }
            use(p)
            say(L("Perfil **\(p.title)** activado."), p.icon, .green, [.init(title: L("Deshacer"), undoes: true) { [weak self] in self?.dismissReply(); self?.use(before) }])
        case .awake(let secs):
            awake(secs)
        case .awakeHowLong:
            say(L("¿Cuánto tiempo lo mantengo despierto?"), "cup.and.saucer.fill", .yellow, KeepAwake.choices.map { c in
                .init(title: c.title) { [weak self] in if let self { self.answer(self.awakeReply(c.seconds, heard: said)) } }
            })
        case .awakeOff:
            KeepAwake.shared.stop()
            say(L("El Mac ya puede dormirse solo."), "moon.fill", .white)
        case .session(let id):
            guard let s = model.sessions.first(where: { $0.id == id }) else { return }
            let same = model.sessions.filter { $0.project == s.project }.count
            guard goTo(s) else { return say(L("No encuentro la ventana de \(s.project)."), "exclamationmark.triangle.fill", .orange) }
            say(L("Te llevé a **\(s.project)**.") + (same > 1 ? L(" Hay \(same) sesiones de ese proyecto: esta es la más urgente.") : ""), "arrow.right.circle.fill")
        case .waitingSession:
            guard let s = model.ordered.first(where: \.isWaiting) else { return say(L("Ninguna sesión te está esperando.")) }
            guard goTo(s) else { return say(L("No encuentro la ventana de \(s.label)."), "exclamationmark.triangle.fill", .orange) }
            say("**\(s.label)**: " + waitText(s.waitingFor), "bubble.left.fill", .blue)
        case .page(let p):
            if !openByVoice(p) { Router.shared.open(p == .sessions ? .agents : (p == .disk ? .space : .performance)) }
        case .section(let s): Router.shared.open(s)
        case .pomodoro(let o):
            guard let r = pomodoro(o, heard: said) else { return askAssistant(said) }
            told = r.text
            answer(r)
        case .ports:
            Router.shared.exploreTab = .ports
            Router.shared.open(.projects)
        case .scan: if !openByVoice(.scan) { Router.shared.open(.home); ScanStore.shared.run() }
        case .clean: use(.clean)               // it shows what it would delete and asks
        case .closeIdle: use(.closeIdle)       // the same
        case .closeSession(let id):
            guard let s = model.sessions.first(where: { $0.id == id }) else { return }
            let p = SessionProposal(.close, [s])
            told = p.question()
            answer(closing(p, heard: said))
        case .tell(let ids, let text):
            let r = telling(ids, text, heard: said)
            told = r.text
            answer(r)
        case .start(let folder, let text):
            let r = starting(folder, text, heard: said)
            told = r.text
            answer(r)
        case .noSuchPlace(let name): say(L("No encuentro una sesión ni un proyecto que se llame «\(name)»."), "questionmark.circle.fill", .orange)
        case .power(let a):
            // the word is the first press; the button, the second
            let busy = model.sessions.filter(\.isBusy).count
            let what = a == .sleep ? (busy > 0 ? L("Las sesiones de IA que trabajan se pausarán.") : "") : PowerAction.warning(busy: busy)
            say([L("¿Pongo el Mac en reposo?"), L("¿Reinicio el Mac?"), L("¿Apago el Mac?")][PowerAction.allCases.firstIndex(of: a)!] + (what.isEmpty ? "" : " " + what), a.icon, .orange,
                [.init(title: a.title, tint: .red.opacity(0.75)) { [weak self] in self?.dismissReply(); self?.powerNow(a, heard: said) }, cancel])
        case .quit(let name):
            guard let app = apps.first(where: { $0.localizedName == name }), let path = app.bundleURL?.path else { return }
            let use = AppUsage(app: name, memory_mb: 0, cpu_pct: 0, processes: 1, bundle: path)
            guard isQuittable(use) else { return say(L("\(name) no se puede cerrar desde aquí."), "xmark.circle.fill", .orange) }
            guard !hostsSessions(path) else { return say(L("\(name) tiene sesiones de IA abiertas y se cortarían. Ciérrala tú si quieres."), "exclamationmark.triangle.fill", .orange) }
            say(L("¿Cierro **\(name)**? Si tienes algo sin guardar, te preguntará."), "xmark.app.fill", .orange,
                [.init(title: L("Cerrar \(name)"), tint: .red.opacity(0.75)) { [weak self] in self?.dismissReply(); quitApp(use, store: Store.shared) }, cancel])
        case .status(let topic):
            guard model.prefs.enabled || topic == .sessions else {        // without the island nobody reads the figures: two readings, for the processor
                LiveStats.shared.sample()
                let wait = IslandReply(heard: said, text: L("Midiendo…"), thinking: true)
                answer(wait)
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    LiveStats.shared.sample()
                    let r = statusReply(topic, heard: said)
                    VoiceAssistant.shared.remember(said, r.text)
                    if model.reply?.id == wait.id { answer(r) }
                }
                return
            }
            let r = statusReply(topic, heard: said)
            told = r.text
            answer(r)
        case .ask: return askAssistant(said)
        }
        VoiceAssistant.shared.remember(said, told)
    }

    private var cancel: IslandReply.Action { .init(title: L("Cancelar")) { [weak self] in self?.dismissReply() } }

    /// Which sessions, and the button that closes them.
    private func closing(_ p: SessionProposal, heard: String) -> IslandReply {
        IslandReply(heard: heard, icon: "xmark.circle.fill", color: .orange, text: p.question(), actions: [
            .init(title: p.button, tint: .red.opacity(0.75)) { [weak self] in
                let wait = IslandReply(heard: heard, text: L("Cerrando…"), thinking: true)
                self?.answer(wait)
                Task {
                    let r = await p.close()
                    VoiceAssistant.shared.remember(p.button, r.text)
                    // the user may be on something else by now
                    guard let now = self?.model.reply?.id, now == wait.id else { return }
                    self?.answer(IslandReply(heard: heard, icon: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", color: r.ok ? .green : .orange, text: r.text,
                                             actions: r.resume.isEmpty ? [] : [.init(title: L("Copiar comando para retomarla")) { copyText(r.resume); self?.dismissReply() }]))
                }
            }, cancel])
    }

    private func awakeReply(_ secs: Double?, heard: String) -> IslandReply {
        stayAwake(secs)
        guard KeepAwake.shared.until != nil else { return IslandReply(heard: heard, icon: "exclamationmark.triangle.fill", color: .orange, text: L("macOS no me dejó mantenerlo despierto.")) }
        return IslandReply(heard: heard, icon: "cup.and.saucer.fill", color: .yellow, text: secs.map { L("El Mac seguirá despierto \(fmtSpan(Int($0))).") } ?? L("El Mac seguirá despierto hasta que lo quites."),
                           actions: [.init(title: L("Quitar"), undoes: true) { [weak self] in KeepAwake.shared.stop(); self?.dismissReply() }])
    }

    private func statusReply(_ topic: VoiceOrder.Topic, heard: String) -> IslandReply {
        let live = LiveStats.shared
        func say(_ text: String, _ icon: String, _ color: Color) -> IslandReply { IslandReply(heard: heard, icon: icon, color: color, text: text) }
        let mem = String(format: L("**%.1f de %.0f GB** de memoria en uso"), live.memUsedGB, live.memTotalGB) + (live.memLevel == .ok ? L(", sin presión") : L(", con presión"))
        let disk = L("**\(fmtDisk(live.diskFreeGiB)) libres** de \(fmtDisk(live.diskTotalGiB)) de disco")
        let cpu = L("procesador al **\(live.cpuPct ?? 0)%**")
        let battery = live.battery.map { L("batería al **\($0.pct)%**") + ($0.charging ? L(", con el cargador") : "") }
        switch topic {
        case .memory: return say(L("Hay ") + mem + ".", "memorychip", live.memLevel.color)
        case .disk: return say(L("Quedan ") + disk + ".", "internaldrive", live.diskLevel.color)
        case .cpu: return say(live.cpuPct == nil ? L("Aún no tengo la medida del procesador.") : cpu.prefix(1).uppercased() + cpu.dropFirst() + ".", "cpu", live.cpuLevel.color)
        case .battery: return say(battery.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." } ?? L("Este Mac no tiene batería."), "battery.75percent", .white)
        case .sessions: return say(IslandReply.count(model.sessions), "sparkles", .white)
        case .all:
            let s = IslandSummary(mem: live.memLevel, disk: live.diskLevel, cpuBusy: live.cpuBusy)
            return say(L("**\(s.text).** Hay \(mem), \(cpu) y \(disk)."), "gauge.with.dots.needle.33percent", s.level.color)
        }
    }

    private func askAssistant(_ said: String) {
        guard !VoiceAssistant.isOff else {
            return answer(IslandReply(heard: said, icon: "questionmark.circle.fill", color: .orange, text: L("No conozco esa orden. Puedes decir: ") + Self.orderExamples))
        }
        let r = IslandReply(heard: said, text: L("Pensando…"), thinking: true)
        answer(r)
        VoiceAssistant.shared.ask(said, limits: Store.shared.full?.agents.limits?.accounts ?? [:]) { [weak self] text, done, failed in
            guard let self, self.model.reply?.id == r.id else { return }
            if done, !failed, let p = VoiceAssistant.shared.chat.messages.last?.sessions {
                if p.action == .close { return self.answer(self.closing(p, heard: said)) }
                let ok = self.goTo(p.sessions[0])
                return self.answer(IslandReply(heard: said, icon: ok ? "arrow.right.circle.fill" : "exclamationmark.triangle.fill", color: ok ? .green : .orange,
                                               text: ok ? L("Te llevé a **\(p.sessions[0].project)**.") : L("No encuentro la ventana de \(p.sessions[0].project).")))
            }
            var now = r
            now.text = text.isEmpty ? L("Preparé una respuesta en la app.") : text
            now.thinking = !done
            if done {
                (now.icon, now.color) = failed ? ("exclamationmark.triangle.fill", .orange) : ("sparkles", .white)
                now.actions = [.init(title: L("Seguir en Macman")) { [weak self] in self?.dismissReply(); self?.close(); Router.shared.continueVoice() }]
                if let p = VoiceAssistant.shared.chat.messages.last?.proposal {
                    now.text += "\n" + p.lines.joined(separator: " · ")
                    now.actions.insert(.init(title: L("Aplicar"), tint: .accentColor) { [weak self] in
                        var p = p
                        p.apply()
                        self?.answer(IslandReply(heard: said, text: L("Aplicado."), actions: [.init(title: L("Deshacer")) { [weak self] in p.undo(); self?.dismissReply() }]))
                    }, at: 0)
                }
            }
            self.answer(now)
        }
    }
}
