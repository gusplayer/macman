import Foundation

// A conversation read in the island (SessionTalk.swift).

@MainActor func talkTests() {
    typealias T = Lines
    func talk(_ l: [String], whole: Bool = true) -> [SessionTalk.Piece] { SessionTalk(Data((l + T.after).joined(separator: "\n").utf8), whole: whole).pieces }
    let human: [String: Any] = ["origin": ["kind": "human"]]
    let run = T.call("1", "Bash", ["command": "make", "description": "Compilar la app"]), read = T.call("2", "Read", ["file_path": "/x/y/Home.swift"])
    let l = [T.prompt("arregla el login", human), T.text("Miro el **código**.\n\nY sigo."), run, T.result("1"), read, T.result("2"), T.text("Listo.")]
    check(talk(l) == [.user("arregla el login"), .claude("Miro el **código**.\n\nY sigo."), .steps(2, last: L("Leer \("Home.swift")")), .claude("Listo.")], "la conversación en orden y los pasos juntos: \(talk(l))")
    check(talk(Array(l.prefix(3))).last == .steps(1, last: "Compilar la app") && SessionTalk(Data(l.prefix(3).joined(separator: "\n").utf8), whole: true).doing == "Compilar la app", "lo que hace ahora")
    check(talk(Array(l.dropFirst(1)), whole: false).first == .steps(2, last: L("Leer \("Home.swift")")), "la primera línea cortada no cuenta")

    // what is not the user's is not shown as theirs
    let notHis = [T.prompt("tarea", ["origin": ["kind": "task-notification"]]), T.prompt("<task-notification>x</task-notification>"), T.prompt("x", ["isMeta": true]), T.prompt("x", ["isCompactSummary": true]),
                  T.prompt("x", ["isSidechain": true]), T.prompt("<command-name>/model</command-name>"), T.prompt("<system-reminder>\nsecreto\n</system-reminder>")]
    check(talk(notHis).isEmpty, "lo que no escribió el usuario no sale: \(talk(notHis))")
    check(talk([T.prompt("<system-reminder>\nnota\n</system-reminder>hola")]) == [.user("hola")], "sin las notas internas de Claude Code")
    let queued = T.json(["type": "attachment", "attachment": ["type": "queued_command", "prompt": "y esto", "origin": ["kind": "human"]]])
    check(talk([queued]) == [.user("y esto")], "lo escrito mientras trabajaba")
    check(talk([T.prompt("a"), T.prompt("[Request interrupted by user]")]).last == .note(L("Lo paraste aquí")), "parada por el usuario")
    if case .note(let n)? = talk([T.prompt("a"), T.error("server_error")]).last { check(n == "Fallo del servidor de Claude" || L10n.isEnglish, "un error: \(n)") } else { check(false, "un error se dice") }

    // text of others
    check(SessionTalk.shown("rm\u{202E} x\u{7}\n\n  y") == "rm x\n\n  y", "sin caracteres que lo disfracen, y con sus párrafos")
    check(SessionTalk.shown("| Qué | Cómo |\n|---|---|\n| Web | lista | hoy |\n\n```\n| a | b |\n```") == "Qué · Cómo\n\n- Web: lista · hoy\n\n```\n| a | b |\n```", "una tabla, como lista: \(SessionTalk.shown("| Qué | Cómo |\n|---|---|\n| Web | lista | hoy |"))")
    check(SessionTalk.shown(String(repeating: "a", count: 9000)).count == SessionTalk.longest + 1, "un texto enorme se corta")
    check(talk((0..<80).map { T.prompt("n\($0)") }).count == SessionTalk.most, "solo lo último")
    check(SessionTalk.step("Bash", ["command": "ls\n-la"]) == "ls -la" && SessionTalk.step("mcp__linear__GetIssue", [:]) == "linear: GetIssue", "un paso sin descripción")

    // the page
    let c = IslandController.shared, m = c.model, before = (m.prefs, m.sessions, m.call)
    defer { (m.prefs, m.sessions, m.call) = before; (m.talkOf, m.talk) = (nil, nil) }
    let s = LiveSession(pid: 1, sessionId: "s1", cwd: "/x/web", status: "busy", waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil), codex = LiveSession(pid: 2, sessionId: "s2", cwd: "/x", status: "idle", waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil, provider: .codex)
    m.prefs = IslandPrefs(); m.call = nil; m.sessions = [s, codex]
    check(m.canRead(s) && !m.canRead(codex), "se leen las de Claude")
    m.prefs.eventText = false
    check(!m.canRead(s), "con el texto de los avisos apagado, no")
    check(IslandPage.talk.home == .main && !IslandPage.talk.isTab, "se vuelve a las sesiones")
    m.talkOf = s; m.sessions = [codex]
    check(m.talkSession?.sessionId == "s1", "si se cierra mientras se lee, se queda lo leído")
}

/// How long a real one takes, without showing anything of it.
func talkCost() {
    let root = NSHomeDirectory() + "/.claude/projects/", fm = FileManager.default
    let all = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).flatMap { d in ((try? fm.contentsOfDirectory(atPath: root + d)) ?? []).filter { $0.hasSuffix(".jsonl") }.map { root + d + "/" + $0 } }
    guard let big = all.max(by: { ((try? fm.attributesOfItem(atPath: $0))?[.size] as? Int ?? 0) < ((try? fm.attributesOfItem(atPath: $1))?[.size] as? Int ?? 0) }) else { return }
    let t = Date(), r = SessionTalk.read(big)
    print(String(format: "Leer la conversación más larga: %.0f ms, %d piezas", Date().timeIntervalSince(t) * 1000, r?.pieces.count ?? 0))
}
