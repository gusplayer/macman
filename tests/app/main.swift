import AppKit
import SwiftUI

// Tests of the Swift side that need no permissions and no network. The island's window is opened
// for ~3 s, fully transparent.
// Built with -D TESTING together with app/Shared, app/Sources and app/Dictation (minus its main).
// `tests/app/run.sh [folder]`: with a folder it also writes pictures of the island there.

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FALLO (línea \(line)): \(what)") }
}

// MARK: the talk key

func play(_ k: inout TalkKey, _ steps: [(CGEventType, Int64, CGEventFlags, Double)]) -> [TalkKey.Action] {
    steps.map { k.handle($0.0, code: $0.1, flags: $0.2, at: $0.3) }.filter { $0 != .none }
}
func talkKeyTests() {
    let fn = CGEventFlags.maskSecondaryFn
    var k = TalkKey(.fn)
    check(play(&k, [(.flagsChanged, 63, fn, 0), (.flagsChanged, 63, [], 2)]) == [.begin, .finish], "mantener fn dicta")
    k = TalkKey(.fn)
    check(play(&k, [(.flagsChanged, 63, fn, 0), (.flagsChanged, 63, [], 0.1)]) == [.begin, .cancel], "un toque corto no escribe nada")
    k = TalkKey(.fn)
    check(play(&k, [(.flagsChanged, 63, fn, 0), (.keyDown, 123, fn, 0.1), (.flagsChanged, 63, [], 1)]) == [.begin, .cancel], "fn+flecha cancela")
    k = TalkKey(.fn)
    check(play(&k, [(.flagsChanged, 63, fn, 0), (.flagsChanged, 63, [], 0.1), (.flagsChanged, 63, fn, 0.25), (.flagsChanged, 63, [], 0.35),
                    (.keyDown, 0, [], 3), (.flagsChanged, 63, fn, 9), (.flagsChanged, 63, [], 9.1)]) == [.begin, .cancel, .begin, .finish], "doble toque: manos libres hasta el siguiente")
    k = TalkKey(.fn)
    check(play(&k, [(.keyDown, 123, fn, 0), (.keyDown, 96, fn, 1)]) == [], "las flechas llevan el flag fn, pero no son la tecla fn")
    k = TalkKey(.fn); k.latch()
    check(play(&k, [(.flagsChanged, 63, fn, 5), (.flagsChanged, 63, [], 5.1)]) == [.finish], "empezado desde la isla: un toque lo termina")
    let rcmd: CGEventFlags = [.maskCommand, CGEventFlags(rawValue: 0x10)], lcmd: CGEventFlags = [.maskCommand, CGEventFlags(rawValue: 0x8)]
    k = TalkKey(.rightCommand)
    check(play(&k, [(.flagsChanged, 55, lcmd, 0), (.flagsChanged, 55, [], 1)]) == [], "⌘ izquierda no dicta")
    check(play(&k, [(.flagsChanged, 54, rcmd, 2), (.flagsChanged, 54, [], 3)]) == [.begin, .finish], "⌘ derecha sí")
    check(play(&k, [(.flagsChanged, 54, rcmd, 5), (.keyDown, 8, rcmd, 5.1), (.flagsChanged, 54, [], 6)]) == [.begin, .cancel], "⌘ derecha + C es copiar")
}

func orderKeyTests() {
    let fn = CGEventFlags.maskSecondaryFn, opt: CGEventFlags = [.maskAlternate, CGEventFlags(rawValue: 0x40)]
    var c = DictationConfig(); c.orderKey = .rightOption
    func run(_ steps: [(CGEventType, Int64, CGEventFlags, Double)]) -> String {
        var k = TalkKeys(c)
        return steps.flatMap { k.handle($0.0, code: $0.1, flags: $0.2, at: $0.3) }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }
    check(run([(.flagsChanged, 61, opt, 0), (.flagsChanged, 61, [], 2)]) == "order begin, order finish", "⌥ derecha es para órdenes")
    check(run([(.flagsChanged, 63, fn, 0), (.leftMouseDown, 0, fn, 1), (.flagsChanged, 63, [], 2)]) == "type begin, type finish", "fn sigue escribiendo, aunque se haga clic")
    check(run([(.flagsChanged, 61, opt, 0), (.keyDown, 19, opt, 0.1), (.flagsChanged, 61, [], 1)]) == "order begin, order cancel", "⌥+2 es un símbolo, no una orden")
    check(run([(.flagsChanged, 61, opt, 0), (.leftMouseDown, 0, opt, 0.5), (.flagsChanged, 61, [], 1)]) == "order begin, order cancel", "⌥+clic no es una orden")
    check(run([(.flagsChanged, 61, opt, 0), (.flagsChanged, 63, opt.union(fn), 0.5), (.flagsChanged, 63, opt, 0.9), (.flagsChanged, 61, [], 2)]) == "order begin, order finish", "fn durante una orden no la corta")
    c.key = .rightOption
    check(TalkKeys(c).order == nil, "una tecla no puede servir para las dos cosas")
    let k = DictationStore.orderKey
    check(k(nil, .fn) == .rightOption && k(nil, .rightOption) == .rightCommand && k("off", .fn) == nil && k("fn", .fn) == .rightOption && k("rightCommand", .fn) == .rightCommand, "qué tecla queda para órdenes")
    // on the wire: an order is not a state, nor the other way round
    let order = try! JSONEncoder().encode(DictationOrder(heard: "hola")), state = try! JSONEncoder().encode(DictationState())
    check((try? JSONDecoder().decode(DictationState.self, from: order)) == nil && (try? JSONDecoder().decode(DictationOrder.self, from: state)) == nil, "órdenes y estado no se confunden")
}

func tailTests() {
    /// Levels ten times a second; the key is released at `at`. When does it stop?
    func stops(_ levels: [Float], releasedAt at: Double, quiet: Double = 0.9) -> Double {
        var t = SpeechTail()
        for i in 0..<200 {
            let now = Double(i) / 10
            t.hear(i < levels.count ? levels[i] : levels.last!, at: now)
            if now >= at, t.isOver(released: at, now: now, quiet: quiet) { return now }
        }
        return 99
    }
    let talk: [Float] = [0.5, 0.7, 0.4, 0.1, 0.6, 0.65, 0.3, 0.55, 0.7, 0.2]
    func say(_ seconds: Int, room: Float) -> [Float] { (0..<seconds).flatMap { _ in talk.map { max($0, room) } } + [room] }
    let cut = stops(say(3, room: 0.02), releasedAt: 2)
    check(cut >= 3.4 && cut <= 4.1, "soltar un segundo antes de acabar no corta: \(cut)")
    check(stops(say(2, room: 0.02), releasedAt: 4) <= 4.3, "si ya había silencio, no espera")
    let noisy = stops(say(3, room: 0.25), releasedAt: 2)
    check(noisy >= 3.4 && noisy <= 4.6, "con ruido de fondo también: \(noisy)")
    check(stops(say(12, room: 0.02), releasedAt: 2) <= 5.1, "nunca más de tres segundos")
    // started with a button: it ends when the voice does, and not before there is one
    var hands = SpeechTail(), end = -1.0
    for (i, l) in ([Float](repeating: 0.02, count: 30) + say(2, room: 0.02) + [Float](repeating: 0.02, count: 40)).enumerated() {
        let now = 1000 + Double(i) / 10
        hands.hear(l, at: now)
        if end < 0, hands.isDone(now: now, quiet: 1.6) { end = now - 1000 }
    }
    check(end >= 6.3 && end <= 7, "sin tecla: para tras el silencio y espera a que se empiece: \(end)")
}

@MainActor func sessionProposalTests() {
    let now = Date(), ms = now.timeIntervalSince1970 * 1000
    func s(_ pid: Int, _ project: String, _ status: String) -> LiveSession {
        LiveSession(pid: pid, sessionId: "s\(pid)", cwd: "/x/" + project, status: status, waitingFor: nil, statusUpdatedAt: ms - 7_200_000, entrypoint: nil, startedAt: ms - 96_300_000)
    }
    let open = [s(11, "netadmin", "idle"), s(12, "web", "busy")]
    let one = SessionProposal(["action": "close", "pids": [11]], open: open)
    check(one?.question(now: now) == "¿Cierro **netadmin** (abierta hace 1 día, sin uso desde hace 2 h 0 min)? La conversación queda guardada." && one?.button == "Cerrar netadmin", "dice cuál es: \(one?.question(now: now) ?? "nil")")
    check(SessionProposal(["action": "close", "pids": [12]], open: open)?.question(now: now).contains("se interrumpirá") == true, "avisa si está trabajando")
    check(SessionProposal(["action": "close", "pids": [11, 12]], open: open)?.button == "Cerrar las 2", "varias a la vez")
    for bad: [String: Any] in [["action": "close", "pids": [99]], ["action": "close", "pids": [11, 99]], ["action": "go", "pids": [11, 12]], ["action": "kill", "pids": [11]], ["pids": [11]], ["action": "close", "pids": [Int]()]] {
        check(SessionProposal(bad, open: open) == nil, "no vale: \(bad)")
    }
    let many = SessionProposal(.close, (1...12).map { s($0, "proyecto-\($0)", $0 == 12 ? "busy" : "idle") })
    check(many.question(now: now).hasPrefix("¿Cierro estas 12 sesiones? **1 está trabajando y se interrumpirá.**"), "con muchas, el aviso va primero")
    let snap = try! JSONDecoder().decode(Session.self, from: Data(#"{"pid":5,"session":"c","account":"codex","project":"web","status":"inactiva","age_s":7200,"idle_s":600,"mem_mb":1,"cpu":0,"children":0,"children_mem_mb":0,"children_cpu":0,"tokens":0,"usd":0,"context_tokens":0,"provider":"codex"}"#.utf8))
    let codex = SessionProposal(.close, [IslandController.codexSession(snap, now: now)])
    check(codex.question(now: now) == "¿Cierro **web** (Codex, abierta hace 2 h 0 min, sin uso desde hace 10 min)? La conversación queda guardada.", "de Codex también dice cuál es: \(codex.question(now: now))")
    check(IslandReply.count(open) == "**2 sesiones abiertas**: 1 trabajando (web), 1 sin actividad.", "las cuenta")
    // "Seguir en Macman" never loses what was in the chat
    let voice = ChatStore(root: "/"), app = ChatStore(root: "/")
    voice.messages = [ChatMessage(role: .user, text: "voz 1")]; app.messages = [ChatMessage(role: .user, text: "lo de antes")]
    app.adopt(voice)
    check(app.messages.map(\.text) == ["voz 1"] && app.previous?.messages.first?.text == "lo de antes", "guarda la conversación que había")
    app.messages.append(ChatMessage(role: .user, text: "seguí escribiendo")); voice.messages.append(ChatMessage(role: .user, text: "voz 2"))
    app.adopt(voice)
    check(app.messages.map(\.text) == ["voz 1", "seguí escribiendo", "voz 2"], "la misma conversación: solo añade lo nuevo")
    app.restorePrevious()
    check(app.messages.map(\.text) == ["lo de antes"] && app.previous == nil, "y se puede volver")
    check(TextInserter.events(Array("a".utf16)).allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == TextInserter.mark }, "lo que escribimos nosotros va marcado")
    let r = VoiceAssistant.recap([(now.addingTimeInterval(-3000), "viejo", "x"), (now.addingTimeInterval(-30), "cuánta memoria queda", "Hay 20 GB")], now: now)
    check(r.contains("«cuánta memoria queda» → Hay 20 GB") && !r.contains("viejo"), "recuerda lo reciente")
}

func orderTests() {
    func s(_ id: String, _ project: String) -> LiveSession { LiveSession(pid: 1, sessionId: id, cwd: "/x/" + project, status: "idle", waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil) }
    let open = [s("a", "netadmin"), s("b", "orders-backend"), s("c", "mac-care"), s("d", "dovely")]
    let cases: [(String, VoiceOrder)] = [
        ("Pon el modo reunión.", .profile(.meeting)), ("Oye Macman, activa el perfil de batería, por favor", .profile(.battery)), ("modo programar", .profile(.coding)),
        ("Quiero que pongas el modo normal", .profile(.normal)), ("Sal del modo reunión", .profile(.normal)), ("Estoy en una reunión", .profile(.meeting)),
        ("Mantén el Mac despierto una hora", .awake(3600)), ("Mantén el Mac despierto 2 horas y media", .awake(9000)), ("mantenlo despierto media hora", .awake(1800)),
        ("Que no se duerma la compu en 45 minutos", .awake(2700)), ("No dejes que se apague la pantalla", .awake(3600)), ("No te duermas hasta que yo te diga", .awake(nil)),
        ("Quiero que no se duerma el Mac durante tres horas", .awake(10800)), ("despierto hora y media", .awake(5400)), ("Mantén despierto el Mac cuarenta y cinco minutos", .awake(2700)),
        ("Ya puede dormirse", .awakeOff), ("Quita el modo despierto", .awakeOff),
        ("Llévame a netadmin", .session("a")), ("Llévame a net admin.", .session("a")), ("Ve a la sesión de orders backend", .session("b")), ("abre mac care", .session("c")),
        ("Llévame a yet admin", .session("a")), ("Vamos a Dóveli", .session("d")), ("Dovely", .session("d")), ("Llévame a la sesión que me espera", .waitingSession),
        ("Abre los puertos", .ports), ("Muéstrame la memoria", .page(.memory)), ("Abre los ajustes", .section(.settings)), ("ver las sesiones", .page(.sessions)),
        ("Escanea mi Mac", .scan), ("Haz un escaneo", .scan), ("Haz un escaneo completo del equipo", .scan), ("Analiza el Mac", .scan), ("Revisa mi computador", .scan),
        ("¿Qué debería mejorar en mi equipo?", .scan), ("Revisa el pull request", .ask), ("Analiza por qué va lento", .ask), ("¿Qué debería mejorar en el código?", .ask),
        ("Libera espacio", .clean), ("Limpia el disco", .clean), ("Borra la caché", .clean), ("Cierra las sesiones dormidas", .closeIdle),
        ("Apaga el Mac", .power(.shutDown)), ("Apaga la computadora", .power(.shutDown)), ("Reinicia el Mac ahora", .power(.restart)), ("Pon el Mac en reposo", .power(.sleep)),
        ("Cierra Slack", .quit("Slack")), ("Cierra la app Google Chrome", .quit("Google Chrome")),
        ("¿Cuánta memoria queda?", .status(.memory)), ("Cuánto espacio libre tengo en el disco", .status(.disk)), ("¿Cómo está el Mac?", .status(.all)), ("¿Cómo va la batería?", .status(.battery)),
        ("¿Qué puedes hacer?", .help), ("Cancela", .nothing), ("", .nothing), ("Por favor", .nothing),
        ("Deja de mantener despierto el Mac", .awakeOff), ("Ya no lo mantengas despierto", .awakeOff), ("Mantenlo activo una hora", .awake(3600)),
        ("Mantén el Mac despierto treinta y cinco minutos", .awake(2100)), ("Mantén el Mac despierto once horas", .awake(39600)), ("Mantén el Mac despierto veinticinco minutos", .awake(1500)),
        ("Mantén el Mac despierto 1.5 horas", .awake(5400)), ("Mantén el Mac despierto ciento veinte minutos", .awake(7200)), ("Mantén el Mac despierto una hora y cuarto", .awake(4500)),
        ("Mantén el Mac despierto tres cuartos de hora", .awake(2700)), ("Mantén el Mac despierto un par de horas", .awake(7200)), ("Mantén el Mac despierto 1 hora 30 minutos", .awake(5400)),
        ("Mantén el Mac despierto unas horas", .awakeHowLong), ("Mantén el Mac despierto hasta mañana", .awakeHowLong), ("Mantén el Mac despierto hasta que termine netadmin", .awakeHowLong),
        // it is 15:10
        ("Mantén el Mac despierto hasta las cinco", .awake(6600)), ("Mantén el Mac despierto hasta las 5:30", .awake(8400)), ("Mantén el Mac despierto hasta las seis menos cuarto", .awake(9300)),
        ("Mantén el Mac despierto hasta las tres de la tarde", .awake(85800)), ("Mantén el Mac despierto hasta las ocho de la mañana", .awake(60600)), ("Que no se duerma hasta medianoche", .awake(31800)),
        ("Mantén el Mac despierto hasta las 12 de la noche", .awake(31800)), ("Mantén el Mac despierto hasta las nueve y veinticinco de la noche", .awake(22500)),
        ("Quita el modo oscuro", .ask), ("Desactiva el modo avión", .ask), ("Quita el modo batería", .profile(.normal)), ("Sal del modo", .profile(.normal)),
        ("Libera memoria", .page(.memory)), ("Limpia la RAM", .page(.memory)), ("Cuánta RAM estoy usando", .status(.memory)),
        ("¿Cuántas sesiones de Claude tengo activas?", .status(.sessions)), ("Cuántas sesiones hay abiertas", .status(.sessions)), ("¿Cuántas sesiones de Codex tengo?", .ask), ("¿Cuántas sesiones usé ayer?", .ask),
        ("Cierra Brave", .quit("Brave Browser")), ("Cierra goo", .ask), ("Sí", .yes), ("No", .nothing), ("Hazlo", .yes), ("Deshazlo", .undo), ("Gracias", .nothing),
        // questions, and things that only sound like an order
        ("¿Por qué va lento el Mac?", .ask), ("¿Por qué no se apaga el Mac?", .ask), ("¿Cuánta memoria usa Docker?", .ask), ("¿Qué pasa si apago el Mac?", .ask),
        ("Apaga el servidor del puerto 3000", .ask), ("Apaga la música", .ask), ("Reinicia Docker", .ask), ("Borra el proyecto netadmin", .ask), ("Cierra la sesión de netadmin", .closeSession("a")), ("cierra dovely", .closeSession("d")), ("Cierra la más antigua", .ask), ("Cierra la sesión más antigua", .ask), ("Cierra esa", .ask), ("Ciérrala", .ask), ("Cierra", .ask), ("Cierra Macman", .ask), ("Llévame a esa", .ask),
        ("Cierra todo", .ask), ("Pon la batería a la izquierda", .ask), ("Usa gatos en vez de caras", .ask), ("Limpia el proyecto de Dovely", .ask), ("¿Cuánto me queda de Claude?", .ask),
        ("Llévame a un proyecto que no existe", .ask), ("No apagues el Mac", .ask), ("Cuando termine netadmin apaga el Mac", .ask),
    ]
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 15, minute: 10))!
    for (said, want) in cases {
        let got = VoiceOrder.parse(said, sessions: open, apps: ["Macman", "Slack", "Google Chrome", "Warp", "Brave Browser"], now: now)
        check(got == want, "«\(said)» → \(got), no \(want)")
    }
}

/// Where a session is, when it is not in Warp.
func placeTests() {
    let fm = FileManager.default, base = NSTemporaryDirectory() + "mc-ws-\(getpid())"
    defer { try? fm.removeItem(atPath: base) }
    func ws(_ id: String, _ folder: String, _ age: Double) {
        try! fm.createDirectory(atPath: base + "/" + id, withIntermediateDirectories: true)
        try! Data("{\"folder\": \"file://\(folder)\"}".utf8).write(to: URL(fileURLWithPath: base + "/" + id + "/workspace.json"))
        fm.createFile(atPath: base + "/" + id + "/state.vscdb", contents: Data(), attributes: [.modificationDate: Date().addingTimeInterval(-age)])
    }
    ws("a", "/x/mi%20app", 10); ws("b", "/x", 10); ws("c", "/x/mi%20app/web", 9999); ws("d", "/y", 10)
    let since = Date().addingTimeInterval(-60)
    func at(_ d: String) -> String? { SessionPlace.window(for: d, storage: base, since: since) }
    check(at("/x/mi app/web/src") == "/x/mi app", "la ventana abierta más cercana, no una de otro día: \(at("/x/mi app/web/src") ?? "-")")
    check(at("/x/otra") == "/x" && at("/xy") == nil && at("/z") == nil, "si ninguna la contiene, no abre otra")
    var s = LiveSession(pid: Int(getpid()), sessionId: "9361edfc-b4fe-4e08-9c6b-e2b0328d8e26", cwd: "/x", status: "idle", waitingFor: nil, statusUpdatedAt: nil, entrypoint: "claude-vscode", name: "Un título")
    check(SessionPlace.conversation(s, CodeEditor.all[2])?.absoluteString == "cursor://anthropic.claude-code/open?session=9361edfc-b4fe-4e08-9c6b-e2b0328d8e26" && s.cannotBeTold != nil, "la conversación del panel")
    s = LiveSession(pid: 1, sessionId: "x&prompt=borra", cwd: "/x", status: nil, waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil)
    check(SessionPlace.conversation(s, CodeEditor.all[0]) == nil && !s.isPanel, "solo un identificador")
    check(parentPid(getpid()) == getppid() && parentPid(1) == 0 && parentPid(99999999) == nil, "también de procesos de otro usuario")
}

/// Tasks for a session: who, and the words as they were said.
func taskTests() {
    func s(_ id: String, _ project: String, _ title: String? = nil) -> LiveSession {
        var x = LiveSession(pid: 1, sessionId: id, cwd: "/x/" + project, status: "idle", waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil); x.name = title; return x
    }
    let open = [s("a", "netadmin"), s("b", "orders-backend"), s("b2", "orders-backend", "Cambios en dashboards"), s("c", "mac-care"), s("d", "dovely")]
    let code = ["/x/netadmin", "/x/panel-ventas2", "/x/app", "/x/acme-product-bot"].map { CodeProject(path: $0) }
    let cases: [(String, VoiceOrder?)] = [
        ("Dile a Dovely que corra las pruebas.", .tell(["d"], "Corra las pruebas.")), ("Oye Macman, dile a la sesión de dovely que no toque el botón de «Atrás».", .tell(["d"], "No toque el botón de «Atrás».")),
        ("Pídele a yet admin que revise los últimos errores", .tell(["a"], "Revise los últimos errores")), ("dile al proyecto mac care que siga", .tell(["c"], "Siga")),
        ("Dile a orders backend: sube los cambios", .tell(["b", "b2"], "Sube los cambios")), ("Dile a cambios en dashboards que termine", .tell(["b2"], "Termine")),
        ("Pregúntale a dovely qué falta", .tell(["d"], "Qué falta")), ("Dile que use la rama nueva", .tell([], "Use la rama nueva")), ("Dile a Claude que haga commit", .tell([], "Haga commit")),
        ("Dile a dovely /clear", .tell(["d"], "Clear")), ("Dile a panel ventas 2 que actualice dependencias", .start("/x/panel-ventas2", "Actualice dependencias")),
        ("Dile a Juan que llego tarde", .noSuchPlace("juan")),
        ("Abre Claude en netadmin y que revise los errores de ayer", .start("/x/netadmin", "Revise los errores de ayer")), ("Abre una nueva sesión en la app", .start("/x/app", "")),
        ("Abre una sesión de Claude en acme product bot para revisar el README", .start("/x/acme-product-bot", "Revisar el README")), ("Nueva sesión en dovely, arregla el login", .start("/x/dovely", "Arregla el login")),
        ("Abre una sesión nueva", .start(nil, "")), ("Abre Claude en el proyecto fantasma", .noSuchPlace("fantasma")),
        // not for a session
        ("Abre la sesión de dovely", nil), ("Abre Claude", nil), ("Dile al Mac que no se duerma", nil), ("Pregúntale a Claude por qué va lento", nil), ("Mándale un correo a Juan", nil),
        ("Dime cuánta memoria queda", nil), ("Llévame a dovely", nil), ("Escanea mi Mac", nil), ("Dile a dovely", nil), ("Abre los puertos", nil), ("Escribe a mano", nil)]
    for (said, want) in cases {
        let got = SpokenTask.parse(said, sessions: open, projects: code)
        check(got == want, "«\(said)» → \(String(describing: got)), no \(String(describing: want))")
    }
    var w = s("w", "x", "Un título"); w.status = "waiting"; w.waitingFor = "permission prompt"
    check(w.cannotBeTold?.contains("aprobar") == true && s("t", "x", "Un título").cannotBeTold == nil && s("n", "x").cannotBeTold != nil, "no se escribe donde podría aprobar algo ni sin poder comprobar la pestaña")
    check(TextInserter.isTab("✳ Página de inicio y opciones", "Página de inicio y opciones") && TextInserter.isTab("◐ Página de inicio y…", "Página de inicio y opciones"), "la pestaña es la suya")
    check(!TextInserter.isTab("✳ Página de inicio", "Página de inicio y opciones") && !TextInserter.isTab("~/Dev/x", "Página de inicio") && !TextInserter.isTab("", "x") && !TextInserter.isTab("zsh", ""), "y otra no")
    // the task never reaches the shell as code
    let cmd = SessionLauncher.command(account: "work", task: true)
    check(cmd == "CLAUDE_CONFIG_DIR=\"$HOME/.claude-work\" claude -- \"$(cat \"$HOME/Library/Application Support/mac-care/task.txt\")\"", "la tarea va en un archivo: \(cmd)")
    check(SessionLauncher.command(account: "a; rm x", task: false) == "claude" && SessionLauncher.command(account: "personal", task: false) == "CLAUDE_CONFIG_DIR=\"$HOME/.claude\" claude", "la cuenta, solo si es un nombre")
    check(SessionLauncher.warpTab(folder: "/x/a\"b\\c\n", command: "claude").contains("directory = \"/x/a\\\"b\\\\c\\u000A\""), "la carpeta no se sale de sus comillas")
    let home = NSTemporaryDirectory() + "mc-acc-\(getpid())", fm = FileManager.default
    defer { try? fm.removeItem(atPath: home) }
    for (d, age) in [(".claude", 100.0), (".claude-work", 10)] {
        let f = home + "/" + d + "/projects/-x-my-app"
        try! fm.createDirectory(atPath: f, withIntermediateDirectories: true)
        fm.createFile(atPath: f + "/1.jsonl", contents: Data(), attributes: [.modificationDate: Date().addingTimeInterval(-age)])
    }
    check(SessionLauncher.account(for: "/x/my.app", home: home) == "work" && SessionLauncher.account(for: "/x/otra", home: home) == nil, "la última cuenta usada en esa carpeta")
    let wire = try! JSONEncoder().encode(DictationDelivery(text: "a", app: 1, title: "t", submit: true)), back = try! JSONEncoder().encode(DictationDelivered(delivered: true))
    check((try? JSONDecoder().decode([String: DictationCommand].self, from: wire)) == nil && (try? JSONDecoder().decode(DictationOrder.self, from: back)) == nil && (try? JSONDecoder().decode(DictationState.self, from: back)) == nil, "cada mensaje es lo que es")
}

/// Orders, as they reach the user: the voice alone never turns anything off.
@MainActor func replyTests() {
    let c = IslandController.shared, m = c.model
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    UserDefaults.standard.register(defaults: ["aiMode": "off"])     // no test may start the assistant
    defer { UserDefaults.standard.register(defaults: ["aiMode": "auto"]) }
    c.order("apaga el Mac")
    check(m.reply?.actions.map(\.title) == ["Apagar", "Cancelar"], "apagar pide un clic")
    check(c.surfaces.filter { $0.mode == .reply }.count == 1, "la respuesta sale en una sola pantalla")
    c.order("sí")
    check(m.reply?.actions.map(\.title) == ["Apagar", "Cancelar"] && m.reply?.text.hasPrefix("Confírmalo") == true, "decir que sí no basta: hay que pulsar")
    m.reply?.actions.last?.run(); spin(0.6)
    check(m.reply == nil && c.surfaces.allSatisfy { $0.mode == .compact }, "cancelar la quita y no hace nada")
    c.order("dile a fantasma que borre todo")
    check(m.reply?.actions.isEmpty == true && m.reply?.text.contains("fantasma") == true, "sin destino no se ofrece nada")
    m.sessions = [LiveSession(pid: 1, sessionId: "z", cwd: "/x/dovely", status: "idle", waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil, name: "Página de inicio")]
    c.order("dile a dovely que corra las pruebas")
    check(m.reply?.actions.map(\.title) == ["Enviar", "Solo escribirlo", "Cancelar"] && m.reply?.text.contains("«Corra las pruebas»") == true, "enseña el texto y espera al botón: \(m.reply?.text ?? "")")
    c.order("sí")
    check(m.reply?.actions.first?.title == "Enviar" && m.reply?.text.hasPrefix("Confírmalo") == true, "«sí» no lo envía")
    m.sessions = []
    c.order("abre Claude en fantasma")
    check(m.reply?.actions.isEmpty == true, "un proyecto que no existe no se abre")
    c.order("cierra Finder")
    check(m.reply?.actions.isEmpty != false, "Finder no se ofrece para cerrar")
    c.order("")
    check(m.reply?.text.hasPrefix("No te oí") == true, "si no oye nada, lo dice")
    c.order("mantén el Mac despierto media hora")
    check(m.awakeUntil != nil && m.reply?.actions.first?.title == "Quitar", "despierto, y se puede quitar")
    c.show(IslandPeek(icon: "bell", color: .blue, title: "aviso", detail: "", button: "Ir") {}, seconds: 0.5); spin(1.2)
    check(m.peek != nil, "un aviso espera a que se quite la respuesta")
    c.dismissPeek()
    c.order("deshazlo")
    check(m.awakeUntil == nil && m.reply?.text == "Deshecho.", "deshacer con la voz")
    c.order("mantén el Mac despierto unas horas")
    check(m.awakeUntil == nil && m.reply?.actions.count == KeepAwake.choices.count, "si no entiende cuánto, pregunta")
    c.dismissReply()
    c.order("cuántas sesiones tengo")
    check(m.reply?.text.contains("sesi") == true && m.reply?.thinking == false, "cuenta las sesiones al momento")
    c.order("abre la memoria"); spin(0.6)
    check(m.page == .memory && c.surfaces.filter { $0.mode == .expanded }.count == 1, "abre la página en la isla")
    c.close(); spin(0.6)
    let short = IslandReply(heard: "a", text: "Hecho."), long = IslandReply(heard: "a", text: String(repeating: "palabra ", count: 60))
    check(short.height(width: 480) < long.height(width: 480) && IslandReply(heard: "a", text: String(repeating: "palabra ", count: 900)).height(width: 480) < 200, "crece con el texto, hasta un límite")
}

func textTests() {
    check(TextInserter.sanitize("hola\nmundo\u{1B}[A\r\n fin ") == "hola mundo [A fin", "sin Intro ni Escape")
    let t = "añade 👩‍💻 y ñandú, después haz el commit de todo"
    let pieces = TextInserter.chunks(t)
    check(pieces.allSatisfy { $0.count <= 20 } && String(decoding: pieces.flatMap { $0 }, as: UTF16.self) == t, "trozos sin partir emojis")
    check(pieces.allSatisfy { !String(decoding: $0, as: UTF16.self).contains("\u{FFFD}") }, "ningún trozo inválido")
    let r = DictationStore.defaultReplacements
    check(Replacements.apply(r, to: "Abre Cloud Code y revisa soup base") == "Abre Claude Code y revisa Supabase", "correcciones")
    check(Replacements.apply(r, to: "el servidor de Next. J S. Después el deployment de Bercelli y su base") == "el servidor de Next.js. Después el deployment de Vercel y su base", "lo que oye el modelo en español")
    check(Replacements.apply(["pul": "pull"], to: "pulsa pul") == "pulsa pull", "solo palabras completas")
    check(Replacements.apply(["precio": "$1"], to: "el precio") == "el $1", "el reemplazo es literal")
}

// MARK: sessions, trend, preferences

func session(_ id: String, _ status: String, at: Double) -> LiveSession {
    let j: [String: Any] = ["pid": 1, "sessionId": id, "cwd": "/x/mac-care", "status": status, "statusUpdatedAt": at * 1000, "entrypoint": "cli"]
    return try! JSONDecoder().decode(LiveSession.self, from: JSONSerialization.data(withJSONObject: j))
}
func sessionTests() {
    var t = SessionTransitions()
    let busy = [session("a", "busy", at: 100)]
    check(t.events(from: [], to: busy, now: 100).isEmpty, "una sesión nueva no avisa")
    let done = [session("a", "idle", at: 190)]
    check(t.events(from: busy, to: done, now: 190) == [.finished(done[0], busySeconds: 90)], "terminó tras 90 s")
    let again = [session("a", "busy", at: 200)], short = [session("a", "idle", at: 210)]
    _ = t.events(from: done, to: again, now: 200)
    check(t.events(from: again, to: short, now: 210).isEmpty, "10 s de trabajo no es una tarea")
    let ask = [session("a", "waiting", at: 300)]
    check(t.events(from: short, to: ask, now: 300) == [.needsInput(ask[0])], "espera respuesta")
    check(t.events(from: ask, to: ask, now: 301).isEmpty, "sin repetir")
    let bare = try? JSONDecoder().decode(LiveSession.self, from: Data(#"{"pid":1,"sessionId":"s","cwd":"/x"}"#.utf8))
    check(bare != nil && bare?.isWaiting == false, "registro sin estado: no se inventa")
}
func trendTests() {
    var d = DiskTrend()
    var last: Int? = nil
    for i in 0...24 { last = d.add(free: 8 - Double(i) * 0.1, at: Double(i) * 5) }     // 1.2 GiB/min, like the 28-Dec freeze
    check(last == 5, "a 1,2 GiB por minuto quedan ~5 min, dio \(String(describing: last))")
    d = DiskTrend()
    for i in 0...60 { last = d.add(free: 20 + (i % 2 == 0 ? 0.3 : 0), at: Double(i) * 5) }
    check(last == nil, "el vaivén normal no alarma")
}
func prefsTests() {
    let name = "mac-care-tests", d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    var p = IslandPrefs.load(d)
    check(p == IslandPrefs(), "valores por defecto")
    p.enabled = true; p.widgets = [.disk, .battery]; p.tools = []; p.left = []; p.right = [.cpu, .disk, .battery]; p.style = .faceOnly
    p.save(d)
    check(IslandPrefs.load(d) == p, "se guarda y se lee igual, también la lista vacía")
    d.removePersistentDomain(forName: name)
    check(MainActor.assumeIsolated { IslandController.quiet("22-8", hour: 23) && IslandController.quiet("22-8", hour: 3) && !IslandController.quiet("22-8", hour: 12) && !IslandController.quiet("", hour: 3) }, "horas de silencio")
    check(fmtDisk(460.43) == "494 GB", "disco como en Finder: \(fmtDisk(460.43))")
    check(DictationStore.isOn(d), "el dictado viene activado")
    MainActor.assumeIsolated { DictationStore.keepLanguage(d) }
    check(d.string(forKey: "dictationLocale") == nil, "quien empieza ahora dicta en el idioma de la app")
    d.set(true, forKey: "dictationSetupShown"); MainActor.assumeIsolated { DictationStore.keepLanguage(d) }
    check(d.string(forKey: "dictationLocale") == nil, "y solo se mira una vez")
    d.removeObject(forKey: "dictationLanguageKept"); MainActor.assumeIsolated { DictationStore.keepLanguage(d) }
    check(d.string(forKey: "dictationLocale") == "es-MX", "quien ya dictaba en español sigue igual")
    d.set(false, forKey: "dictationEnabled")
    check(!DictationStore.isOn(d), "si el usuario lo apaga, sigue apagado")
    d.removePersistentDomain(forName: name)
    let now = Date().timeIntervalSince1970
    let l = Limits(checked: now, accounts: [
        "a": try! JSONDecoder().decode(AccountLimit.self, from: Data(#"{"windows":{"five_hour":{"used_pct":96,"resets_at":\#(now - 60)},"seven_day":{"used_pct":20,"resets_at":\#(now + 9e4)}}}"#.utf8)),
        "b": try! JSONDecoder().decode(AccountLimit.self, from: Data(#"{"windows":{"five_hour":{"used_pct":5},"seven_day":{"used_pct":70}}}"#.utf8))])
    check(l.best?.key == "a" && l.best?.used == 20, "una ventana ya reiniciada no cuenta")
}

func pomodoroTests() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), plan = Pomodoro.plans[0]
    func at(_ min: Double) -> Date { t0.addingTimeInterval(min * 60) }
    var p = Pomodoro(plan, now: t0)
    check(p.minutes(t0) == 25 && p.clock(t0) == "25:00" && p.minutes(at(24.5)) == 1 && p.clock(at(24.5)) == "0:30" && p.minutes(at(30)) == 0, "lo que queda")
    p.pause(at(10))
    check(p.paused && !p.ready && p.minutes(at(60)) == 15 && !p.forgotten(at(60)) && p.forgotten(at(140)), "en pausa no corre, y si se olvida se quita")
    p.resume(at(60))
    check(p.end == at(75), "sigue donde iba")
    p.finish(at(75))
    check(p.phase == .rest && !p.paused && p.minutes(at(75)) == 5, "el descanso empieza solo")
    p.finish(at(80))
    check(p.phase == .focus && p.round == 2 && p.ready, "el siguiente espera un clic")
    p.next(running: true, at(80)); p.next(running: true, at(80)); p.next(running: true, at(80)); p.next(running: true, at(80))
    check(p.round == 4 && p.phase == .focus && !p.paused, "saltar pasa a lo siguiente")
    p.finish(at(105))
    check(p.phase == .longRest && p.minutes(at(105)) == 15, "tras el cuarto, el descanso largo")
    var late = Pomodoro(plan, now: t0)
    late.finish(at(90))
    check(late.phase == .rest && late.paused, "si el Mac dormía al acabar, el descanso espera")
}

@MainActor func sizeTests() {
    let m = IslandModel(), now = Date().timeIntervalSince1970
    func height(_ p: IslandPage) -> CGFloat { m.page = p; return IslandMetrics.size(.expanded, m, notch: .zero, bar: 30).height }
    for n in 0...4 {
        m.sessions = (0..<n).map { session("\($0)", "busy", at: now) }
        check([IslandPage.power, .scan, .awake, .pomodoro, .profiles, .sessions, .memory, .cpu, .disk].allSatisfy { height($0) >= height(.main) }, "ninguna página es más baja que la principal (\(n) sesiones)")
    }
    m.sessions = [session("1", "busy", at: now)]
    let flat = IslandMetrics.closedWidth(m, notch: 0), notched = IslandMetrics.closedWidth(m, notch: 185)
    check(flat == 44 + 3 * 50 + 3 * IslandMetrics.between + 2 * IslandMetrics.edge, "sin notch mide lo que muestra: \(flat)")
    check(notched == 185 + 2 * (50 + 50 + 2 * IslandMetrics.between + IslandMetrics.edge), "con notch, los dos lados iguales: \(notched)")
    let quiet = height(.main)
    m.media = MediaTrack(title: "a", artist: "b")
    check(IslandMetrics.closedWidth(m, notch: 0) == flat + 60 && IslandMetrics.closedWidth(m, notch: 185) == notched + 60, "lo que suena ocupa un sitio a cada lado")
    check(height(.main) == quiet + IslandMetrics.media + IslandMetrics.gap && [IslandPage.power, .scan, .disk].allSatisfy { height($0) >= height(.main) }, "y una tarjeta al abrirla")
    m.media = nil
    m.pomodoro = Pomodoro(Pomodoro.plans[0])
    check(IslandMetrics.closedWidth(m, notch: 0) == flat + IslandMetrics.pomodoroCell + IslandMetrics.between, "el pomodoro ocupa su sitio")
    m.prefs.tools = []
    check(m.tools == [.pomodoro], "y siempre hay un botón para quitarlo")
    m.pomodoro = nil; m.prefs.tools = IslandTool.defaults
    m.prefs.left = []; m.prefs.right = []
    check(IslandMetrics.closedWidth(m, notch: 185) == 185, "sin medidores solo queda el notch")
    let g = IslandGeometry(screen: CGRect(x: 0, y: 0, width: 1000, height: 800), notch: .zero, barHeight: 30)
    let big = CGSize(width: 560, height: 300), small = CGSize(width: 560, height: 200)
    check(IslandMetrics.steady(small, now: big, g, pointer: CGPoint(x: 500, y: 520)) == big, "no encoge si el puntero quedaría fuera")
    check(IslandMetrics.steady(small, now: big, g, pointer: CGPoint(x: 500, y: 700)) == small, "encoge si el puntero sigue dentro")
    check(IslandMetrics.steady(big, now: small, g, pointer: CGPoint(x: 500, y: 700)) == big, "crece siempre")
}

func summaryTests() {
    func s(_ m: Level, _ d: Level, _ c: Bool = false) -> IslandSummary { IslandSummary(mem: m, disk: d, cpuBusy: c) }
    check(s(.ok, .ok).text == "Todo bien" && s(.ok, .ok).page == nil, "sin problemas no hay botón")
    check(s(.busy, .danger).page == .disk && s(.danger, .busy).page == .memory && s(.busy, .busy).page == .memory, "manda lo crítico; si no, lo que cambia antes que el disco")
    check(s(.busy, .ok, true).page == .memory && s(.ok, .busy, true).page == .cpu && s(.ok, .busy).page == .disk, "el disco bajo pero estable, lo último")
    func w(_ m: Level, _ d: Level) -> IslandSummary { IslandSummary(mem: m, disk: d, cpuBusy: true, waiting: 2, busy: 1) }
    check(w(.busy, .busy).text == "2 sesiones te esperan" && w(.busy, .busy).waits && !w(.ok, .danger).waits && !w(.danger, .ok).waits, "quien te espera va antes que todo lo que no es crítico")
    check(IslandSummary(mem: .ok, disk: .ok, cpuBusy: false, busy: 3).text == "Todo bien · 3 trabajando", "sin problemas dice cuántas trabajan")
    let now = Date()
    check(awakeText(now.addingTimeInterval(2520), now: now) == "42 min" && awakeText(.distantFuture) == "Despierto", "cuánto queda despierto")
    let plan = try! JSONDecoder().decode(CleanPlan.self, from: Data(#"{"mb":900,"items":3,"categories":[{"key":"caches","label":"a","mb":500,"items":1,"examples":[]},{"key":"deps","label":"b","mb":400,"items":1,"examples":[]}]}"#.utf8))
    check(plan.safeMB == 500, "las dependencias no cuentan como limpieza segura")
    check(!isQuittable(AppUsage(app: "Finder", memory_mb: 1, cpu_pct: 0, processes: 1, bundle: "/System/Library/CoreServices/Finder.app"))
          && !isQuittable(AppUsage(app: "Node / Bun", memory_mb: 1, cpu_pct: 0, processes: 1, bundle: nil)), "no ofrece cerrar Finder ni procesos sueltos")
}

@MainActor func countTests() {
    let m = IslandModel(), now = Date()
    let t = now.timeIntervalSince1970
    m.sessions = (0..<9).map { session("\($0)", "idle", at: t - Double($0) * 100) }
    check(m.count.n == 9 && m.count.kind == .open, "sin actividad: cuántas hay abiertas, no 0")
    check(m.rows.count == 4 && m.more == 5 && m.rows.first?.sessionId == "0", "lista las quietas, la más reciente primero")
    m.done = ["5": now]
    check(m.count.n == 1 && m.count.kind == .done && m.rows.first?.sessionId == "5", "la que terminó va antes que las quietas")
    m.sessions[2] = session("2", "busy", at: t)
    check(m.count.n == 1 && m.count.kind == .busy && m.rows.map(\.sessionId).prefix(2) == ["2", "5"], "manda la que trabaja")
    m.sessions[3] = session("3", "waiting", at: t)
    check(m.count.kind == .waiting && m.rows.first?.sessionId == "3", "y antes, la que espera")
    m.forgetDone(now: now.addingTimeInterval(60)); check(m.done.count == 1, "la marca sigue")
    m.sessions[5] = session("5", "busy", at: t); m.forgetDone(now: now); check(m.done.isEmpty, "al escribirle se quita")
    m.done = ["6": now, "cerrada": now]; m.forgetDone(now: now); check(Array(m.done.keys) == ["6"], "y al cerrarla")
    m.forgetDone(now: now.addingTimeInterval(3600)); check(m.done.isEmpty, "y sola, pasado un rato")
    let s = session("1", "idle", at: t - 301)
    check(sessionText(s, done: true, now: now) == "Terminó hace 5 min" && sessionText(s, done: false, now: now) == "Inactiva · 5 min", "qué dice cada fila")
    var ask = session("1", "waiting", at: t - 301); ask.waitingFor = "input needed"
    check(sessionText(ask, done: false, now: now) == "Te espera · 5 min", "la que espera")
    ask.waitingFor = "permission to use Bash"; check(sessionText(ask, done: true, now: now) == "Pide permiso · 5 min", "y si es un permiso")
    check(waitText("something new") == "Claude no puede seguir sin ti", "un motivo desconocido no sale en inglés")

    // many sessions: the ones left alone for an hour go in one line
    let n = IslandModel()
    n.sessions = [session("a", "busy", at: t)] + (0..<5).map { session("z\($0)", "idle", at: t - 7200 - Double($0)) }
    check(n.rows.map(\.sessionId) == ["a"] && n.moreText == "5 dormidas" && n.more == 5, "las dormidas, juntas")
    n.sessions += (0..<4).map { session("i\($0)", "idle", at: t - 60 - Double($0)) }
    check(n.rows.map(\.sessionId) == ["a", "i0", "i1", "i2"] && n.moreText == "6 sesiones más, 5 dormidas", "y las que no caben: \(n.moreText)")
    n.sessions = (0..<3).map { session("z\($0)", "idle", at: t - 7200) }
    check(n.rows.count == 3 && n.more == 0, "si son pocas, todas")

    // with the pointer on the open island nothing changes places
    n.sessions = [session("a", "busy", at: t), session("b", "idle", at: t - 60), session("c", "idle", at: t - 90)]
    n.freeze()
    n.sessions = [session("a", "idle", at: t), session("b", "idle", at: t - 60), session("c", "waiting", at: t), session("d", "waiting", at: t)]
    check(n.rows.map(\.sessionId) == ["a", "b", "c", "d"], "sigue el orden y la nueva va al final: \(n.rows.map(\.sessionId))")
    n.sessions.remove(at: 1); check(n.rows.map(\.sessionId) == ["a", "c", "d"], "la que se cierra desaparece")
    n.thaw(); check(n.rows.first?.isWaiting == true && n.rows.last?.sessionId == "a", "al salir se ordena otra vez")
    func app(_ a: String, _ c: Int) -> AppUsage { AppUsage(app: a, memory_mb: 1, cpu_pct: c, processes: 1, bundle: nil) }
    let apps = [app("x", 0), app("y", 9), app("z", 50)]
    check(IslandController.appRows(apps, byCPU: true, order: []).map(\.app) == ["z", "y"] && IslandController.appRows(apps, byCPU: true, order: ["y", "x"]).map(\.app) == ["y", "x", "z"], "las apps tampoco se mueven")

    // names
    func named(_ id: String, _ pid: Int, _ more: [String: Any]) -> LiveSession {
        let j: [String: Any] = ["pid": pid, "sessionId": id, "cwd": "/x/web", "status": "idle", "statusUpdatedAt": t * 1000, "startedAt": (t - 7205) * 1000]
        return try! JSONDecoder().decode(LiveSession.self, from: JSONSerialization.data(withJSONObject: j.merging(more) { _, b in b }))
    }
    let titled = named("1", 1, ["name": "Arreglar el login", "nameSource": "auto"]), plain = named("2", 2, ["name": "web-13", "nameSource": "derived"]), other = named("3", 3, [:])
    n.sessions = [titled, plain, other]
    check(titled.label == "Arreglar el login" && n.hint(titled) == "web", "el título, con la carpeta al lado")
    check(plain.label == "web" && n.hint(plain) == "abierta hace 2 h 0 min", "sin título, lo que las distingue: \(n.hint(plain) ?? "-")")
    n.sessions = [titled, plain]; check(n.hint(plain) == nil, "y si no hace falta, nada")
    // the same conversation, in its terminal and in the background
    let parked = named("p", 10, ["parkedJobId": "j1"]), job = named("q", 11, ["jobId": "j1", "status": "busy"])
    let one = LiveSession.merged([parked, job, other])
    check(one.map(\.pid) == [10, 3] && one[0].isBusy && one[0].sessionId == "p", "una conversación en segundo plano sale una vez, con su estado y su pestaña")
    check(LiveSession.merged([parked, other]).count == 2 && LiveSession.merged([job]).count == 1, "si falta una de las dos, no se toca")
    check(fmtSpan(90000) == "1 día" && fmtSpan(200_000) == "2 días", "más de un día")
}

func profileTests() {
    let name = "mac-care-tests-profiles", d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    defer { d.removePersistentDomain(forName: name) }
    for p in IslandProfile.allCases {
        check(IslandPrefs().applying(p.preset.json.filter { $0.key != "profile" }) != nil, "el perfil \(p.title) es válido")
    }
    var mine = IslandPrefs(); mine.enabled = true; mine.screen = "main"; mine.left = [.swap]
    mine.save(d)
    let meeting = IslandPrefs.load(d).switching(to: .meeting, d)
    check(meeting.enabled && meeting.screen == "main" && !meeting.eventAlerts && !meeting.hover, "reunión: en silencio, y la pantalla no cambia")
    meeting.save(d)
    var own = IslandPrefs.load(d); own.style = .faceOnly; own.save(d)
    let back = own.switching(to: .normal, d)
    check(back == mine, "al volver, todo como estaba")
    back.save(d)
    check(IslandPrefs.load(d).switching(to: .meeting, d) == own, "cada perfil guarda lo suyo")
    check(own.restored == meeting, "restablecer lo deja como venía")
    // settings saved before there were profiles
    d.removePersistentDomain(forName: name)
    d.set(true, forKey: "islandEnabled"); d.set("swap", forKey: "islandLeft")
    let old = IslandPrefs.load(d)
    old.switching(to: .battery, d).save(d)
    check(IslandPrefs.load(d).switching(to: .normal, d) == old, "los ajustes de antes no se pierden")
    func auto(_ was: Bool?, _ now: Bool?, _ p: IslandProfile, _ b: IslandProfile? = nil) -> IslandProfile? { IslandProfile.automatic(was: was, plugged: now, now: p, before: b) }
    check(auto(true, false, .coding) == .battery && auto(false, true, .battery, .coding) == .coding, "batería al desconectar y vuelta al conectar")
    check(auto(nil, false, .coding) == nil && auto(false, false, .coding) == nil && auto(false, true, .meeting, .coding) == nil, "no cambia al arrancar ni pisa lo que elija el usuario")
}

/// The dictation helper runs from its own copy: brought up to date, and only when needed.
func helperTests() {
    let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("mac-care-helper-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    func app(_ version: String) -> URL {
        let a = dir.appendingPathComponent("v\(version)/H.app"), m = a.appendingPathComponent("Contents/MacOS")
        try! fm.createDirectory(at: m, withIntermediateDirectories: true)
        try! fm.copyItem(atPath: "/usr/bin/true", toPath: m.path + "/H")
        try! PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.h", "CFBundleExecutable": "H", "CFBundlePackageType": "APPL", "CFBundleVersion": version], format: .xml, options: 0)
            .write(to: a.appendingPathComponent("Contents/Info.plist"))
        _ = Subprocess.run(["/usr/bin/codesign", "--force", "-s", "-", a.path], timeout: 20)
        return a
    }
    let one = app("1"), two = app("2"), to = dir.appendingPathComponent("state/H.app")
    check(!HelperInstall.upToDate(one, to), "sin copia, hace falta")
    try! HelperInstall.copy(one, to)
    check(HelperInstall.upToDate(one, to) && !HelperInstall.upToDate(two, to), "copiada; una versión nueva la cambia")
    try! HelperInstall.copy(two, to)
    check(HelperInstall.upToDate(two, to), "actualizada")
    _ = Subprocess.run(["/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;0;test;", two.path], timeout: 5)
    try! HelperInstall.copy(two, to)
    check(getxattr(to.path, "com.apple.quarantine", nil, 0, 0, 0) < 0 && HelperInstall.upToDate(two, to), "la copia no vuelve a pedir permiso para abrirse")
    try! Data("x".utf8).write(to: to.appendingPathComponent("Contents/Info.plist"))
    check(!HelperInstall.upToDate(two, to), "si alguien la toca, se repone")
    check((try? fm.contentsOfDirectory(atPath: to.deletingLastPathComponent().path)) == ["H.app"], "sin restos")
}

/// Macman's window comes to the front though Macman is not the active app (this process never is):
/// that is what pressing a button of the island needs.
@MainActor func raiseTest() {
    let w = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    w.identifier = NSUserInterfaceItemIdentifier("main-test"); w.alphaValue = 0.01; w.isReleasedWhenClosed = false
    func windows() -> [Int] {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return l.filter { ($0["kCGWindowLayer"] as? Int) == 0 }.compactMap { $0["kCGWindowNumber"] as? Int }
    }
    func place() -> Int? { windows().firstIndex(of: w.windowNumber) }
    w.orderFrontRegardless(); _ = place()
    let other = Process()                     // another app that opens a window over ours
    other.executableURL = Bundle.main.executableURL; other.arguments = ["--window"]
    try? other.run()
    defer { other.terminate() }
    for _ in 0..<10 where place() == 0 {}
    let behind = place()
    MainWindow.front(CGPoint(x: w.frame.midX, y: w.frame.midY))
    check(behind != 0 && place() == 0, "la ventana pasa de detrás (\(behind.map(String.init) ?? "-")) al frente sin ser la app activa")
    if let other = NSScreen.screens.first(where: { $0 != w.screen }) {
        MainWindow.front(CGPoint(x: other.frame.midX, y: other.frame.midY)); _ = place()
        check(w.screen == other, "y viene a la pantalla donde está el puntero")
    }
    w.close()
    check(MainWindow.moved(CGRect(x: 0, y: 0, width: 1400, height: 900), to: CGRect(x: 100, y: 50, width: 1000, height: 1000)) == CGRect(x: 100, y: 100, width: 1000, height: 900), "si no cabe, se ajusta")
}

func boardTests() {
    let z = [["a", "b", "c"], ["d"]]
    check(boardMove("a", to: 0, over: "c", in: z, max: 3) == [["b", "c", "a"], ["d"]], "hacia la derecha queda después")
    check(boardMove("c", to: 0, over: "a", in: z, max: 3) == [["c", "a", "b"], ["d"]], "hacia la izquierda queda antes")
    check(boardMove("b", to: 1, over: "d", in: z, max: 3) == [["a", "c"], ["b", "d"]], "al otro lado, en su sitio")
    check(boardMove("b", to: nil, in: z, max: 3) == [["a", "c"], ["d"]], "ocultar")
    check(boardMove("x", to: 1, in: z, max: 3) == [["a", "b", "c"], ["d", "x"]], "mostrar")
    check(boardMove("x", to: 0, in: z, max: 3) == nil && boardMove("a", to: 0, over: "a", in: z, max: 3) == nil, "lleno, o encima de sí mismo: nada")
    check(boardMove("x", to: 0, over: "b", in: z, max: 3) == [["a", "x", "c"], ["d"]], "lleno: ocupa el sitio del otro")
    check(boardMove("d", to: 0, over: "b", in: z, max: 3) == [["a", "d", "c"], ["b"]], "lleno: se cambian de lado")
}

func mediaTests() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let dot = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    func read(_ title: String, playing: Bool = true, at: Double = 0, rate: Double = 1, artID: String = "", art: String? = nil, after: MediaTrack? = nil) -> MediaTrack?? {
        let j = #"{"app":"com.x","artID":"\#(artID)","artist":"Canal","at":\#(now.timeIntervalSince1970 + at),"can":["next"],"duration":100,"elapsed":10,"playing":\#(playing),"rate":\#(rate),"title":"\#(title)""#
            + (art.map { #","art":"\#($0)""# } ?? "") + "}"
        return MediaTrack.parse(Data(j.utf8), after: after, now: now, name: { _ in "Equis" })
    }
    let t = read("Video", at: -20, artID: "1", art: dot)!!
    check(t.detail == "Canal · Equis" && t.next && !t.previous && t.art != nil, "título, canal, app y controles")
    check(t.position(now: now) == 30 && t.position(now: now.addingTimeInterval(500)) == 100, "avanza sola y no pasa del final")
    check(read("Video", at: -20, rate: 2)!!.position(now: now) == 50, "a doble velocidad")
    check(read("Video", artID: "1", after: t)!!.art === t.art && read("Otro", artID: "", after: t)!!.art == nil && read("Otro", artID: "2", after: t)!!.art == nil, "la carátula vieja no se queda en lo nuevo")
    let paused = read("Video", playing: false, at: -5000, after: t)!!
    check(paused.position(now: now.addingTimeInterval(60)) == 10, "en pausa no avanza")
    check(paused.isCurrent(now: now.addingTimeInterval(60)) && !paused.isCurrent(now: now.addingTimeInterval(700)), "en pausa se queda un rato")
    check(!read("Video", playing: false, at: -5000)!!.isCurrent(now: now), "lo que ya llevaba horas en pausa no sale")
    check(read("Video", playing: false, after: paused)!!.pausedAt == paused.pausedAt, "la pausa cuenta desde que empezó")
    if case .some(.none) = read("") {} else { check(false, "sin título no suena nada") }
    check(MediaTrack.parse(Data("basura".utf8), after: nil) == nil, "una línea rota se ignora")
    check([fmtClock(187), fmtClock(3729), fmtClock(-1), fmtClock(.infinity)] == ["3:07", "1:02:09", "0:00", "99:59:59"], "minutos y horas")
}

@MainActor func videoTests() {
    func id(_ s: String) -> String? { YouTubeVideo(s)?.id }
    check(id("https://www.youtube.com/watch?v=MAPav5vnnu8&list=PLx&t=9s") == "MAPav5vnnu8" && id("https://youtube.com/shorts/MAPav5vnnu8") == "MAPav5vnnu8" && id("https://www.youtube.com/live/MAPav5vnnu8?x=1") == "MAPav5vnnu8", "el video de una pestaña")
    for bad in ["https://www.youtube.com/", "https://www.youtube.com/watch?v=corto", "https://www.youtube.com/watch?v=MAPav5vnnu8'", "https://youtube.com.evil.io/watch?v=MAPav5vnnu8", "https://a@www.youtube.com/watch?v=MAPav5vnnu8", "http://www.youtube.com/watch?v=MAPav5vnnu8", "javascript:alert(1)", ""] {
        check(YouTubeVideo(bad) == nil, "no vale: \(bad)")
    }
    check(YouTubeVideo("https://www.youtube.com/watch?v=MAPav5vnnu8&list=PLx&t=9s")!.at(146.7).absoluteString == "https://www.youtube.com/watch?v=MAPav5vnnu8&list=PLx&t=146s", "vuelve al mismo segundo y a su lista")
    func read(_ status: Int32, _ s: String) -> BrowserTabs.Found { BrowserTabs.read((status, Data(s.utf8))) }
    check(read(0, #"{"url":"https://www.youtube.com/watch?v=MAPav5vnnu8"}"#) == .video(YouTubeVideo("https://www.youtube.com/watch?v=MAPav5vnnu8")!), "la respuesta del navegador")
    if case .problem(let p) = read(1, "execution error: Error: Not authorized to send Apple events (-1743)") { check(p.contains("Automatización"), "sin permiso dice dónde darlo") } else { check(false, "sin permiso no hay video") }
    for (s, j) in [(Int32(0), #"{"url":null}"#), (0, "{}"), (1, "otro error"), (0, "basura")] { if case .video = read(s, j) { check(false, "sin video: \(j)") } }
    check(read(0, #"{"url":null}"#) == .other, "si no es YouTube, se enseña la canción")
    let small = IslandGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGSize(width: 185, height: 32), barHeight: 32), tiny = IslandGeometry(screen: CGRect(x: -800, y: 100, width: 800, height: 400), notch: .zero, barHeight: 26)
    for g in [small, tiny] { for s in HangingSize.allCases { for c in [IslandVideo.content(s, g), IslandMusic.content(s, g)] {
        let f = HangingPanel.frame(c, g)
        check(g.screen.contains(f) && f.maxY == g.screen.maxY - g.barHeight + HangingPanel.neck && abs(f.midX - g.screen.midX) <= 1, "cuelga de la isla y cabe: \(s) \(f)")
    } } }
    let v = HangingSize.allCases.map { IslandVideo.content($0, small) }, m = HangingSize.allCases.map { IslandMusic.content($0, small).height }
    check(v[0].width < v[1].width && v[1].width < v[2].width && v[0].height >= 200 && m[0] < m[1] && m[1] < m[2] && HangingSize.allCases.map(\.letter) == ["P", "M", "G"], "tres tamaños")
    check(IslandMusic.fitting(.large, small) == .large && IslandMusic.fitting(.large, tiny) == .medium && IslandMusic.fitting(.small, tiny) == .small, "la carátula grande solo donde cabe")
    let was = UserDefaults.standard.string(forKey: "islandVideoSize")
    UserDefaults.standard.removeObject(forKey: "islandVideoSize"); check(HangingSize.saved == .small, "de entrada, pequeño")
    HangingSize.saved = .large; check(HangingSize.saved == .large, "y recuerda el elegido")
    UserDefaults.standard.set(was, forKey: "islandVideoSize")
    check([MediaProgress.second(50, 200, 180), MediaProgress.second(-5, 200, 180), MediaProgress.second(900, 200, 180), MediaProgress.second(1, 0, 180)] == [45, 0, 180, 0], "mover el avance")
}

/// The real reader: it starts inside the system's perl, and ends when nobody listens.
@MainActor func readerTest() {
    guard let lib = ProcessInfo.processInfo.environment["MACMAN_MEDIA"] else { return check(false, "falta la biblioteca de lo que suena") }
    func alive() -> Bool { Subprocess.run(["/usr/bin/pgrep", "-f", lib], timeout: 5)?.status == 0 }
    let n = NowPlaying(library: lib)
    n.run(true); RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    check(alive(), "el lector arranca y se queda")
    print("Suena ahora: " + (n.track.map { "sí (\($0.app), \($0.playing ? "en marcha" : "en pausa"), carátula \($0.art == nil ? "no" : "sí"))" } ?? "nada"))
    n.run(false); RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    check(!alive() && n.track == nil, "y se cierra al apagarlo")
}

/// What the assistant may ask for is what the app understands.
func proposalTests() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
    let p = Process(), i = Pipe(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = ["-I", root + "/bin/mcp_server.py", "--app"]
    p.standardInput = i; p.standardOutput = o
    try? p.run()
    i.fileHandleForWriting.write(Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}\n".utf8)); try? i.fileHandleForWriting.close()
    let reply = (try? JSONSerialization.jsonObject(with: o.fileHandleForReading.readDataToEndOfFile())) as? [String: Any]
    let tools = (reply?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
    let props = (tools.first { $0["name"] as? String == IslandProposal.tool }?["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]] ?? [:]
    let base = IslandPrefs()
    check(Set(props.keys) == Set(base.json.keys), "mismos ajustes en el servidor y en la app")
    func values(_ k: String) -> Set<String> { Set((props[k]?["enum"] ?? (props[k]?["items"] as? [String: Any])?["enum"]) as? [String] ?? []) }
    check(values("left") == Set(IslandWing.allCases.map(\.rawValue)) && values("right") == values("left"), "mismos medidores")
    check(values("panel") == Set(IslandWidget.allCases.map(\.rawValue)) && values("tools") == Set(IslandTool.allCases.map(\.rawValue)), "mismos datos y botones")
    check(values("profile") == Set(IslandProfile.allCases.map(\.rawValue)), "mismos perfiles")
    check(values("style") == Set(IslandStyle.allCases.map(\.rawValue)), "mismos estilos")
    check(props["left"]?["maxItems"] as? Int == IslandWing.maxPerSide && props["panel"]?["maxItems"] as? Int == IslandWidget.maxCount
          && props["tools"]?["maxItems"] as? Int == IslandTool.maxCount, "mismos máximos")
    check(base.applying(base.json) == base, "ida y vuelta")
    let cats = ["😺", "😸", "🙀", "😿", "😾"]
    let n = base.applying(["left": ["battery", "disk"], "faces": cats])
    check(n?.left == [.battery, .disk] && n?.right == [.cpu] && n?.faces == cats, "poner un medidor a un lado lo quita del otro")
    check(base.changes(to: n!).count == 3, "explica cada cambio: \(base.changes(to: n!))")
    for bad: [String: Any] in [["left": ["gpu"]], ["left": ["cpu", "cpu"]], ["faces": ["a", "b", "c", "d", "e"]], ["faces": ["😺"]], ["enabled": 1], ["shell": "x"], ["screen": "tv"]] {
        check(base.applying(bad) == nil, "no acepta \(bad)")
    }
}

func moodTests() {
    func face(_ l: Level, _ load: Double) -> String { Mood(l, load: load).face }
    check([face(.ok, 0.4), face(.ok, 0.76), face(.ok, 0.9), face(.busy, 0.5), face(.danger, 0.5)] == ["😌", "🙂", "😅", "😟", "🥵"], "la cara según la carga")
}

func tabTests() {
    func tab(_ env: [String: String]) -> URL? {
        let p = Process()
        p.executableURL = Bundle.main.executableURL      // not /bin/sleep: macOS hides the environment of its own programs
        p.arguments = ["--sleep", "WARP_FOCUS_URL=warp://session/ffffffffffffffffffffffffffffffff"]   // an argument is not the environment
        p.environment = env
        try? p.run(); defer { p.terminate() }
        Thread.sleep(forTimeInterval: 0.3)
        return terminalTab(of: Int(p.processIdentifier))
    }
    let good = "warp://session/b4b79e40c6704fc99e4152f0ca0cc1fe"
    check(tab(["A": "1", "WARP_FOCUS_URL": good, "Z": ""])?.absoluteString == good, "la pestaña de Warp de una sesión")
    check(tab(["A": "1"]) == nil, "sin Warp no hay pestaña")
    check(tab(["WARP_FOCUS_URL": "warp://action/new_tab?path=/"]) == nil, "solo direcciones de sesión")
}

@MainActor func livePasses() {
    let s = LiveStats.shared
    s.sample(); Thread.sleep(forTimeInterval: 1); s.sample()
    print(String(format: "En vivo: memoria %.1f/%.0f GB, presión %d, CPU %@, swap %.1f GB, disco %@ de %@, red ↓%d ↑%d KB/s, batería %@", s.memUsedGB, s.memTotalGB, s.memPressure,
                 s.cpuPct.map { "\($0)%" } ?? "nil", s.swapGB, fmtDisk(s.diskFreeGiB), fmtDisk(s.diskTotalGiB), s.netDown, s.netUp, s.battery.map { "\($0.pct)%" } ?? "no"))
    check(s.memUsedGB > 1 && s.memUsedGB <= s.memTotalGB, "memoria plausible")
    check((0...100).contains(s.cpuPct ?? -1), "CPU plausible")
    check(s.diskFreeGiB > 0 && s.diskFreeGiB < s.diskTotalGiB, "disco plausible")
    var a = rusage(); getrusage(RUSAGE_SELF, &a)
    for _ in 0..<1000 { s.sample() }
    var b = rusage(); getrusage(RUSAGE_SELF, &b)
    let us = Double((b.ru_utime.tv_sec - a.ru_utime.tv_sec + b.ru_stime.tv_sec - a.ru_stime.tv_sec) * 1_000_000) + Double(b.ru_utime.tv_usec - a.ru_utime.tv_usec + b.ru_stime.tv_usec - a.ru_stime.tv_usec)
    print(String(format: "Costo de una lectura: %.0f µs de CPU", us / 1000))
}

@MainActor func pictures(_ dir: String) {
    let c = IslandController.shared, m = c.model, store = Store.shared
    m.prefs.enabled = true
    func shot(_ name: String, notch: CGSize, _ mode: IslandMode) {
        let one = IslandSurface(notch: notch, bar: notch.height > 0 ? notch.height : 26, mode: mode, c)
        let v = IslandRoot(surface: one, model: m, controller: c, store: store).frame(width: one.size.width + 40, height: one.size.height + 20).background(Color(white: 0.55))
        let r = ImageRenderer(content: v); r.scale = 2
        if let i = r.cgImage { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
    }
    let notch = CGSize(width: 185, height: 32), now = Date().timeIntervalSince1970
    m.sessions = [session("1", "waiting", at: now - 700), session("2", "busy", at: now - 200)]
    shot("1-cerrada-notch", notch: notch, .compact)
    shot("2-cerrada-6k", notch: .zero, .compact)
    m.sessions = [session("2", "busy", at: now - 200), LiveSession(pid: 1, sessionId: "3", cwd: "/x/web", status: "busy", waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil, provider: .codex)]
    shot("2b-cerrada-trabajando", notch: notch, .compact)
    m.sessions.append(session("1", "waiting", at: now - 700))
    m.prefs.left = [.sessions, .network]; m.prefs.right = [.memory, .cpu, .disk]
    shot("2c-tres-por-lado", notch: notch, .compact)
    m.prefs.style = .icon; shot("2d-iconos", notch: .zero, .compact)
    m.prefs.style = .faceOnly; shot("2e-solo-caras", notch: .zero, .compact)
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    m.peek = IslandPeek(icon: "bubble.left.fill", color: .blue, title: "mac-care espera tu respuesta", detail: "Te hizo una pregunta", button: "Ir") {}
    shot("3-aviso", notch: notch, .peek)
    shot("4-abierta", notch: notch, .expanded)
    m.awakeUntil = Date().addingTimeInterval(2520)
    CleanEstimate.shared.set(CleanPlan(mb: 4812, items: 46, categories: [("caches", "Cachés de apps", 872), ("pkg", "Cachés de paquetes (npm, pnpm, Gradle, Homebrew)", 3940)]
        .map { CleanCategory(key: $0.0, label: $0.1, mb: $0.2, items: 3, examples: []) }))
    shot("4b-abierta-6k", notch: .zero, .expanded)
    store.apps = [AppUsage(app: "Node / Bun", memory_mb: 13482, cpu_pct: 90, processes: 23, bundle: nil), AppUsage(app: "Ruby / Rails", memory_mb: 11993, cpu_pct: 376, processes: 12, bundle: nil)]
        + NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.prefix(4).map { AppUsage(app: $0.localizedName ?? "App", memory_mb: 800, cpu_pct: 14, processes: 3, bundle: $0.bundleURL?.path) }
    m.page = .memory; m.armedQuit = store.apps.last { isQuittable($0) }?.app
    m.hosts = Set([store.apps[2].bundle ?? ""])
    shot("8-memoria", notch: notch, .expanded)
    let found = #"{"items":[{"id":"security","severity":"high","title":"10 avisos de seguridad importantes","text":"t","impact":null,"action":"open","args":{"section":"Protección"}},{"id":"disk","severity":"medium","title":"Queda poco espacio en el disco","text":"t","impact":"libera 4.8 GB","action":"clean","args":{"categories":["caches"]}},{"id":"sleeping","severity":"low","title":"6 sesiones de IA dormidas ocupan memoria","text":"t","impact":"libera 1.1 GB","action":"close-idle","args":{}},{"id":"browser","severity":"low","title":"Brave Browser usa mucha memoria","text":"t","impact":"hasta 6.0 GB","action":"setting","args":{"where":"Brave"}}],"good":["Memoria sin presión","Sin reinicios inesperados"],"missing":[],"plan":null,"seconds":9.8}"#
    ScanStore.shared.set(try! JSONDecoder().decode(ScanResult.self, from: Data(found.utf8)))
    check(ScanStore.shared.result?.title == "4 cosas que mejorar" && ScanStore.shared.result?.note == "Bien: memoria sin presión, sin reinicios inesperados.", "lo que dice el escaneo")
    m.page = .scan; shot("17-escaneo", notch: notch, .expanded)
    m.page = .cpu; m.armedQuit = nil; shot("9-procesador", notch: .zero, .expanded)
    m.page = .disk; shot("10-disco", notch: notch, .expanded)
    m.page = .awake; shot("11-despierto", notch: notch, .expanded)
    m.page = .pomodoro; shot("21a-pomodoro-elegir", notch: notch, .expanded)
    m.pomodoro = Pomodoro(Pomodoro.plans[0], now: Date().addingTimeInterval(-400))
    shot("21b-pomodoro", notch: notch, .expanded); shot("21c-pomodoro-cerrada", notch: notch, .compact); shot("21d-pomodoro-6k", notch: .zero, .compact)
    m.page = .main; shot("21e-pomodoro-abierta", notch: notch, .expanded)
    m.pomodoro?.next(running: false); m.page = .pomodoro; shot("21f-descanso-pausa", notch: notch, .expanded)
    m.pomodoro?.resume(); shot("21g-descanso-cerrada", notch: .zero, .compact)
    m.pomodoro?.next(running: false); shot("21h-listo-cerrada", notch: .zero, .compact)
    let all = m.sessions; m.sessions = []; m.prefs.widgets = []; shot("21i-listo-baja", notch: notch, .expanded)
    m.sessions = all; m.prefs.widgets = IslandWidget.defaults; m.pomodoro = nil
    m.prefs.profile = .coding; m.page = .profiles; shot("12-perfiles", notch: notch, .expanded)
    m.page = .main
    for p in IslandProfile.allCases { m.prefs = p.preset; shot("13-perfil-\(p.rawValue)", notch: notch, .compact) }
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    let before = m.sessions
    m.sessions = (0..<9).map { session("\($0)", "idle", at: now - 400 - Double($0 * $0) * 4000) }
    shot("15a-solo-abiertas", notch: .zero, .compact)
    m.done = ["0": Date()]
    shot("15b-una-termino", notch: .zero, .compact)
    m.sessions[4] = session("4", "busy", at: now - 90)
    shot("15c-trabaja-y-termino", notch: .zero, .compact)
    shot("15d-abierta", notch: notch, .expanded)
    m.page = .sessions; shot("15e-todas", notch: notch, .expanded); m.page = .main
    m.sessions = before; m.done = [:]
    let art = NSImage(size: CGSize(width: 160, height: 90), flipped: false) { r in NSGradient(starting: .systemPink, ending: .systemIndigo)!.draw(in: r, angle: 45); return true }
    m.media = MediaTrack(title: "Un título bastante largo de un video de YouTube que no cabe entero en la tarjeta", artist: "Un canal", duration: 1180, elapsed: 786, app: "Brave Browser", next: true, art: art)
    shot("18a-suena", notch: notch, .compact); shot("18b-suena-6k", notch: .zero, .compact); shot("18c-suena-abierta", notch: notch, .expanded)
    m.prefs.left = []; m.prefs.right = []; shot("18d-solo-lo-que-suena", notch: .zero, .compact)
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    m.media = MediaTrack(title: "Radio en directo", artist: "", playing: false, app: "Spotify"); shot("18e-pausa-sin-caratula", notch: notch, .expanded)
    m.media?.bundle = "com.brave.Browser"; m.media?.app = "Brave Browser"; shot("19a-boton-video", notch: notch, .expanded)
    func videoShot(_ name: String, _ size: HangingSize, _ failed: String? = nil) {
        let s = IslandSurface(notch: notch, bar: 32, mode: .compact, c), v = IslandVideo.shared, g = IslandGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: notch, barHeight: 32), f = HangingPanel.frame(IslandVideo.content(size, g), g)
        v.pretend("Por Qué Lego es TAN Caro", app: "Brave Browser", on: s, failed: failed, size: size)
        let all = ZStack(alignment: .top) {
            VideoPanelView(video: v).frame(width: f.width, height: f.height).padding(.top, 32 - HangingPanel.neck)
            IslandRoot(surface: s, model: m, controller: c, store: store).frame(width: s.size.width, height: 32)
        }.frame(width: 820, height: 540, alignment: .top).background(Color(white: 0.55))
        let r = ImageRenderer(content: all); r.scale = 1
        if let i = r.cgImage { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        v.pretend("", app: "", on: nil)
    }
    func musicShot(_ name: String, _ size: HangingSize, _ t: MediaTrack) {
        let s = IslandSurface(notch: notch, bar: 32, mode: .compact, c), p = IslandMusic.shared
        let g = IslandGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: notch, barHeight: 32), f = HangingPanel.frame(IslandMusic.content(size, g), g)
        // the test's island has no screen: whatever the size, it is drawn
        p.pretend(t, on: s, size: size)
        let all = ZStack(alignment: .top) {
            MusicPanelView(music: p, forced: size).frame(width: f.width, height: f.height).padding(.top, 32 - HangingPanel.neck)
            IslandRoot(surface: s, model: m, controller: c, store: store).frame(width: s.size.width, height: 32)
        }.frame(width: 560, height: 32 + f.height + 10, alignment: .top).background(Color(white: 0.55))
        let r = ImageRenderer(content: all); r.scale = 2
        if let i = r.cgImage { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        p.pretend(nil, on: nil)
    }
    var song = MediaTrack(title: "Una canción con un nombre bastante largo para la prueba", artist: "Una banda", album: "Su mejor disco", duration: 214, elapsed: 83, playing: true, app: "Spotify", next: true, previous: true, seek: true, artID: "1", art: art)
    musicShot("20a-musica-pequena", .small, song); musicShot("20b-musica-mediana", .medium, song); musicShot("20c-musica-grande", .large, song)
    song.playing = false; song.art = nil; musicShot("20d-musica-pausa-sin-caratula", .small, song)
    videoShot("19b-video-pequeno", .small); videoShot("19c-video-grande", .large); videoShot("19d-video-no-se-puede", .medium, "YouTube no deja ver este video fuera de su página")
    m.media = nil
    m.prefs = IslandProfile.coding.preset; shot("14-programar-abierta", notch: notch, .expanded)
    m.prefs.widgets = [.active, .memory, .uptime, .disk]; shot("22-tu-tiempo", notch: notch, .expanded); m.prefs = IslandProfile.coding.preset
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    m.awakeUntil = nil
    m.page = .power; m.armed = .shutDown
    shot("7-energia", notch: notch, .expanded)
    m.page = .main; m.armed = nil
    m.recordingSince = Date().addingTimeInterval(-7)
    var d = DictationState(); d.phase = .recording; d.level = 0.7; d.partial = "revisa el pull request y dime si el build de staging quedó bien antes de hacer el merge a main"
    m.dictation = d
    shot("5-dictando", notch: notch, .dictation)
    d.phase = .ready; d.undelivered = d.partial; m.dictation = d; m.dictationNote = "Cambiaste de app mientras dictabas."
    shot("6-dictado-sin-escribir", notch: .zero, .dictation)
    m.dictationNote = nil; d = DictationState(); d.phase = .recording; d.forOrder = true; d.level = 0.6; m.dictation = d
    shot("16a-orden", notch: notch, .dictation)
    m.reply = IslandReply(heard: "pon el modo reunión", icon: "person.2.fill", text: "Perfil **Reunión** activado.", actions: [.init(title: "Deshacer") {}])
    shot("16b-hecho", notch: notch, .reply)
    m.reply = IslandReply(heard: "apaga el Mac", icon: "power", color: .orange, text: "¿Apago el Mac? " + PowerAction.warning(busy: 2), actions: [.init(title: "Apagar", tint: .red.opacity(0.75)) {}, .init(title: "Cancelar") {}])
    shot("16c-confirmar", notch: notch, .reply)
    m.reply = IslandReply(heard: "por qué va lento el Mac", text: "Mirando qué apps consumen más…", thinking: true)
    shot("16d-pensando", notch: .zero, .reply)
    m.reply = IslandReply(heard: "por qué va lento el Mac", icon: "sparkles", color: .white, text: "Va lento porque **Node** usa 13 GB de los 24 GB de memoria y el Mac está usando el disco como memoria extra. Cierra los servidores que no uses en **Sesiones → Detener** o reinicia el de netadmin.", actions: [.init(title: "Seguir en Macman") {}])
    shot("16e-respuesta", notch: notch, .reply)
    m.reply = nil
}

/// The settings inside the main window, drawn off screen.
@MainActor func activeTimePicture(_ dir: String) {
    let base = 1_798_632_472.0, spans = [[0, 3828], [4417, 4739], [5133, 5477], [7564, 12403], [12862, 16420], [16743, 17483], [18652, 20811], [21240, 21372], [22750, 23429]].map { $0.map { base + Double($0) } }
    let past = [0, 14_800, 16_100, 0, 3_000, 21_700, 25_300, 12_540, 0, 0, 60, 15_000, 15_360].enumerated().map { ActiveTime.Day(day: "2026-12-\(17 + $0)", secs: $1, first: nil, last: nil, spans: []) }
    let today = ActiveTime.Day(day: "2026-12-30", secs: 16_827, first: base, last: base + 23_429, spans: spans)
    let t = ActiveTime(on: false, gap_secs: 300, today: today, days: past + [today], total_secs: 140_687, average_secs: 15_600)
    for (name, width) in [("ancha", 820.0), ("estrecha", 420.0)] {
        let r = ImageRenderer(content: Card(title: L("Tu tiempo en el Mac")) { ActiveTimeDetail(t: t) }.frame(width: width).padding().background(Color(nsColor: .windowBackgroundColor)))
        r.scale = 2
        if let i = r.cgImage { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/tiempo-\(name).png")) }
    }
}

@MainActor func settingsPictures(_ dir: String) {
    let store = Store.shared
    let chat = ChatStore(root: store.root)
    chat.messages = [ChatMessage(role: .user, text: "usa gatos y pon la batería a la izquierda"),
                     ChatMessage(role: .assistant, text: "Listo. Pulsa **Aplicar** para activarlo.",
                                 proposal: IslandProposal(["left": ["sessions", "battery"], "faces": ["😺", "😸", "😼", "😿", "🙀"]]))]
    let root = ContentView().environmentObject(store).environmentObject(chat).environmentObject(AccountsStore()).environmentObject(CareStore())
    UserDefaults.standard.register(defaults: ["onboarded": true])
    let w = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 1100, height: 1700), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    let v = NSHostingView(rootView: root)
    w.contentView = v
    w.appearance = NSAppearance(named: .darkAqua)
    Router.shared.section = .settings
    for tab in SettingsTab.allCases {
        Router.shared.settingsTab = tab
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/ajustes-\(tab).png"))
    }
    // the assistant's panel on its own: the inspector is not drawn off screen
    let c = NSHostingView(rootView: ChatView().environmentObject(store).environmentObject(chat).environmentObject(AccountsStore())
        .frame(width: 380, height: 420))
    w.setContentSize(CGSize(width: 380, height: 420))
    w.contentView = c
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    if let r = c.bitmapImageRepForCachingDisplay(in: c.bounds) {
        c.cacheDisplay(in: c.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/chat-propuesta.png"))
    }
}

/// The real window through every state (transparent, for a few seconds): sizes and position. It does NOT catch
/// the AppKit layout loop of a hosting view used as contentView (see IslandSurface.makePanel):
/// that one only shows in the real app, so after touching the window, open the built app.
@MainActor func windowTest() {
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    UserDefaults.standard.register(defaults: ["islandEnabled": true, "islandAlways": true])
    let c = IslandController.shared
    c.start(store: Store.shared)
    c.surfaces.forEach { $0.panel?.alphaValue = 0 }
    spin(0.6)
    check(!c.surfaces.isEmpty && c.surfaces.count == NSScreen.screens.count, "una isla por pantalla")
    // the theme of the Mac changes nothing in it
    var looks: [Data?] = []
    for theme in [NSAppearance.Name.aqua, .darkAqua] {
        NSApp.appearance = NSAppearance(named: theme); spin(0.3)
        let v = c.surfaces[0].panel!.contentView!, r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        check(v.effectiveAppearance.name == .darkAqua, "la isla no sigue el modo claro")
        v.cacheDisplay(in: v.bounds, to: r)
        let dark = (0..<r.pixelsHigh).contains { y in r.colorAt(x: r.pixelsWide / 2, y: y).map { $0.alphaComponent > 0.99 && $0.brightnessComponent < 0.01 } ?? false }
        check(dark, "es negra")
        looks.append(r.tiffRepresentation)
        if CommandLine.arguments.count > 1 { try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments.last! + "/tema-\(theme == .aqua ? "claro" : "oscuro").png")) }
    }
    NSApp.appearance = nil
    if looks[0] != looks[1] { print("aviso: la isla cambió entre las dos imágenes (¿una cifra?)") }
    for (i, one) in c.surfaces.enumerated() {
        guard let w = one.panel else { check(false, "la pantalla \(i) no tiene isla"); continue }
        let others = c.surfaces.filter { $0 !== one }
        check(one.mode == .compact && w.isVisible, "cerrada y visible en la pantalla \(i)")
        check(abs(w.frame.midX - one.geo.screen.midX) <= 1 && w.frame.maxY == one.geo.screen.maxY, "arriba y centrada en la pantalla \(i)")
        let closed = w.frame
        c.tapBar(one); spin(0.7)
        check(one.mode == .expanded && w.frame.height > closed.height, "se abre en la pantalla \(i)")
        check(others.allSatisfy { $0.mode == .compact }, "las demás siguen cerradas")
        check(abs(w.frame.maxY - closed.maxY) < 1 && abs(w.frame.midX - closed.midX) < 1, "crece hacia abajo y centrada")
        if let o = others.first {
            c.tapBar(o); spin(0.7)
            check(o.mode == .expanded && one.mode == .compact, "abrir otra cierra esta")
            c.tapBar(one); spin(0.7)
        }
        c.tapBar(one); spin(0.7)
        check(one.mode == .compact && w.frame.size == closed.size, "se cierra y la ventana vuelve a su tamaño (\(one.mode), \(w.frame.size) ≠ \(closed.size))")
    }
    let modes = { c.surfaces.map(\.mode) }
    c.tapBar(c.surfaces[0]); c.use(.power); spin(0.7)
    c.power(.shutDown)
    check(c.model.armed == .shutDown, "apagar espera un segundo clic")
    c.power(.restart)
    check(c.model.armed == .restart, "pulsar otro no confirma el primero")
    c.model.armedQuit = nil
    let ghost = AppUsage(app: "no existe", memory_mb: 1, cpu_pct: 0, processes: 1, bundle: "/no/existe.app")
    c.quit(ghost); c.quit(ghost)
    check(c.model.armedQuit == ghost.app, "un doble clic no confirma")
    spin(NSEvent.doubleClickInterval + 0.1); c.quit(ghost)
    check(c.model.armedQuit == nil && c.model.closing.isEmpty, "un segundo clic aparte, sí")
    c.power(.shutDown)
    c.close(); spin(0.7)
    check(c.model.armed == nil && c.model.page == .main, "cerrar la isla olvida la confirmación")
    c.show(IslandPeek(icon: "bell", color: .blue, title: "prueba", detail: "", button: "Ir") {}); spin(0.7)
    check(modes().filter { $0 == .peek }.count == 1, "un aviso sale en una sola pantalla")
    c.dismissPeek(); spin(0.7)
    check(modes().allSatisfy { $0 == .compact }, "descartar un aviso no abre la isla")
    // several events at once: nobody is lost, and who waits goes first
    let say = SessionWatch.shared.onEvent, t0 = Date().timeIntervalSince1970, was = c.model.sessions
    let e1 = session("e1", "idle", at: t0), e2 = session("e2", "idle", at: t0), e3 = session("e3", "waiting", at: t0)
    c.model.sessions = [e1, e2, e3]
    if !IslandController.quiet() {
        say(.finished(e1, busySeconds: 90))
        check(c.model.peek?.title == "mac-care terminó" && c.model.peek?.detail == "Trabajó 1 min", "terminó una: \(c.model.peek?.detail ?? "-")")
        say(.finished(e2, busySeconds: 90))
        check(c.model.peek?.title == "2 sesiones terminaron" && c.model.peek?.button == "Ver", "terminan dos: un solo aviso")
        say(.needsInput(e3))
        check(c.model.peek?.kind == .waits, "quien espera pasa delante")
        c.show(IslandPeek(icon: "bell", color: .blue, title: "del Mac", detail: "", button: "Ver") {})
        c.dismissPeek(); check(c.model.peek?.title == "del Mac", "después, el del Mac")
        c.dismissPeek(); check(c.model.peek?.title == "2 sesiones terminaron", "y los que terminaron")
        c.model.done = [:]; say(.needsInput(e3)); c.dismissPeek()
        check(c.model.peek == nil, "lo que ya no importa no sale")
        c.tapBar(c.surfaces[0]); spin(0.3)
        c.show(IslandPeek(icon: "bell", color: .blue, title: "del Mac", detail: "", button: "Ver") {})
        check(c.model.peek == nil, "con la isla abierta espera")
        c.close(); spin(0.9); check(c.model.peek?.title == "del Mac", "y sale al cerrarla")
        c.dismissPeek()
    }
    c.model.sessions = was; spin(0.7)
    c.model.dictationNote = "prueba"; c.update(); spin(0.7)
    check(modes().filter { $0 == .dictation }.count == 1, "el dictado sale en una sola pantalla")
    c.model.dictationNote = nil; c.update(); spin(0.7)
    check(modes().allSatisfy { $0 == .compact }, "vuelven a cerradas")
    UserDefaults.standard.set("main", forKey: "islandScreen"); spin(0.8)
    check(modes().filter { $0 == .compact }.count == 1 && c.surfaces.first?.mode == .compact, "solo la principal si se elige así")
    UserDefaults.standard.removeObject(forKey: "islandScreen"); spin(0.8)
    check(modes().allSatisfy { $0 == .compact }, "y todas otra vez")
    replyTests()
    c.surfaces.forEach { $0.panel?.orderOut(nil) }
}

func activeTimeTests() {
    check([59, 720, 3600, 16800].map(fmtHours) == ["0 min", "12 min", "1 h 00 min", "4 h 40 min"], "el tiempo se lee en horas y minutos")
    let j = #"{"on":true,"gap_secs":300,"today":{"day":"2026-12-30","secs":0,"first":null,"last":null,"spans":[]},"days":[{"day":"2026-12-30","secs":60,"first":1.0,"last":61.0,"spans":[[1,61]]}],"total_secs":60,"average_secs":60,"since":1}"#
    let t = try? JSONDecoder().decode(ActiveTime.self, from: Data(j.utf8))
    check(t?.today.first == nil && t?.days.first?.spans == [[1, 61]], "la app entiende lo que manda activity.py")
}

func reportTests() {
    let t = Diagnostics.clean("/Users/gema/Library/x por gema en /Users/gema", home: "/Users/gema", user: "gema")
    check(t == "~/Library/x por <user> en ~", "el diagnóstico no lleva la carpeta ni el nombre: \(t)")
    check(chatDeniedTools.allSatisfy { toolLabels[$0] != nil }, "cada acción vetada en el chat tiene su texto")
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var sizes: [Int?] = []
    Task.detached {
        let bytes = { (n: Int) in AsyncStream<UInt8> { c in (0..<n).forEach { _ in c.yield(1) }; c.finish() } }
        for (n, partial) in [(10, false), (11, false), (11, true)] { sizes.append(try? await LogoCache.read(bytes(n), limit: 10, partial: partial)?.count) }
        done.signal()
    }
    done.wait()
    check(sizes == [10, nil, 10], "un logo no pasa de su tamaño máximo: \(sizes)")
}

if CommandLine.arguments.dropFirst().first == "--sleep" { sleep(5); exit(0) }
if CommandLine.arguments.dropFirst().first == "--window" {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let w = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        w.alphaValue = 0.01; w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(8))
    }
    exit(0)
}
summaryTests(); profileTests(); boardTests(); helperTests(); proposalTests(); mediaTests(); moodTests(); tabTests(); talkKeyTests(); orderKeyTests(); tailTests(); orderTests(); taskTests(); englishTests(); placeTests(); textTests(); sessionTests(); trendTests(); prefsTests(); activeTimeTests(); reportTests()
MainActor.assumeIsolated {
    _ = NSApplication.shared
    sizeTests()
    pomodoroTests()
    videoTests()
    countTests()
    sessionProposalTests()
    livePasses()
    readerTest()
    windowTest()
    raiseTest()
    if CommandLine.arguments.count > 1 { activeTimePicture(CommandLine.arguments[1]); pictures(CommandLine.arguments[1]); settingsPictures(CommandLine.arguments[1]) }
}
print(failures == 0 ? "Swift: OK" : "Swift: \(failures) fallos")
exit(failures == 0 ? 0 : 1)
