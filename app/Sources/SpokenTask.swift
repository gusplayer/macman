import AppKit

// "Dile a dovely que corra las pruebas" and "abre Claude en netadmin y que revise los errores": what
// was said, for whom, and handing it over. Nothing is sent without the button: the microphone mishears,
// and a session may change code without asking.

/// A folder with code where a session can be opened.
struct CodeProject: Equatable {
    let path: String
    var name: String { (path as NSString).lastPathComponent }
}

enum SpokenTask {
    /// The words as they were said: `folded` has exactly one plain character for each one of `said`, so
    /// what is recognized in one is cut from the other with its accents and capitals.
    struct Reader {
        let said: [Character], folded: [Character]
        var at = 0
        let stops: [String]            // a name ends before these
        init(_ s: String, stops: [String] = ["que"]) {
            self.stops = stops
            said = Array(s)
            folded = said.map { String($0).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es")).lowercased().first ?? " " }
        }
        mutating func take(_ pattern: String) -> Bool {
            let rest = String(folded[at...])
            guard let r = rest.range(of: "^(?:\(pattern))", options: .regularExpression), !r.isEmpty else { return false }
            at += rest.distance(from: rest.startIndex, to: r.upperBound)
            return true
        }
        func next(_ pattern: String) -> Bool { var c = self; return c.take(pattern) }
        mutating func pause() { _ = take("[\\s,.:;¡!¿?«»\"]+") }
        var rest: String { String(said[at...]) }
        /// The next words, and where each one ends. A name does not go on after a comma or a stop.
        func words(_ most: Int) -> [(String, end: Int)] {
            var out: [(String, Int)] = [], i = at
            while out.count < most {
                while i < folded.count, folded[i] == " " { i += 1 }
                var j = i
                while j < folded.count, folded[j] != " " { j += 1 }
                let raw = String(folded[i..<j]), w = raw.filter { $0.isLetter || $0.isNumber }
                guard !w.isEmpty, !stops.contains(w), w != "y" || !out.isEmpty else { break }
                out.append((w, j))
                if let l = raw.last, ",:;.?!".contains(l) { break }
                i = j
            }
            return out
        }
    }

    private static let session = "(?:sesion|terminal|pestana|agente|chat|proyecto|repo|carpeta)"

    /// nil: it is not a task for a session, but some other order.
    static func parse(_ said: String, sessions: [LiveSession], projects: [CodeProject]) -> VoiceOrder? {
        var r = Reader(said)
        r.pause()
        while r.take("(?:oye|hola|hey|ok|okay|vale|bueno|mac ?man|por favor|porfa|(?:me )?(?:puedes|podrias)|(?:quiero|necesito) que|quiero|necesito)\\b") { r.pause() }

        let asks = r.next("(?:le )?pregunt")
        let plain = r.next("(?:di|pide|manda|mandar|envia|enviar|escribe|escribir|pregunta|preguntar) ")
        if r.take("(?:le )?(?:dile|digale|decirle|pidele|pidale|pedirle|ordenale|preguntale|preguntarle|mandale|mandarle|enviale|enviarle|escribele|escribirle)\\b *(?=(?:a|al|en|que|si)\\b|,|:)")
            || r.take("(?:di|pide|manda|mandar|envia|enviar|escribe|escribir|pregunta|preguntar)(?= (?:a|al|en) )") {
            r.pause()
            var named = false
            if r.take("(?:a|al|en|para)\\b") {
                r.pause()
                if r.take("(?:el |mi |la )?(?:mac|computador\\w*|compu)\\b") { return nil }
                _ = r.take("(?:el|la|mi|los)\\b *")
                named = true
                let claude = r.next("claude\\b(?! (?:de|en) )")      // "a Claude": any of them
                if r.take("(?:\(session)|claude)(?: de claude)?\\b") {
                    named = !claude && !r.next("[,:]") && !r.next(" *(?:que|si)\\b(?! esta en)")
                    r.pause()
                    _ = r.take("(?:de|del|en|que esta en|llamada)\\b *(?:(?:el|la)\\b *)?(?:proyecto\\b *)?")
                }
            }
            if !named {
                let text = task(&r)
                return asks || text.isEmpty ? nil : .tell([], text)      // "pregúntale por qué…": a question for the assistant
            }
            guard let place = find(&r, sessions, projects) else { return plain ? nil : .noSuchPlace(guess(r)) }    // "manda a imprimir…"
            let text = task(&r)
            guard !text.isEmpty else { return nil }
            switch place {
            case .sessions(let ids): return .tell(ids, text)
            case .project(let path): return .start(path, text)
            }
        }

        let new = "(?:(?:una |otra )(?:nueva )?sesion(?: nueva)?|nueva sesion|sesion nueva|(?:un |otro )?(?:nuevo )?claude(?: code)?(?: nuevo)?)(?: (?:de|con) claude(?: code)?)?\\b"
        guard r.take("(?:(?:abr|inici|cre|lanz|arranc|empiez|empez|comienz)\\w*(?: me)? )\(new)") || r.take("(?:una )?(?:nueva sesion|sesion nueva)(?: (?:de|con) claude(?: code)?)?\\b") else { return nil }
        let claude = r.at
        r.pause()
        if r.take("(?:en|de|del|para|con)\\b *(?:(?:el|la|mi)\\b *)?(?:\(session)\\b *(?:de\\b *)?)?") {
            // where: the folder, whether or not something is already open there
            guard let place = find(&r, [], projects + sessions.map { CodeProject(path: $0.cwd) }), case .project(let path) = place else { return .noSuchPlace(guess(r)) }
            return .start(path, task(&r))
        }
        let text = task(&r)
        // "abre Claude": the app of that name, perhaps
        return text.isEmpty && String(r.folded[..<claude]).contains("claude") && !String(r.folded[..<claude]).contains("sesion") ? nil : .start(nil, text)
    }

    enum Place { case sessions([String]), project(String) }

    /// The longest run of words that is a name; what sounds like one, only if none is exact.
    static func find(_ r: inout Reader, _ sessions: [LiveSession], _ projects: [CodeProject]) -> Place? {
        let w = r.words(5)
        var best: (off: Int, end: Int, place: Place)?
        for n in stride(from: w.count, to: 0, by: -1) {
            let heard = w[..<n].map(\.0).joined()
            guard heard.count >= 2 else { continue }
            func near(_ name: String) -> Int {
                let name = squash(name)
                return name == heard ? 0 : (heard.count >= 4 ? VoiceOrder.distance(heard, name) : 99)
            }
            func keep(_ off: Int, _ p: Place) {
                guard off <= max(1, heard.count / 4), off < best?.off ?? 99 else { return }
                best = (off, w[n - 1].end, p)
            }
            if let off = sessions.map({ near($0.project) }).min() { keep(off, .sessions(sessions.filter { near($0.project) == off }.map(\.id))) }
            if let s = sessions.first(where: { $0.title.map(squash) == heard }) { keep(0, .sessions([s.id])) }
            if let p = projects.min(by: { near($0.name) < near($1.name) }) { keep(near(p.name), .project(p.path)) }    // the most recent of those alike
        }
        guard let best else { return nil }
        r.at = best.end
        return best.place
    }

    private static func squash(_ s: String) -> String { VoiceOrder.plain(s).replacingOccurrences(of: " ", with: "") }
    static func guess(_ r: Reader) -> String { String(r.words(3).map(\.0).joined(separator: " ").prefix(40)) }

    /// What is left is the task. "que corra las pruebas" is already an order without its "que".
    private static func task(_ r: inout Reader) -> String {
        r.pause()
        while r.take("(?:y|para que|para|dile|pidele|(?:con|ponle|dale) (?:esta |la )?(?:tarea|orden)(?: de)?)\\b") { r.pause() }
        if r.next("que\\b"), !r.rest.lowercased().hasPrefix("qué") { _ = r.take("que\\b"); r.pause() }
        return clean(r.rest)
    }

    static func clean(_ rest: String) -> String {
        // at the start these are commands of Claude Code, not words
        let t = rest.drop { $0.isWhitespace || "/!#@&-".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.prefix(1).uppercased() + t.dropFirst()
    }
}

/// The user's projects, the most recent first. Read when an order begins, so they are there when it ends.
@MainActor
final class CodeProjects {
    static let shared = CodeProjects()
    private(set) var list: [CodeProject] = []
    private var at = Date.distantPast
    func refresh(olderThan seconds: Double = 600) {
        guard Date().timeIntervalSince(at) > seconds else { return }
        at = Date()
        Task {
            guard case .success(let p) = await Store.read(ExProjects.self, ["explore", "projects"]) else { at = .distantPast; return }
            list = p.projects.sorted { ($0.last_activity ?? 0) > ($1.last_activity ?? 0) }.map { CodeProject(path: $0.path) }
        }
    }
}

/// Opens a terminal tab in a folder with Claude and its first task.
enum SessionLauncher {
    static let taskFile = DictationPaths.dir + "/task.txt"
    static let config = "macman-tarea"

    /// What the terminal runs. The task is never part of it: it is read from a file, as one argument.
    static func command(account: String?, task: Bool) -> String {
        let dir = account.flatMap { $0.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) == nil ? nil : ($0 == "personal" ? ".claude" : ".claude-" + $0) }
        return (dir.map { "CLAUDE_CONFIG_DIR=\"$HOME/\($0)\" " } ?? "") + "claude" + (task ? " -- \"$(cat \"$HOME/Library/Application Support/mac-care/task.txt\")\"" : "")
    }

    static func warpTab(folder: String, command: String) -> String {
        func q(_ s: String) -> String {
            "\"" + s.unicodeScalars.map { $0 == "\\" || $0 == "\"" ? "\\\($0)" : ($0.value < 32 || $0.value == 127 ? String(format: "\\u%04X", $0.value) : String($0)) }.joined() + "\""
        }
        return "name = \"Macman\"\n\n[[panes]]\nid = \"main\"\ntype = \"terminal\"\ndirectory = \(q(folder))\ncommands = [\(q(command))]\n"
    }

    /// The account last used in that folder: each project has its own.
    static func account(for folder: String, home: String = NSHomeDirectory()) -> String? {
        let slug = String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }), fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: home)) ?? []).filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.compactMap { d -> (String, Date)? in
            let dir = home + "/" + d + "/projects/" + slug
            let last = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".jsonl") }
                .compactMap { (try? fm.attributesOfItem(atPath: dir + "/" + $0))?[.modificationDate] as? Date }.max()
            return last.map { (d == ".claude" ? "personal" : String(d.dropFirst(".claude-".count)), $0) }
        }.max { $0.1 < $1.1 }?.0
    }

    /// What went wrong, or nil.
    @MainActor static func open(_ folder: String, account: String?, task: String) async -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else { return L("Esa carpeta ya no existe.") }
        if !task.isEmpty {
            try? fm.createDirectory(atPath: DictationPaths.dir, withIntermediateDirectories: true)
            guard fm.createFile(atPath: taskFile, contents: Data(task.utf8), attributes: [.posixPermissions: 0o600]) else { return L("No pude guardar la tarea.") }
        }
        let command = Self.command(account: account, task: !task.isEmpty)
        let warp = ["dev.warp.Warp-Stable", "dev.warp.Warp-Preview"].first { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        if let warp, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: warp) {
            let dir = NSHomeDirectory() + (warp.hasSuffix("Preview") ? "/.warp-preview" : "/.warp") + "/tab_configs", file = dir + "/" + config + ".toml"
            do {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try warpTab(folder: folder, command: command).write(toFile: file, atomically: true, encoding: .utf8)
            } catch { return L("No pude preparar la pestaña de Warp.") }
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            do { try await NSWorkspace.shared.open([URL(string: "warp://tab_config/" + config)!], withApplicationAt: app, configuration: c) } catch { return L("No pude abrir Warp.") }
            forget([file, taskFile])
            return nil
        }
        let line = "cd -- '" + folder.replacingOccurrences(of: "'", with: "'\\''") + "' && " + command
        let ok = await Task.detached {
            Subprocess.run(["/usr/bin/osascript", "-e", "on run argv", "-e", "tell application \"Terminal\" to do script (item 1 of argv)",
                            "-e", "tell application \"Terminal\" to activate", "-e", "end run", line], timeout: 60)?.status == 0
        }.value
        forget([taskFile])
        return ok ? nil : L("No pude abrir Terminal.")
    }

    private static var turn = 0
    /// Read by then; and the tab must not stay in Warp's menu.
    @MainActor private static func forget(_ files: [String]) {
        turn += 1
        let mine = turn
        Task {
            try? await Task.sleep(for: .seconds(45))
            if mine == turn { files.forEach { try? FileManager.default.removeItem(atPath: $0) } }
        }
    }
}

// MARK: - On the island

extension IslandController {
    private var stop: IslandReply.Action { .init(title: L("Cancelar")) { [weak self] in self?.dismissReply() } }
    private static func quote(_ s: String) -> String { "«" + (s.count > 260 ? s.prefix(260) + "…" : s) + "»" }
    private func problem(_ text: String, _ heard: String, _ actions: [IslandReply.Action] = []) -> IslandReply {
        IslandReply(heard: heard, icon: "exclamationmark.triangle.fill", color: .orange, text: text, actions: actions)
    }

    /// Which session, if it is not clear; then the text and the button.
    func telling(_ ids: [String], _ text: String, heard: String) -> IslandReply {
        var to = model.ordered.filter { ids.contains($0.id) }
        if ids.isEmpty {
            to = model.ordered.filter { $0.provider == .claude }
            // "dile que…": the one just spoken about
            if let last = lastTold, Date().timeIntervalSince(last.at) < VoiceAssistant.memory, let s = to.first(where: { $0.id == last.id }) { to = [s] }
        }
        guard let first = to.first else { return problem(L("No hay ninguna sesión de Claude abierta."), heard) }
        guard to.count > 1 else { return telling(first, text, heard: heard) }
        return IslandReply(heard: heard, icon: "questionmark.circle.fill", color: .white, text: L("¿A qué sesión se lo digo? \(Self.quote(text))"), actions: to.prefix(3).map { s in
            .init(title: s.label) { [weak self] in if let self { self.answer(self.telling(s, text, heard: heard)) } }
        })
    }

    private func telling(_ s: LiveSession, _ text: String, heard: String) -> IslandReply {
        lastTold = (Date(), s.id)
        let editor = CodeEditor.of(hostApp(of: s.pid)) == nil ? nil : L("Está en la terminal de un editor y ahí no puedo comprobar que sea su pestaña.")
        if let why = s.cannotBeTold ?? editor { return problem("**\(s.label)**: \(why)", heard, [copyAndGo(s, text), stop]) }
        return IslandReply(heard: heard, icon: "paperplane.fill", color: .blue,
                           text: L("¿Se lo envío a **\(s.label)**\(s.title == nil ? "" : " (\(s.project))")?\(s.isBusy ? L(" Está trabajando: lo leerá cuando pueda.") : "")\n\(Self.quote(text))"), actions: [
            .init(title: L("Enviar"), tint: .accentColor) { [weak self] in self?.tell(s, text, submit: true, heard: heard) },
            .init(title: L("Solo escribirlo")) { [weak self] in self?.tell(s, text, submit: false, heard: heard) }, stop])
    }

    private func copyAndGo(_ s: LiveSession, _ text: String) -> IslandReply.Action {
        .init(title: L("Copiar e ir")) { [weak self] in copyText(text); self?.dismissReply(); self?.visit(s) }
    }

    private func tell(_ s: LiveSession, _ text: String, submit: Bool, heard: String) {
        let wait = IslandReply(heard: heard, text: L("Escribiendo en \(s.label)…"), thinking: true)
        answer(wait)
        Task {
            var out = DictationDelivered(delivered: false, why: L("No encuentro su ventana."))
            if let app = hostApp(of: s.pid), goTo(s) {
                answer(wait)                                   // going there closes the island
                try? await Task.sleep(for: .milliseconds(500))
                // it may have asked something meanwhile: what is typed there would answer it
                let now = SessionWatch.shared.sessions.first { $0.id == s.id }
                if let why = now.map(\.cannotBeTold) ?? L("Ya se cerró.") { out.why = why } else {
                    out = await DictationStore.shared.deliver(DictationDelivery(text: text, app: app.processIdentifier, title: s.title ?? "", submit: submit))
                }
            }
            let done = out.delivered ? (submit ? L("Enviado a **\(s.label)**.") : L("Escrito en **\(s.label)**. Pulsa Intro para enviarlo.")) : L("No lo envié. \(out.why ?? "") Lo copié: pégalo con ⌘V.")
            if !out.delivered { copyText(text) }
            VoiceAssistant.shared.remember(heard, done)
            guard model.reply?.id == wait.id else { return }
            answer(out.delivered ? IslandReply(heard: heard, text: done) : problem(done, heard))
        }
    }

    func starting(_ folder: String?, _ text: String, heard: String) -> IslandReply {
        guard let folder else {
            let recent = CodeProjects.shared.list.prefix(3)
            guard !recent.isEmpty else { return problem(L("Di también en qué proyecto: «abre Claude en» y su nombre."), heard) }
            return IslandReply(heard: heard, icon: "questionmark.circle.fill", color: .white, text: L("¿En qué proyecto abro Claude?") + (text.isEmpty ? "" : " " + Self.quote(text)), actions: recent.map { p in
                .init(title: p.name) { [weak self] in if let self { self.answer(self.starting(p.path, text, heard: heard)) } }
            })
        }
        let account = SessionLauncher.account(for: folder), name = (folder as NSString).lastPathComponent
        let with = account.map { L(", con la cuenta \(Store.shared.identity($0).name)") } ?? ""
        return IslandReply(heard: heard, icon: "plus.bubble.fill", color: .blue, text: L("¿Abro una sesión de Claude en **\(name)**\(with)?") + (text.isEmpty ? "" : "\n" + Self.quote(text)), actions: [
            .init(title: text.isEmpty ? L("Abrir") : L("Abrir y enviar"), tint: .accentColor) { [weak self] in
                let wait = IslandReply(heard: heard, text: L("Abriendo Claude en \(name)…"), thinking: true)
                self?.answer(wait)
                Task {
                    let bad = await SessionLauncher.open(folder, account: account, task: text)
                    let done = bad ?? L("Abrí Claude en **\(name)**\(text.isEmpty ? "" : L(" con la tarea")).")
                    VoiceAssistant.shared.remember(heard, done)
                    guard let self, self.model.reply?.id == wait.id else { return }
                    self.answer(bad == nil ? IslandReply(heard: heard, text: done) : self.problem(done, heard))
                }
            }, stop])
    }
}

extension LiveSession {
    /// Why nothing may be typed there now; nil: it may.
    var cannotBeTold: String? {
        if kind == "remote-control" { return L("Es de control remoto: ahí no se escribe.") }
        if isPanel { return L("Está en el panel de un editor y ahí no puedo escribir.") }
        if provider != .claude { return L("Solo sé escribir en sesiones de Claude Code.") }
        if isWaiting { return waitText(waitingFor) + L(". Contéstale tú primero: lo que yo escriba ahí podría aprobar algo.") }
        if parkedJobId != nil { return L("Está en segundo plano y no sé qué hay en su pestaña.") }
        if status != "idle" && status != "busy" { return L("No sé en qué está ahora.") }
        return title == nil ? L("Aún no tiene título y no puedo comprobar que sea su pestaña.") : nil
    }
}
