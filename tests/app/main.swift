import AppKit
import Carbon.HIToolbox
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
    p.enabled = true; p.simple = false; p.widgets = [.disk, .battery]; p.tools = []; p.left = []; p.right = [.cpu, .disk, .battery]; p.style = .faceOnly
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
    p.next(running: true, at(80)); p.next(running: true, at(80))
    check(p.round == 2 && p.phase == .focus && !p.paused, "saltar pasa a lo siguiente")
    p.finish(at(105)); p.next(running: true, at(105)); p.finish(at(130)); p.next(running: true, at(130)); p.finish(at(155))
    check(p.phase == .longRest && p.minutes(at(155)) == 15, "tras el cuarto, el descanso largo")
    var late = Pomodoro(plan, now: t0)
    late.finish(at(90))
    check(late.phase == .rest && late.paused, "si el Mac dormía al acabar, el descanso espera")
}

@MainActor func sizeTests() {
    let m = IslandModel(), now = Date().timeIntervalSince1970
    func height(_ p: IslandPage, from tab: IslandPage? = nil) -> CGFloat { m.page = p; m.tab = tab ?? p.home ?? .main; return IslandMetrics.size(.expanded, m, notch: .zero, bar: 30).height }
    for n in 0...4 {
        m.sessions = (0..<n).map { session("\($0)", "busy", at: now) }
        for p in [IslandPage.power, .scan, .awake, .pomodoro, .memory, .cpu, .disk, .limits, .sessions] { check(height(p) >= height(p.home!), "\(p) no es más baja que la que la abre (\(n) sesiones)") }
        for t in [IslandPage.main, .mac, .time, .music] { check(height(.profiles, from: t) >= height(t), "los perfiles, desde \(t)") }
    }
    check(IslandTool.allCases.allSatisfy { $0.page.isTab } && Dictionary(grouping: IslandTool.defaults, by: \.page).values.allSatisfy { $0.count == 4 }, "cuatro botones en cada página")
    m.tab = .main
    check(m.tabs == [.main, .mac, .time], "sin música no hay página de música")
    m.prefs.simple = false
    m.sessions = [session("1", "busy", at: now)]
    let flat = IslandMetrics.closedWidth(m, notch: 0), notched = IslandMetrics.closedWidth(m, notch: 185)
    check(flat == 44 + 3 * 50 + 3 * IslandMetrics.between + 2 * IslandMetrics.edge, "sin notch mide lo que muestra: \(flat)")
    check(notched == 185 + 2 * (50 + 50 + 2 * IslandMetrics.between + IslandMetrics.edge), "con notch, los dos lados iguales: \(notched)")
    let quiet = height(.main)
    m.media = MediaTrack(title: "a", artist: "b")
    check(IslandMetrics.closedWidth(m, notch: 0) == flat + 60 && IslandMetrics.closedWidth(m, notch: 185) == notched + 60, "lo que suena ocupa un sitio a cada lado")
    check(height(.main) == quiet && m.tabs.last == .music, "y al abrirla, una página, sin mover lo demás")
    m.media = nil
    m.pomodoro = Pomodoro(Pomodoro.plans[0])
    check(IslandMetrics.closedWidth(m, notch: 0) == flat + IslandMetrics.pomodoroCell + IslandMetrics.between, "el pomodoro ocupa su sitio")
    m.prefs.tools = []
    check(m.tools == [.pomodoro], "y siempre hay un botón para quitarlo")
    m.pomodoro = nil; m.prefs.tools = IslandTool.defaults
    m.call = IslandCall(app: "Zoom", muted: nil)
    check(IslandMetrics.closedWidth(m, notch: 0) == flat + IslandMetrics.micCell + IslandMetrics.between && !m.tools.contains(.mic), "una llamada también, y sin nada que silenciar no hay botón")
    m.call = nil; m.meanwhile = (0..<20).map { i in IslandPeek(icon: "x", color: .red, title: "\(i)", detail: "", button: "Ver") {} }
    check(height(.meanwhile) >= height(.main), "la lista de lo guardado tampoco es más baja"); m.meanwhile = []
    m.prefs.left = []; m.prefs.right = []
    check(IslandMetrics.closedWidth(m, notch: 185) == 185, "sin medidores solo queda el notch")
    simpleTests(m, now)
    let g = IslandGeometry(screen: CGRect(x: 0, y: 0, width: 1000, height: 800), notch: .zero, barHeight: 30)
    let big = CGSize(width: 560, height: 300), small = CGSize(width: 560, height: 200)
    check(IslandMetrics.steady(small, now: big, g, pointer: CGPoint(x: 500, y: 520)) == big, "no encoge si el puntero quedaría fuera")
    check(IslandMetrics.steady(small, now: big, g, pointer: CGPoint(x: 500, y: 700)) == small, "encoge si el puntero sigue dentro")
    check(IslandMetrics.steady(big, now: small, g, pointer: CGPoint(x: 500, y: 700)) == big, "crece siempre")
    check(IslandGeometry.holds(g.rect(small), CGPoint(x: 500, y: 800)), "pegado al borde de arriba, el puntero está en la isla")
    check(!IslandGeometry.holds(g.rect(small), CGPoint(x: 500, y: 590)) && !IslandGeometry.holds(g.rect(small), CGPoint(x: 100, y: 800)), "debajo o al lado, no")
}

/// The closed island of one thing at a time.
@MainActor func simpleTests(_ m: IslandModel, _ now: Double) {
    func rank(_ t: (IslandWing, Level)? = nil, waiting: Bool = false, sessions: Bool = true, pomodoro: Bool = false, playing: Bool? = nil, call: Bool = false) -> [IslandActivity] {
        IslandActivity.rank(trouble: t.map { (wing: $0.0, level: $0.1) }, waiting: waiting, sessions: sessions, pomodoro: pomodoro, playing: playing, call: call)
    }
    check(rank() == [.sessions] && rank(sessions: false).isEmpty, "en reposo, solo las sesiones")
    check(rank(playing: true) == [.media, .sessions] && rank(playing: false) == [.sessions, .media], "lo que suena ocupa el sitio; en pausa, no")
    check(rank(pomodoro: true, playing: true, call: true) == [.pomodoro, .media, .sessions, .mic], "y lo demás, al lado")
    check(rank(waiting: true, pomodoro: true, playing: true).first == .sessions && rank((.disk, .danger), waiting: true) == [.gauge(.disk), .sessions], "quien te espera pasa delante, menos de lo crítico")
    check(rank((.memory, .busy)) == [.sessions, .gauge(.memory)], "un problema que puede esperar sale al lado")
    func t(_ m: Level, _ d: Level, _ c: Bool = false, _ b: Bool = false) -> IslandWing? { IslandActivity.trouble(mem: m, disk: d, cpuBusy: c, lowBattery: b)?.wing }
    check(t(.ok, .ok) == nil && t(.ok, .busy) == nil && t(.danger, .danger) == .disk && t(.busy, .busy, true) == .memory && t(.ok, .ok, true, true) == .cpu && t(.ok, .ok, false, true) == .battery, "un medidor solo si algo va mal; el disco bajo pero estable no cuenta")
    check([IslandActivity.sessions, .pomodoro, .media, .gauge(.cpu)].map(\.page) == [.main, .pomodoro, .music, .mac], "se abre en lo que enseña")
    m.prefs = IslandPrefs(); m.sessions = [session("1", "busy", at: now)]
    let quiet = LiveStats.shared.trouble == nil          // the real figures of this Mac: before its first reading, none
    if quiet { check(IslandMetrics.closedWidth(m, notch: 185) == 185 + 2 * (16 + 11 + IslandMetrics.edge + IslandMetrics.between) && IslandMetrics.closedWidth(m, notch: 0) == 16 + 16 + 11 + IslandMetrics.between + 2 * IslandMetrics.edge, "mide lo que esa cosa, con el que corre") }
    check(PixelRunner.frames.count == 4 && Set(PixelRunner.drawing).count == 4, "los cuatro pasos del que corre están bien dibujados")
    m.sessions = []; if quiet { check(IslandMetrics.closedWidth(m, notch: 185) == 185 && IslandMetrics.closedWidth(m, notch: 0) == 44, "sin nada, solo el notch; sin notch, una cara") }
    m.peek = IslandPeek(icon: "x", color: .red, title: "a", detail: "b", button: "Ver") {}
    check(IslandMetrics.size(.peek, m, notch: .zero, bar: 26).height == 30 && IslandMetrics.size(.peek, m, notch: CGSize(width: 185, height: 32), bar: 32).height == 62, "un aviso es una línea")
    m.unfolded = true; defer { m.unfolded = false }
    check(IslandMetrics.size(.peek, m, notch: .zero, bar: 26).height == 64 && IslandMetrics.size(.peek, m, notch: CGSize(width: 185, height: 32), bar: 32).height == 90, "un aviso no deja una franja vacía donde no hay notch")
    m.peek = nil
}

func swipeTests() {
    var r = SwipeReader()
    func go(_ moves: [(Double, Double)]) -> [Swipe] { moves.enumerated().compactMap { r.add($1.0, $1.1, began: $0 == 0) } }
    check(go([(-10, 1), (-14, 2), (-16, 0), (-40, 0), (-40, 0)]) == [.left], "deslizar cuenta una vez")
    check(go([(20, 0), (20, 3)]) == [.right] && go([(0, -20), (3, -20)]) == [.up] && go([(1, 50)]) == [.down], "a cada lado")
    check(go([(30, 28), (30, 28)]).isEmpty && go([(5, 5)]).isEmpty, "en diagonal o muy poco, nada")
    check(go([(20, 0), (-20, 0), (-20, 0), (-20, 0)]) == [.left], "si se arrepiente, manda dónde acaba")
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
    // over an app in full screen the windows of this one open in the desktop behind; the layer of the Dock is on every desktop but those
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    guard all.contains(where: { $0[kCGWindowOwnerName as String] as? String == "Dock" && $0[kCGWindowLayer as String] as? Int == 20 }) else {
        return print("Aviso: hay una app en pantalla completa, o el Mac está bloqueado; no se prueba que la ventana pase al frente")
    }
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
    check(n?.simple == false && base.applying(["simple": false])?.simple == false && base.applying(["left": ["disk"], "simple": true])?.simple == true, "elegir los lados enseña los medidores")
    check(base.changes(to: n!).count == 4, "explica cada cambio: \(base.changes(to: n!))")
    for bad: [String: Any] in [["left": ["gpu"]], ["left": ["cpu", "cpu"]], ["faces": ["a", "b", "c", "d", "e"]], ["faces": ["😺"]], ["enabled": 1], ["simple": 1], ["tools": ["time"]], ["shell": "x"], ["screen": "tv"]] {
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

/// How far from the middle of its window the black of the island is drawn right now, in points.
@MainActor func middle(_ w: NSWindow) -> CGFloat? {
    let v = w.contentView!, r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: r)
    let y = r.pixelsHigh / 20, on = (0..<r.pixelsWide).filter { (r.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.99 }
    guard let a = on.first, let b = on.last else { return nil }
    return (CGFloat(a + b + 1) - CGFloat(r.pixelsWide)) / 2 * v.bounds.width / CGFloat(r.pixelsWide)
}

/// Two fingers over the island, and the capsules beside it.
@MainActor func fingersTest(_ c: IslandController, _ spin: (Double) -> Void) {
    let s = c.surfaces[0], m = c.model, was = (m.sessions, m.media, m.pomodoro, m.call), live = LiveStats.shared
    live.given = { nil }; m.call = nil                   // neither the load of this Mac nor a call changes what is shown
    defer { live.given = nil; (m.sessions, m.media, m.pomodoro, m.call) = was; c.close(); spin(0.7) }
    (m.sessions, m.media, m.pomodoro) = ([session("f1", "waiting", at: Date().timeIntervalSince1970)], nil, nil); c.update()
    c.swipe(.up, on: s); c.swipe(.left, on: s); check(s.mode == .compact, "cerrada, a los lados y arriba no hacen nada")
    c.swipe(.down, on: s); spin(0.6); check(s.mode == .expanded && m.page == .main, "hacia abajo se abre, en quien te espera")
    for p in m.tabs.dropFirst() { c.swipe(.left, on: s); check(m.page == p && m.forward, "a la izquierda, la página de al lado") }
    let last = m.page; c.swipe(.left, on: s); check(m.page == last, "en la última se queda")
    c.swipe(.right, on: s); check(m.page == m.tabs[m.tabs.count - 2] && !m.forward, "a la derecha vuelve")
    c.open(IslandPage.memory); c.swipe(.left, on: s); check(m.page == .memory && m.tab == .mac, "dentro de un detalle no se cambia de página")
    c.swipe(.right, on: s); check(m.page == .mac, "a la derecha sale de él")
    c.swipe(.up, on: s); spin(0.7); check(s.mode == .compact && m.page == .main, "hacia arriba se cierra")
    c.show(IslandPeek(icon: "bell", color: .blue, title: "prueba", detail: "", button: "Ver") { check(false, "deslizar un aviso no lo abre") }, seconds: 20); spin(0.3)
    if let on = c.surfaces.first(where: { $0.mode == .peek }) { c.swipe(.up, on: on); spin(0.7); check(m.peek == nil && on.mode == .compact, "un aviso se quita hacia arriba") } else { check(false, "el aviso no salió") }
    guard m.prefs.simple else { return }
    m.pomodoro = Pomodoro(Pomodoro.plans[0]); c.update(); spin(0.2)
    check(s.beside == [.pomodoro], "el pomodoro, en una cápsula al lado: \(s.beside)")
    live.given = { (.memory, .busy) }; c.update(); check(s.beside == [.pomodoro, .gauge(.memory)], "y lo que va mal en el Mac, en otra: \(s.beside)")
    live.given = { nil }; c.update()
    check(s.capsules.shown, "y se ve")
    c.open(.pomodoro, on: s, stay: true); spin(0.6)
    check(s.mode == .expanded && m.page == .pomodoro && s.beside.isEmpty, "la cápsula abre lo suyo")
    c.close(); spin(0.8); m.pomodoro = nil; c.update(); spin(0.8)
    check(!s.capsules.shown || !s.beside.isEmpty, "sin nada al lado, su ventana se va")
}

/// How many frames of the display the app is late for: what tells a smooth movement from one in jumps.
@MainActor final class Frames: NSObject {
    private let view: NSView
    private var link: CADisplayLink?, last = 0.0, gaps: [Double] = [], beat = 0.0
    init(_ v: NSView) { view = v }
    func start() { gaps = []; last = 0; link = view.displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common) }
    @objc private func tick(_ l: CADisplayLink) { let now = CACurrentMediaTime(); beat = l.duration; if last > 0 { gaps.append(now - last) }; last = now }
    func stop() -> String {
        link?.invalidate(); link = nil
        let late = gaps.filter { $0 > beat * 1.6 }
        return String(format: "%d fotogramas a %.0f Hz, %d tarde (%.1f %%), el peor %.0f ms", gaps.count, beat > 0 ? 1 / beat : 0, late.count, Double(late.count) / Double(max(1, gaps.count)) * 100, (gaps.max() ?? 0) * 1000)
    }
}

/// What the island costs at rest and open on each page, with this Mac's real sessions: in % of a core, over a few seconds.
@MainActor func costOfIsland() {
    UserDefaults.standard.register(defaults: ["islandEnabled": true, "islandAlways": true, "islandHover": false, "aiMode": "off", Quiet.callKey: false])
    let c = IslandController.shared
    c.start(store: Store.shared)
    c.surfaces.forEach { $0.panel?.alphaValue = 0.02 }
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func cpu() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
    // --cost film <folder>: opening, turning and closing, frame by frame
    if CommandLine.arguments.contains("film") {
        let s = c.surfaces[0], v = s.panel!.contentView!, t0 = Date().timeIntervalSince1970
        spin(2); c.model.sessions = [session("a", "waiting", at: t0 - 660), session("b", "busy", at: t0 - 180), session("c", "busy", at: t0 - 20)]; c.update(); spin(0.8)
        func film(_ name: String, _ v: NSView, _ go: () -> Void) {
            let start = Date(); go()
            for ms in [30, 80, 130, 200, 300, 600] {
                spin(max(0.001, start.addingTimeInterval(Double(ms) / 1000).timeIntervalSinceNow))
                let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments.last! + String(format: "/%@-%03d.png", name, ms)))
            }
        }
        film("1abrir", v) { c.tapBar(s) }; film("2pasar", v) { c.turn(1) }; film("3cerrar", v) { c.close() }
        c.show(IslandPeek(icon: "bubble.left.fill", color: .blue, title: "mac-care espera tu respuesta", detail: "Te hizo una pregunta", button: "Ir") {}); if let on = c.surfaces.first(where: { $0.mode == .peek }) { film("4aviso", on.panel!.contentView!) {} }; c.dismissPeek(); spin(0.7); return
    }
    // --cost turns: only this, to look at it with `sample`
    if CommandLine.arguments.contains("turns") {
        spin(2)
        let s = c.surfaces[0], f = Frames(s.panel!.contentView!)
        func smooth(_ name: String, _ times: Int, _ wait: Double, _ go: (Int) -> Void) {
            f.start(); let a = cpu(); for i in 0..<times { go(i); spin(wait) }
            print(String(format: "%@: %.0f ms de CPU cada vez; %@", name, (cpu() - a) / Double(times) * 1000, f.stop()))
        }
        smooth("Quieta", 1, 1) { _ in }
        smooth("Abrir y cerrar", 8, 0.7) { _ in c.tapBar(s) }
        c.tapBar(s); spin(1)
        smooth("Pasar de página", 20, 0.4) { c.turn($0 % 2 == 0 ? 1 : -1) }
        c.close(); spin(0.7); return
    }
    func measure(_ name: String, _ s: Double) { spin(1.5); let a = cpu(); spin(s); print(String(format: "%@: %.2f %%", name, (cpu() - a) / s * 100)) }
    spin(2)
    measure("Cerrada", 10)
    c.model.pomodoro = Pomodoro(Pomodoro.plans[0]); c.update()
    measure("Cerrada, con un pomodoro y una cápsula", 10)
    c.model.pomodoro = nil; c.update()
    c.tapBar(c.surfaces[0])
    for (p, name) in [(IslandPage.main, "Sesiones"), (.mac, "Mac"), (.time, "Tu tiempo")] { c.open(p); measure("Abierta, " + name, 8) }
    let a = cpu(); for i in 0..<20 { c.turn(i % 2 == 0 ? -1 : 1); spin(0.4) }
    print(String(format: "Pasar de página: %.0f ms de CPU cada vez", (cpu() - a) / 20 * 1000))
    c.close(); spin(0.7)
}

/// An island with its capsules, over a gray background.
@MainActor func islandPicture(_ s: IslandSurface, _ store: Store) -> some View {
    let c = IslandController.shared, wide = s.size.width + (s.beside.isEmpty ? 40 : 640)
    return ZStack(alignment: .top) {
        CapsuleRow(surface: s, model: c.model, controller: c).frame(width: wide / 2, height: s.geo.barHeight).offset(x: wide / 4)
        IslandRoot(surface: s, model: c.model, controller: c, store: store).frame(width: s.size.width, height: s.size.height)
    }
    .frame(width: wide, height: s.size.height + 20, alignment: .top).background(Color(white: 0.55))
}

@MainActor func pictures(_ dir: String) {
    let c = IslandController.shared, m = c.model, store = Store.shared
    m.prefs.enabled = true
    func shot(_ name: String, notch: CGSize, _ mode: IslandMode) {
        m.tab = m.page.home ?? .main
        m.unfolded = mode == .peek && !name.hasSuffix("-linea"); defer { m.unfolded = false; if mode == .peek, !name.hasSuffix("-linea") { shot(name + "-linea", notch: notch, mode) } }
        let one = IslandSurface(notch: notch, bar: notch.height > 0 ? notch.height : 26, mode: mode, c)
        let v = islandPicture(one, store)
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
    m.prefs.simple = false; shot("2f-siempre-los-medidores", notch: notch, .compact)
    m.prefs.left = [.sessions, .network]; m.prefs.right = [.memory, .cpu, .disk]
    shot("2c-tres-por-lado", notch: notch, .compact)
    m.prefs.style = .icon; shot("2d-iconos", notch: .zero, .compact)
    m.prefs.style = .faceOnly; shot("2e-solo-caras", notch: .zero, .compact)
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    m.peek = IslandPeek(icon: "bubble.left.fill", color: .blue, title: "mac-care espera tu respuesta", detail: "Te hizo una pregunta", button: "Ir") {}
    shot("3-aviso", notch: notch, .peek)
    shot("3b-aviso-6k", notch: .zero, .peek)
    m.peek?.acts = true; shot("3c-aviso-con-boton", notch: notch, .peek)
    shot("4-abierta", notch: notch, .expanded)
    m.awakeUntil = Date().addingTimeInterval(2520)
    CleanEstimate.shared.set(CleanPlan(mb: 4812, items: 46, categories: [("caches", "Cachés de apps", 872), ("pkg", "Cachés de paquetes (npm, pnpm, Gradle, Homebrew)", 3940)]
        .map { CleanCategory(key: $0.0, label: $0.1, mb: $0.2, items: 3, examples: []) }))
    shot("4b-abierta-6k", notch: .zero, .expanded)
    m.page = .mac; shot("4c-mac", notch: notch, .expanded); m.page = .main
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
    for (name, used) in [("22a-tiempo-meses", Int.max), ("22b-tiempo-3-meses", 95), ("22d-tiempo-3-dias", 3), ("22e-tiempo-semana", 30), ("22f-tiempo-primer-dia", 1)] {
        var d = timeDays(ActiveGrid.weeks * 7, used: used)
        if used == 1 { d[d.count - 1] = timeDays(2).first! }
        ActiveTimeLog.shared.set(ActiveTime(on: true, gap_secs: 300, today: d.last!, days: d, total_secs: 0, average_secs: 15_600))
        m.page = .time; shot(name, notch: notch, .expanded)
    }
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
    shot("18a-suena", notch: notch, .compact); shot("18b-suena-6k", notch: .zero, .compact)
    m.page = .music; shot("18c-suena-abierta", notch: notch, .expanded)
    m.prefs.simple = false; m.prefs.left = []; m.prefs.right = []; shot("18d-solo-lo-que-suena", notch: .zero, .compact)
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    m.media = MediaTrack(title: "Radio en directo", artist: "", playing: false, app: "Spotify"); shot("18e-pausa-sin-caratula", notch: notch, .expanded)
    m.media?.bundle = "com.brave.Browser"; m.media?.app = "Brave Browser"; shot("19a-boton-video", notch: notch, .expanded); m.page = .main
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
    m.page = .mac; m.prefs.widgets = [.active, .memory, .uptime, .disk]; shot("22-tu-tiempo", notch: notch, .expanded); m.page = .main; m.prefs = IslandProfile.coding.preset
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
    newsPictures(shot, notch)
    askPictures { shot($0, notch: $1 ? notch : .zero, $2) }

    limitPictures { shot($0, notch: $1, $2) }
}

/// The account that matters on its card, the page with all of them, and the island opened with its shortcut.
@MainActor func limitPictures(_ shot: (String, CGSize, IslandMode) -> Void) {
    let m = IslandController.shared.model, store = Store.shared, notch = CGSize(width: 185, height: 32), now = Date().timeIntervalSince1970, was = store.full
    func set(_ checked: Double, _ five: Int = 91, eta: Double? = 2400) {
        let l = #"{"checked":\#(checked),"accounts":{"personal":{"loggedIn":true,"orgName":"Acme","windows":{"five_hour":{"used_pct":\#(five),"resets_at":\#(now + 7200),"eta":\#(eta.map { "\(now + $0)" } ?? "null")},"seven_day":{"used_pct":72,"resets_at":\#(now + 3 * 86400)}}},"work":{"loggedIn":true,"orgName":"Una Empresa Larga","windows":{"five_hour":{"used_pct":12,"resets_at":\#(now + 9000)},"seven_day":{"used_pct":34,"resets_at":\#(now + 5 * 86400)}}},"libre":{"loggedIn":true,"windows":{"five_hour":{"used_pct":88,"resets_at":\#(now - 60)},"seven_day":{"used_pct":3,"resets_at":\#(now + 2 * 86400)}}},"codex":{"loggedIn":false,"provider":"codex","status":"expired"}}}"#
        store.full = try? JSONDecoder().decode(FullSnapshot.self, from: Data(#"{"health":{"memory":{"pressure":"1","available_pct":50,"ram_gb":24,"compressor_mb":1},"disk_gb":{"free":100,"total":400},"cpu":{"load":[],"cores":8},"uptime_hours":1},"apps":[],"agents":{"sessions":[],"orphans":[],"claude":{},"accounts":{},"limits":\#(l)},"spend_by_day":[],"spend_day_account":[],"spend_by_project":[],"advice":[],"history":[],"alerts":[]}"#.utf8))
        check(store.full?.agents.limits != nil, "datos de límites para las imágenes")
    }
    m.prefs = IslandPrefs(); m.prefs.enabled = true; m.awakeUntil = nil
    m.sessions = [inAccount("1", "personal", "waiting"), inAccount("2", "personal", "busy"), inAccount("3", "personal"), inAccount("4", "work")]
    m.page = .mac; set(now); shot("23a-cuenta-que-importa", notch, .expanded)
    m.page = .limits; shot("23b-cuentas", notch, .expanded); m.page = .mac
    set(now - 2460); shot("23c-dato-viejo", .zero, .expanded)
    set(now, 100, eta: nil); shot("23d-agotada", notch, .expanded)
    m.page = .limits; set(now - 2460, 100, eta: nil); shot("23e-cuentas-agotada", .zero, .expanded); m.page = .main
    set(now); m.keyboard = true; m.selected = "2"; shot("24a-teclado", notch, .expanded)
    m.page = .awake; shot("24b-teclado-despierto", notch, .expanded); m.page = .main
    m.keyboard = false; m.selected = nil
    m.peek = IslandPeek(icon: "person.crop.circle.badge.checkmark", color: .green, title: "Cuenta personal: ya tiene cupo", detail: IslandController.roomText(.init(account: "personal", window: "five_hour", at: now), Array(m.sessions.prefix(3))), button: "Ver") {}
    shot("23f-ya-tiene-cupo", notch, .peek)
    m.peek = IslandPeek(icon: AlertCategory.limit.icon, color: Level.busy.color, title: "Cuenta personal: se agota ~vie 1 16:40", detail: "La cuenta work tiene margen (12%). Cuenta personal: 72% del límite de 5 horas. Se reinicia vie 1 18:00.", button: "Ver") {}
    shot("23g-se-va-a-agotar", notch, .peek); m.peek = nil
    store.full = was
}

/// The last `n` days up to 2026-12-30, with made-up hours.
func timeDays(_ n: Int, used: Int = .max) -> [ActiveTime.Day] {
    let end = DayFormat.read.date(from: "2026-12-30")!
    return (0..<n).reversed().map { i in
        let d = Calendar.current.date(byAdding: .day, value: -i, to: end)!, wd = Calendar.current.component(.weekday, from: d)
        let secs = i >= used ? 0 : (wd == 1 || wd == 7 ? (i % 3 == 0 ? 4000 : 0) : 3000 + (i * 7919) % 25000), at = d.timeIntervalSince1970 + 8 * 3600
        // seven stretches with pauses in between
        let part = Double(secs) / 7
        let spans: [[Double]] = secs == 0 ? [] : (0..<7).map { n in
            let start = at + Double(n) * (part + 600) + Double(n * n * 300)
            return [start, start + part]
        }
        return ActiveTime.Day(day: DayFormat.read.string(from: d), secs: secs, first: spans.first?[0], last: spans.last?[1], spans: spans)
    }
}

/// The cards to answer Claude, as a notice and as a page.
@MainActor func askPictures(_ shot: (String, Bool, IslandMode) -> Void) {
    let c = AskCenter.shared, m = IslandController.shared.model, now = Date()
    let s = LiveSession(pid: 7, sessionId: "s1", cwd: "/x/netadmin", status: "waiting", waitingFor: "input needed", statusUpdatedAt: now.timeIntervalSince1970 * 1000, entrypoint: "cli", name: "Migrar los reportes")
    let b = LiveSession(pid: 8, sessionId: "s2", cwd: "/x/web", status: "busy", waitingFor: nil, statusUpdatedAt: now.timeIntervalSince1970 * 1000, entrypoint: "cli")
    let tells = c.tells; c.tells = { true }
    defer { c.forget(); c.tells = tells; m.peek = nil; m.page = .main }
    m.sessions = [s, b]; m.prefs.enabled = false
    func come(_ d: Data, _ who: LiveSession) -> AskItem { c.receive(AskHello(id: UUID().uuidString, input: String(decoding: d, as: UTF8.self)), claude: who.pid, sessions: [s, b], answer: { _ in }, hangUp: {})! }
    func notice(_ name: String, _ i: AskItem, _ notch: Bool = true) {
        m.peek = IslandPeek(icon: "", color: .waits, title: "", detail: "", button: "", kind: .waits, sessions: [(i.session, 0)], ask: i) {}
        shot(name, notch, .peek)
        m.peek = nil
    }
    func option(_ l: String, _ d: String) -> [String: Any] { ["label": l, "description": d] }
    let three: [String: Any] = ["questions": [
        ["question": "Los reportes viejos guardan el rango de fechas en la hoja, no en la base. ¿Cómo quieres que los migre sin romper los envíos que ya están programados para el lunes?", "header": "Migración", "multiSelect": false, "options": [
            option("Copiar y comparar (recomendado)", "Creo la tabla nueva, copio los datos y durante una semana comparo los dos resultados en cada envío. Es lo más lento, pero no toca nada de lo que hoy funciona."),
            option("Migrar de una vez", "Paso todo esta noche y dejo la hoja como respaldo. Si algo falla, se nota el lunes en los correos."), option("No migrar todavía", "Dejo escrito el plan y seguimos con lo demás.")]],
        ["question": "¿A quién aviso cuando termine?", "header": "Avisos", "multiSelect": true, "options": [option("Al equipo", "Un mensaje en el canal de siempre."), option("A los clientes", "Un correo por empresa."), option("A nadie", "Solo lo dejo en el registro.")]],
        ["question": "¿Borro la hoja al final?", "header": "Hoja", "multiSelect": false, "options": [option("Sí", "Va a la papelera."), option("No", "Se queda como está.")]]]]
    let q = come(hook("AskUserQuestion", three), s)
    notice("23a-pregunta", q); notice("23b-pregunta-6k", q, false)
    func now_(_ i: AskItem) { c.appeared(i, now: Date().addingTimeInterval(-1)) }
    now_(q); c.pick(0, q); notice("23c-elegida", q)      // drawing it starts its half a second again
    now_(q); c.move(1, q); now_(q); c.pick(0, q); c.pick(2, q)
    let agent = come(hook("Bash", ["command": "pnpm --filter web build && rsync -a --delete dist/ ~/Sites/web/", "description": "Compila la web y la copia"], session: "s2", more: ["agent_id": "a", "agent_type": "Explore", "cwd": "/Users/ana/Dev/web"]), b)
    notice("23d-varias", q)
    m.prefs.enabled = true
    shot("23e-abierta-contestar", true, .expanded)
    c.open(q); shot("23f-pagina", true, .expanded); m.page = .main
    notice("24a-permiso-subagente", agent)
    func permission(_ name: String, _ tool: String, _ i: [String: Any]) { notice(name, come(hook(tool, i, more: ["cwd": "/Users/ana/Dev/netadmin"]), s)) }
    m.prefs.enabled = false
    permission("24b-permiso-editar", "Edit", ["file_path": "/Users/ana/Dev/netadmin/src/lib/dates.ts", "old_string": "const zone = 'UTC'", "new_string": "const zone = company.timezone ?? 'America/Bogota'\nconst today = startOfDay(now(), zone)", "replace_all": true])
    permission("24c-permiso-invisible", "Bash", ["command": "rm -rf ./build\u{202E}gnp.x\u{200B}", "description": "Borra la carpeta de compilación"])
    permission("24f-permiso-espacios", "Bash", ["command": "ls ./build" + String(repeating: " ", count: 400) + "; rm -rf ~/Sites", "description": "Mira qué hay"])
    permission("24d-permiso-largo", "Bash", ["command": (1...60).map { "echo \"paso \($0): revisar la empresa y volver a calcular\"" }.joined(separator: "\n"), "description": "Recalcula todo"])
    let last = come(hook("Bash", ["command": "ls"]), s); now_(last); c.allow(last); notice("24e-permitido", last)
    m.prefs.enabled = true
}

/// Its section in Settings, with the accounts of this Mac (it only reads them).
@MainActor func askSettingsPicture(_ dir: String) {
    let size = CGSize(width: 640, height: 720), w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
    let v = NSHostingView(rootView: Form { AskSettings() }.formStyle(.grouped).scrollContentBackground(.hidden).background(Color(white: 0.15)).environment(\.colorScheme, .dark))
    w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: .darkAqua); w.contentView = v
    let end = Date().addingTimeInterval(5)
    if let root = ProcessInfo.processInfo.environment["MACMAN_ROOT"] { AskSetup.shared.root = root }
    while AskSetup.shared.text.isEmpty, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
    guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: r)
    try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/25-ajustes-contestar.png"))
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
    let w = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 1100, height: 2350), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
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
    // choosing a shortcut: one that is not taken, and the page with nothing going on is in the picture of the island
    HotKeys.shared.turnOn(.island); HotKeys.shared.record(.next); HotKeys.shared.recorded(KeyCombo(key: 8, modifiers: cmdKey))
    w.setContentSize(CGSize(width: 680, height: 260))
    let keys = NSHostingView(rootView: Form { SwiftUI.Section("Teclado") { KeyboardSettings() } }.formStyle(.grouped).frame(width: 680, height: 260))
    w.contentView = keys
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    if let r = keys.bitmapImageRepForCachingDisplay(in: keys.bounds) {
        keys.cacheDisplay(in: keys.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/ajustes-teclado.png"))
    }
    HotKeys.shared.stopRecording(); HotKeys.shared.set(nil, for: .island)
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

/// The main window as macOS puts it together, in both themes: `--app <folder>`. It is on screen for a few
/// seconds, behind the others; an app may take a picture of its own windows without any permission.
struct LookApp: App {
    static var dir = ""
    let chat = ChatStore(root: Store.shared.root), accounts = AccountsStore(), care = CareStore()
    var body: some Scene {
        Window("Macman", id: "main") {
            ContentView().environmentObject(Store.shared).environmentObject(chat).environmentObject(accounts).environmentObject(care)
                .task { await Self.take() }
        }
        .defaultSize(width: 1240, height: 780)
    }

    @MainActor static func take() async {
        typealias Take = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { exit(1) }
        let take = unsafeBitCast(f, to: Take.self)
        for _ in 0..<100 where Store.shared.health == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard let w = MainWindow.window else { print("sin ventana"); exit(1) }
        for (theme, name) in [(NSAppearance.Name.darkAqua, "oscuro"), (.aqua, "claro")] {
            NSApp.appearance = NSAppearance(named: theme)
            for s in [Section.home, .mymac, .settings] {
                Router.shared.section = s; Router.shared.settingsTab = .general; Router.shared.showChat = s == .home
                w.orderBack(nil); try? await Task.sleep(for: .seconds(1.2))
                guard let i = take(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() else { continue }      // this window alone
                let r = NSBitmapImageRep(cgImage: i)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/app-\(s)-\(name).png"))
                guard theme == .darkAqua, s == .settings else { continue }
                // the toolbar, the sidebar and the page, where there is nothing written
                for (x, y) in [(0.5, 0.012), (0.08, 0.8), (0.2, 0.5)] {
                    let c = r.colorAt(x: Int(Double(r.pixelsWide) * x), y: Int(Double(r.pixelsHigh) * y))
                    check((c?.brightnessComponent ?? 1) < 0.02, "de noche la ventana es negra en \(x), \(y): \(c?.brightnessComponent ?? -1)")
                }
            }
        }
        print(failures == 0 ? "Ventana: OK" : "Ventana: \(failures) fallos")
        exit(failures == 0 ? 0 : 1)
    }
}

/// The real window through every state (transparent, for a few seconds): sizes and position. It does NOT catch
/// the AppKit layout loop of a hosting view used as contentView (see IslandSurface.makePanel):
/// that one only shows in the real app, so after touching the window, open the built app.
@MainActor func windowTest() {
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    UserDefaults.standard.register(defaults: ["islandEnabled": true, "islandAlways": true, Quiet.callKey: false])      // whoever runs this may be in a call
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
        c.tapBar(one); spin(0.1)
        if one.mode == .expanded, let m = middle(w) { check(abs(m) < 3, "crece desde el notch, no desde un lado: \(m) puntos") }
        spin(0.6)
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
        c.tapBar(c.surfaces[0]); spin(0.3)
        c.show(IslandPeek(icon: "bell", color: .blue, title: "viejo", detail: "", button: "Ver", stillTrue: { false }) {})
        c.show(IslandPeek(icon: "bell", color: .blue, title: "largo", detail: "", button: "Ver") {}, seconds: 20)
        c.close(); spin(0.2); c.tapBar(c.surfaces[0]); spin(0.8)
        check(c.surfaces[0].mode == .expanded && c.model.peek == nil, "un aviso en espera no cierra la isla que se vuelve a abrir")
        c.close(); spin(0.9)
        check(c.model.peek?.title == "largo" && c.model.peek?.seconds == 20, "lo que ya no es cierto no sale, y cada aviso dura lo suyo")
        c.dismissPeek()
    }
    c.model.sessions = was; spin(0.7)
    c.model.dictationNote = "prueba"; c.update(); spin(0.7)
    check(modes().filter { $0 == .dictation }.count == 1, "el dictado sale en una sola pantalla")
    c.model.dictationNote = nil; c.update(); spin(0.7)
    check(modes().allSatisfy { $0 == .compact }, "vuelven a cerradas")
    fingersTest(c, spin)
    UserDefaults.standard.set("main", forKey: "islandScreen"); spin(0.8)
    check(modes().filter { $0 == .compact }.count == 1 && c.surfaces.first?.mode == .compact, "solo la principal si se elige así")
    UserDefaults.standard.removeObject(forKey: "islandScreen"); spin(0.8)
    check(modes().allSatisfy { $0 == .compact }, "y todas otra vez")
    noticeTests(spin)
    newsFlowTest(spin)
    replyTests()
    keyboardTest()
    c.surfaces.forEach { $0.panel?.orderOut(nil) }
}

func limits(_ json: String, checked: Double) -> Limits {
    Limits(checked: checked, accounts: try! JSONDecoder().decode([String: AccountLimit].self, from: Data(json.utf8)))
}
func inAccount(_ id: String, _ account: String, _ status: String = "idle") -> LiveSession { var s = session(id, status, at: 1); s.account = account; return s }

func limitTests() {
    let now = 1_798_664_400.0, soon = now + 2400, week = now + 3 * 86400
    let l = limits(#"{"personal":{"loggedIn":true,"windows":{"five_hour":{"used_pct":91,"resets_at":\#(now + 7200),"eta":\#(soon)},"seven_day":{"used_pct":40,"resets_at":\#(week)}}},"work":{"loggedIn":true,"windows":{"five_hour":{"used_pct":5,"resets_at":\#(now + 600)},"seven_day":{"used_pct":96,"resets_at":\#(week)}}},"libre":{"loggedIn":true,"windows":{"five_hour":{"used_pct":99,"resets_at":\#(now - 60)},"seven_day":{"used_pct":3,"resets_at":\#(week)}}},"copia":{"loggedIn":true,"same_as":"personal","windows":{"five_hour":{"used_pct":91,"resets_at":\#(now + 7200)}}},"vencida":{"loggedIn":false}}"#, checked: now)
    // which account
    let open = [inAccount("1", "personal"), inAccount("2", "copia"), inAccount("3", "libre")], rows = l.rows(open, now: now)
    check(Limits.matters(rows)?.key == "personal" && Limits.matters(rows)?.used == 91 && Limits.matters(rows)?.sessions == 2, "la más llena de las que tienen sesiones, y dos carpetas con el mismo inicio son una")
    check(Limits.matters(rows)?.next == .stops(soon), "si va a agotarse, cuándo")
    check(rows.map(\.key) == ["personal", "libre", "work", "vencida"], "la página: primero las que se usan: \(rows.map(\.key))")
    check(Limits.matters(l.rows([], now: now))?.key == "libre" && Limits.roomiest(rows)?.key == "libre", "sin sesiones, la que tiene más margen; una ventana ya reiniciada no cuenta")
    check(Limits.matters(l.rows([inAccount("4", "vencida")], now: now))?.key == "libre", "una cuenta sin datos no dice nada")
    check(Limits.matters(limits("{}", checked: now).rows(open, now: now)) == nil, "sin cuentas no hay tarjeta")
    let both = LimitRow(key: "a", windows: [.init(key: "five_hour", used: 100, resets: now + 60, eta: nil), .init(key: "seven_day", used: 100, resets: week, eta: nil)])
    check(both.next == .back(week), "si se agotaron las dos, vuelve con la última")
    check(LimitRow(key: "a", windows: [.init(key: "five_hour", used: 30, resets: soon, eta: nil), .init(key: "seven_day", used: 60, resets: week, eta: nil)]).next == .resets(week), "si no se agota, cuándo se reinicia la más llena")
    let hour = { (t: Double) in Date(timeIntervalSince1970: t).formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()).suffix(2) }
    check(LimitRow.Next.stops(soon).text(now: Date(timeIntervalSince1970: now)).hasPrefix("se agota ~") && LimitRow.Next.stops(soon).text(now: Date(timeIntervalSince1970: now)).hasSuffix(hour(soon)), "con su hora")
    check(LimitRow.Next.resets(week).text(now: Date(timeIntervalSince1970: now)).split(separator: " ").count == 4, "y con el día si no es hoy: \(LimitRow.Next.resets(week).text(now: Date(timeIntervalSince1970: now)))")
    check(l.age(now: now + 1500) == nil && l.age(now: now + 2460) == "hace 41 min", "la edad del dato, solo si pasa de media hora")
    let codex = MainActor.assumeIsolated { IslandController.codexSession(try! JSONDecoder().decode(Session.self, from: Data(#"{"pid":1,"session":"s","account":"codex","project":"p","status":"trabajando","age_s":1,"idle_s":1,"mem_mb":1,"cpu":0,"children":0,"children_mem_mb":0,"children_cpu":0,"tokens":0,"usd":0,"context_tokens":0,"provider":"codex"}"#.utf8)), now: Date()) }
    check(codex.account == "codex", "una sesión de Codex cuenta en su cuenta")

    // when it is announced
    func one(_ used: Int, _ resets: Double, week: Int = 10, _ checked: Double = now) -> Limits {
        limits(#"{"p":{"windows":{"five_hour":{"used_pct":\#(used),"resets_at":\#(resets)},"seven_day":{"used_pct":\#(week),"resets_at":\#(now + 5e5)}}}}"#, checked: checked)
    }
    var r = LimitResets()
    r.read(one(89, now + 600), now: now); check(r.next == nil, "por debajo del 90 % no se anuncia nada")
    r.read(one(95, now + 600), now: now); check(r.next == now + 600, "al 95 %, a la hora en que se reinicia")
    r.read(one(97, now + 603), now: now + 60); check(r.next == now + 603, "la misma ventana, leída otra vez, es una sola")
    check(r.due(one(97, now + 603), now: now + 300).isEmpty, "antes de su hora, nada")
    r.read(one(0, now + 19_000), now: now + 700); check(r.next == now + 603, "si el Mac dormía, el dato nuevo no la borra")
    check(r.due(one(0, now + 19_000), now: now + 700).map(\.topic) == ["limit-p-five_hour"] && r.next == nil, "se anuncia, con el tema del aviso que cierra")
    r.read(one(97, now + 720), now: now + 705); check(r.next == nil, "y una sola vez, aunque la hora baile unos segundos")
    r.read(one(93, now + 19_000), now: now + 9000); check(r.next == now + 19_000, "la ventana siguiente es otra")
    var stopped = LimitResets(); stopped.read(one(100, now + 600, week: 100), now: now)
    check(stopped.due(one(100, now + 600, week: 100), now: now + 601).isEmpty, "si la semana sigue agotada, no hay cupo que anunciar")
    let reset = LimitResets.Reset(account: "p", window: "five_hour", at: now)
    check(MainActor.assumeIsolated { IslandController.roomText(reset, []) == "Se reinició la ventana de 5 h" && IslandController.roomText(reset, (0..<5).map { inAccount("\($0)", "p") }) == "mac-care, mac-care, mac-care y 2 más · Se reinició la ventana de 5 h" }, "con las sesiones de esa cuenta")

    // closing the alert
    check(Limits.window(of: "limit-codex-mi-trabajo-five_hour")! == ("codex-mi-trabajo", "five_hour") && Limits.window(of: "limit-personal-semanal")! == ("personal", "seven_day") && Limits.window(of: "limit-x") == nil && Limits.window(of: "cpu-1") == nil, "de qué ventana hablaba")
    let kind = "limit-p-five_hour", told = now + 5
    check(!Limits.isOver(kind, since: told, one(95, now + 3600), now: now + 1800), "sigue abierto mientras dura la ventana")
    check(Limits.isOver(kind, since: told, one(95, now + 3600), now: now + 3601), "a su hora se cierra, sin esperar otra lectura")
    check(Limits.isOver(kind, since: told, one(4, now + 21_000, now + 4000), now: now + 4000), "una lectura posterior con cupo también lo cierra")
    check(!Limits.isOver(kind, since: told, one(4, now + 3600, now - 60), now: now + 60), "una anterior, no")
    let pace = { (eta: String, resets: Double) in limits(#"{"p":{"windows":{"five_hour":{"used_pct":72,"resets_at":\#(resets),"eta":\#(eta)}}}}"#, checked: now + 600) }
    check(!Limits.isOver(kind, since: told, pace("\(now + 1800)", now + 3600), now: now + 700), "avisado antes de llegar al 90 %, sigue abierto mientras lleve ese ritmo")
    check(Limits.isOver(kind, since: told, pace("null", now + 3600), now: now + 700), "y se cierra si ya no va a agotarse")
    check(Limits.isOver(kind, since: told, pace("\(now + 9000)", now + 18_700), now: now + 700), "o si lo que corre ya es la ventana siguiente")
    check(!Limits.isOver(kind, since: told, nil, now: now + 3600) && Limits.isOver(kind, since: told, nil, now: told + 5 * 3600), "sin datos, cuando seguro que acabó")
    check(!Limits.isOver("limit-p-seven_day", since: told, one(4, now + 60, week: 92, now + 4000), now: now + 6 * 3600), "el semanal no se cierra con el de 5 horas")
}

@MainActor func hotKeyTests() {
    let odd = KeyCombo(key: 80, modifiers: controlKey | optionKey | shiftKey | cmdKey)           // F19
    check(odd.stored == "control+option+shift+command+80" && KeyCombo(stored: odd.stored) == odd && odd.text == "⌃⌥⇧⌘F19" && odd.spoken == "Control Option Shift Command F19", "de atajo a texto y de vuelta: \(odd.stored) \(odd.text)")
    check(["", "control", "hyper+34", "control+999", "control+-1"].allSatisfy { KeyCombo(stored: $0) == nil }, "lo que no es un atajo no se inventa")
    let island = HotKeys.Action.island.standard, next = HotKeys.Action.next.standard
    check(island.text == "⌃⌥⌘" + (KeyCombo.letter(34) ?? "?") && KeyCombo(stored: island.stored) == island && island != next, "los que se ofrecen: \(island.text) \(next.text)")
    check(island.isAllowed && odd.isAllowed && KeyCombo(key: 49, modifiers: optionKey).isAllowed && KeyCombo(key: 105, modifiers: 0).isAllowed, "combinaciones que valen")
    check([KeyCombo(key: 8, modifiers: cmdKey), KeyCombo(key: 8, modifiers: controlKey), KeyCombo(key: 34, modifiers: optionKey | shiftKey), KeyCombo(key: 49, modifiers: 0), KeyCombo(key: 34, modifiers: 0)].allSatisfy { !$0.isAllowed }, "y las que quitarían ⌘C, ⌃C o una letra a todas las apps")
    if !KeyCombo(key: 48, modifiers: cmdKey).isMacOS { print("aviso: macOS no dice que ⌘Tab sea suyo") }

    let name = "mac-care-tests-keys", d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name); defer { d.removePersistentDomain(forName: name) }
    let k = HotKeys(d); var ran: [HotKeys.Action] = []
    k.pressed = { ran.append($0) }
    check(k.combos.isEmpty && k.hint(.next) == nil, "vienen quitados, y nadie los nombra")
    k.turnOn(.next); check(k.combos == [.next: next] && HotKeys(d).combos == [.next: next] && k.hint(.next)?.contains(next.text) == true && k.hint(.island) == nil, "un clic activa el que se ofrece, solo ese")
    k.set(next, for: .island); k.set(nil, for: .next); k.turnOn(.next)
    check(k.combos[.next] == nil && k.problems[.next]?.contains("ya es el atajo de") == true && k.hint(.next) == nil, "si lo tiene el otro, no se activa y lo dice")
    k.set(nil, for: .island); k.turnOn(.next)
    k.set(nil, for: .next); check(k.combos[.next] == nil && HotKeys(d).combos[.next] == nil, "y se quita")
    check(d.object(forKey: "islandKeyNext") == nil && d.object(forKey: "islandKeyOpen") == nil, "sin dejar nada guardado")

    // the real registration, with a combination that nobody uses. If something were left, registering again would fail
    HotKeys.real = true; defer { HotKeys.real = false }
    let odd2 = KeyCombo(key: 79, modifiers: odd.modifiers)
    k.apply(true); check(k.active == 0 && k.problems.isEmpty, "con la isla y sin elegir ninguno, no registra nada")
    k.set(odd, for: .island); k.set(odd2, for: .next)
    k.apply(true); check(k.problems.isEmpty, "se registran los dos: \(k.problems)")
    func free(_ c: KeyCombo) -> Bool {
        var ref: EventHotKeyRef?
        let ok = RegisterEventHotKey(UInt32(c.key), UInt32(c.modifiers), EventHotKeyID(signature: 1, id: 9), GetEventDispatcherTarget(), 0, &ref) == noErr
        if let ref { UnregisterEventHotKey(ref) }
        return ok
    }
    check(!free(odd) && !free(odd2), "y quedan ocupados")
    func press(_ id: UInt32, _ signature: OSType = 0x4D61_636D) {      // what macOS sends, without touching the keyboard
        var e: EventRef?, key = EventHotKeyID(signature: signature, id: id)
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &e)
        SetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &key)
        SendEventToEventTarget(e, GetEventDispatcherTarget()); ReleaseEvent(e)
    }
    press(1); press(2); press(7); press(1, 5)
    check(ran == [.island, .next], "cada uno hace lo suyo, y los de otros no son suyos: \(ran)")
    k.set(odd, for: .next)
    check(k.problems[.next]?.contains("ya está en uso") == true && k.problems[.island] == nil, "si está ocupado, lo dice: \(k.problems)")
    k.set(odd2, for: .next); check(k.problems.isEmpty, "y al elegir otro se quita")
    k.record(.island); check(k.recording == .island && free(odd) && free(odd2), "mientras se elige otro no hay ninguno puesto")
    k.recorded(KeyCombo(key: 8, modifiers: cmdKey)); check(k.recording == .island && k.problems[.island] != nil, "⌘C no se acepta, y dice por qué")
    k.recorded(odd2); check(k.recording == .island && k.problems[.island]?.contains("ya es el atajo de") == true, "ni el del otro")
    k.recorded(KeyCombo(key: 53, modifiers: 0)); check(k.recording == nil && k.combos[.island] == odd && !free(odd) && k.problems.isEmpty, "Esc lo deja como estaba")
    k.record(.island); k.recorded(KeyCombo(key: 51, modifiers: 0)); check(k.combos[.island] == nil && free(odd), "⌫ lo quita")
    k.set(odd, for: .island)
    for _ in 0..<20 { k.apply(false); k.apply(true) }
    check(k.problems.isEmpty, "se puede poner y quitar las veces que haga falta")
    k.apply(false); ran = []; press(1)
    check(free(odd) && free(odd2) && ran.isEmpty, "sin la isla no queda nada registrado")
}

func islandKeyTests() {
    check(IslandKey.read(126) == .up && IslandKey.read(125) == .down && IslandKey.read(36) == .go && IslandKey.read(53) == .close && IslandKey.read(123) == .back && IslandKey.read(124) == .forward, "las teclas de la isla")
    check(IslandKey.read(18) == .press(1) && IslandKey.read(21) == .press(4) && IslandKey.read(23) == .press(5) && IslandKey.read(83) == .press(1), "los números, también los del teclado numérico")
    check(IslandKey.read(36, repeated: true) == nil && IslandKey.read(18, repeated: true) == nil && IslandKey.read(125, repeated: true) == .down, "mantener Intro no pulsa lo siguiente")
    check(IslandKey.read(0) == .leave && IslandKey.read(49) == .leave && IslandKey.read(12, command: true) == .leave && IslandKey.read(48) == nil && IslandKey.read(105) == nil, "lo que era para la otra app la cierra")
    let w = [session("a", "waiting", at: 1), session("b", "waiting", at: 2), session("c", "waiting", at: 3)]
    MainActor.assumeIsolated {
        check(IslandController.next(w, after: nil)?.id == "a" && IslandController.next(w, after: "a")?.id == "b" && IslandController.next(w, after: "c")?.id == "a" && IslandController.next(w, after: "x")?.id == "a", "la siguiente que espera, y vuelta a empezar")
        check(IslandController.next([w[0]], after: "a")?.id == "a" && IslandController.next([], after: "a") == nil, "si solo hay una, esa")
    }
    check(QuietHoursNote.text("").contains("cualquier hora") && QuietHoursNote.text("22-8") == "De 22:00 a 8:00 no avisan, aunque una sesión te pregunte algo." && QuietHoursNote.text("0-24").contains("no avisan nunca"), "las horas de silencio, donde importan")
}

/// The island opened with its shortcut, without taking the user's keyboard.
@MainActor func keyboardTest() {
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    let c = IslandController.shared, m = c.model, was = m.sessions, t = Date().timeIntervalSince1970
    func open() -> Bool { c.surfaces.filter { $0.mode == .expanded }.count == 1 }
    m.sessions = [session("a", "waiting", at: t - 90), session("b", "busy", at: t)] + (0..<4).map { session("z\($0)", "idle", at: t - 60 - Double($0)) }
    c.toggleByKey(); spin(0.4)
    check(open() && m.keyboard && m.selected == "a", "el atajo la abre en una pantalla, con la primera elegida")
    c.key(.down); check(m.selected == "b", "↓ baja")
    c.key(.up); c.key(.up); check(m.selected == "a", "↑ sube, y arriba se queda")
    m.sessions[1] = session("b", "idle", at: t); m.sessions[3] = session("z1", "waiting", at: t - 500)
    check(m.rows.first?.sessionId == "a", "con el teclado tampoco cambian de sitio")
    for _ in 0..<4 { c.key(.down) }
    check(m.page == .sessions && m.selected == m.ordered[4].sessionId, "tras la última, la página con todas: \(m.selected ?? "-")")
    c.key(.back); check(m.page == .main && m.selected != nil && m.selected == m.rows.first?.sessionId && open(), "← vuelve")
    c.key(.go); check(m.lost != nil && m.lost == m.selected && open(), "Intro va a ella; si no hay ventana, lo dice")
    c.key(.press(9)); check(open() && m.page == .main, "un número sin botón no hace nada")
    c.key(.back); check(m.page == .main, "a la izquierda de la primera no hay nada")
    c.key(.forward); check(m.page == .mac && open(), "→ pasa de página"); c.key(.press(m.tools(on: .mac).firstIndex(of: .power)! + 1)); check(m.page == .power, "y allí los números son los suyos")
    c.key(.forward); check(m.page == .power, "dentro de una página, → no lleva a ningún lado"); c.key(.back); check(m.page == .mac, "← vuelve a la que la abrió"); c.key(.back); check(m.page == .main && m.selected != nil, "y ← a las sesiones, con una elegida")
    let awake = m.tools(on: .main).firstIndex(of: .awake)!
    c.key(.press(awake + 1)); check(m.page == .awake, "un número pulsa su botón")
    c.key(.close); spin(0.6); check(!open() && !m.keyboard && m.selected == nil, "Esc la cierra")
    c.toggleByKey(); c.key(.leave); check(!open() && !m.keyboard, "y también escribir algo que era para la otra app")
    c.toggleByKey(); spin(0.4); c.toggleByKey(); check(!open() && !m.keyboard, "el atajo otra vez la cierra")
    spin(0.7)
    m.sessions = [session("b", "busy", at: t)]
    c.goToNextWaiting(); check(m.peek?.title == "Ninguna sesión te espera" && m.peek?.detail == "1 trabajando" && m.peek?.seconds == 3, "sin ninguna esperando, lo dice un momento")
    c.dismissPeek()
    c.toggleByKey(); c.goToNextWaiting(); check(!open() && m.peek?.title == "Ninguna sesión te espera", "también con la isla abierta")
    c.dismissPeek()
    // an account that has room again
    let now = Date().timeIntervalSince1970, l = limits(#"{"personal":{"windows":{"five_hour":{"used_pct":97,"resets_at":\#(now - 1)}}}}"#, checked: now)
    if !IslandController.quiet() {
        var told: IslandPeek?                 // transparent, this island may not count as seen: then it goes out as a notification
        c.unseen = { told = $0 }; defer { c.unseen = nil }
        c.roomAgain(.init(account: "personal", window: "five_hour", at: now), l)
        let p = m.peek ?? told
        check(p?.title == "Cuenta personal: ya tiene cupo" && p?.detail == "mac-care · Se reinició la ventana de 5 h" && p?.button == "Ir" && p?.note == "limit-personal-five_hour", "dice que ya hay cupo y para qué sesión: \(p?.detail ?? "-")")
        c.dismissPeek()
        // and by itself, at its time
        told = nil; LimitWatch.shared.margin = 0; defer { LimitWatch.shared.margin = 15 }
        LimitWatch.shared.read(limits(#"{"tres":{"windows":{"five_hour":{"used_pct":97,"resets_at":\#(Date().timeIntervalSince1970 + 0.6)}}}}"#, checked: now))
        check(m.peek == nil && told == nil, "antes de su hora no dice nada")
        for _ in 0..<30 where m.peek == nil && told == nil { spin(0.1) }
        check((m.peek ?? told)?.title == "Cuenta tres: ya tiene cupo" && (m.peek ?? told)?.button == "Ver", "y a su hora, sola")
        c.dismissPeek(); LimitWatch.shared.read(nil)
    }
    m.sessions = was; spin(0.7)
}

func activeTimeTests() {
    check([59, 720, 3600, 16800].map(fmtHours) == ["0 min", "12 min", "1 h 00 min", "4 h 40 min"], "el tiempo se lee en horas y minutos")
    let j = #"{"on":true,"gap_secs":300,"today":{"day":"2026-12-30","secs":0,"first":null,"last":null,"spans":[]},"days":[{"day":"2026-12-30","secs":60,"first":1.0,"last":61.0,"spans":[[1,61]]}],"total_secs":60,"average_secs":60,"since":1}"#
    let t = try? JSONDecoder().decode(ActiveTime.self, from: Data(j.utf8))
    check(t?.today.first == nil && t?.days.first?.spans == [[1, 61]], "la app entiende lo que manda activity.py")
    check([0, 599, 600, 7199, 7200, 14400, 21599, 21600, 50000].map { ActiveGrid.level(day: $0) } == [0, 0, 1, 1, 2, 3, 3, 4, 4], "cada verde es un tramo de horas")
    // Wednesday: with the week from Monday it is the third of its column; from Sunday, the fourth
    let days = timeDays(ActiveGrid.weeks * 7), last = (ActiveGrid.weeks - 1) * 7
    let monday = ActiveGrid.places(days, weekday: 4, first: 2), sunday = ActiveGrid.places(days, weekday: 4, first: 1)
    check(monday.count == 182 && monday[last + 2]?.day == "2026-12-30" && monday[last]?.day == "2026-12-28" && monday[last + 3] == nil && monday[0] != nil, "hoy cae en su día de la semana")
    check(sunday[last + 3]?.day == "2026-12-30" && sunday[last]?.day == "2026-12-27", "también si la semana empieza en domingo")
    check([1, 3, 4, 10, 11].map { ActiveGrid.places(Array(days.suffix($0)), weekday: 4, first: 2).count / 7 } == [1, 1, 2, 2, 3], "solo las semanas con datos")
    check(!ActiveGrid.byWeek(timeDays(182, used: 84)) && ActiveGrid.byWeek(timeDays(182, used: 90)), "por horas hasta tener unos tres meses")
    // by the hour: 8:30 to 10:15 and 10:45 to 11:00 one day, 13:00 to 13:20 another one
    func at(_ day: String, _ h: Double) -> Double { DayFormat.read.date(from: day)!.timeIntervalSince1970 + h * 3600 }
    func day(_ d: String, _ spans: [[Double]]) -> ActiveTime.Day { ActiveTime.Day(day: d, secs: Int(spans.reduce(0) { $0 + $1[1] - $1[0] }), first: spans.first?[0], last: spans.last?[1], spans: spans) }
    let h = ActiveGrid.hours([day("2026-12-27", [[at("2026-12-27", 3), at("2026-12-27", 3) + 60]]), day("2026-12-28", [[at("2026-12-28", 8.5), at("2026-12-28", 10.25)], [at("2026-12-28", 10.75), at("2026-12-28", 11)]]), day("2026-12-29", []),
                              day("2026-12-30", [[at("2026-12-30", 13), at("2026-12-30", 13) + 1200]])])
    check(h.days.map(\.day) == ["2026-12-28", "2026-12-29", "2026-12-30"], "empieza en el primer día de uso, y un día libre en medio se ve")
    check(h.days[0].pauses.count == 1 && h.days[0].pauseSecs == 1800 && h.days[1].pauses.isEmpty, "las pausas son lo que hay entre dos tramos")
    check(h.stretches.map(\.from) == [10.25, 8.5, 10.75, 13] && h.stretches.map(\.pause) == [true, false, false, false] && h.stretches[2].to == 11, "cada tramo a su hora")
    check(day("2026-12-30", [[at("2026-12-30", 0), at("2026-12-30", 0.5)], [at("2026-12-30", 7), at("2026-12-30", 24)]]).pauses.isEmpty, "dormir no es una pausa")
    check(ActiveGrid.hours([day("2026-12-29", [[at("2026-12-29", 23), at("2026-12-29", 24)]])]).stretches.first?.to == 24, "un tramo puede acabar a medianoche")
    check(h.first == 8 && h.count == 10, "de la primera hora a la última, sin quedarse en cuatro cuadros")
    check(ActiveGrid.hours([day("2026-12-30", [])]).days.count == 1, "sin nada todavía, el día de hoy")
    let q = Squares(rows: 3, cols: 10, levels: [Int?](repeating: 0, count: 29) + [nil], left: 50, right: 72), size = CGSize(width: 520, height: 150)
    check((0..<29).allSatisfy { let b = q.box($0, size); return q.index(at: CGPoint(x: b.midX, y: b.midY), size) == $0 }, "el puntero encuentra su cuadro")
    check(q.index(at: .zero, size) == nil && q.index(at: CGPoint(x: 9000, y: 50), size) == nil && q.index(at: CGPoint(x: q.box(29, size).midX, y: q.box(29, size).midY), size) == nil, "y fuera no hay ninguno")
    var hq = q; hq.hours = h; hq.levels[29] = 0
    let use = hq.parts(h.stretches[1], size), rest = hq.parts(h.stretches[0], size)
    check(use.count == 3 && abs(use[0].width - hq.box(0, size).width / 2) < 0.01 && abs(use[1].width - hq.box(1, size).width) < 0.01 && rest.count == 1, "cada hora se llena con sus minutos")
    check(hq.hit(CGPoint(x: use[1].midX, y: use[1].midY), size) == .stretch(1) && hq.hit(CGPoint(x: rest[0].midX, y: rest[0].midY), size) == .stretch(0), "el puntero distingue el uso de la pausa")
    check(hq.hit(CGPoint(x: 5, y: use[1].midY), size) == .day(0) && hq.hit(CGPoint(x: hq.box(8, size).midX, y: use[1].midY), size) == nil && hq.hit(CGPoint(x: 5, y: 9000), size) == nil, "y sobre el nombre, el día entero")
    check(abs(q.box(9, size).maxX - 448) < 0.01 && q.box(20, size).maxY <= 150, "llena el sitio que tiene")
    check(IslandWidget.active.page == .time && IslandPage.time.isTab, "la cifra abre los cuadros, que son una página")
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


// MARK: not being interrupted: the pomodoro's count, its orders, what is held, calls

func pomodoroCountTests() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), name = "mac-care-tests-pomodoro", d = UserDefaults(suiteName: name)!
    func at(_ min: Double) -> Date { t0.addingTimeInterval(min * 60) }
    d.removePersistentDomain(forName: name)
    defer { d.removePersistentDomain(forName: name) }
    var p = Pomodoro(Pomodoro.plans[0], now: t0)
    check(p.next(running: true, at(0.1)) == nil && p.done == 0 && p.inSet == 0 && p.phase == .rest, "saltarlo a los 5 s no cuenta")
    p.next(running: true, at(1)); check(p.title == "Pomodoro 1", "y el siguiente sigue siendo el primero: \(p.title)")
    check(p.next(running: true, at(1 + 23)) == 23 && p.done == 1, "si falta poco (23 de 25), sí, con lo trabajado")
    p.next(running: true, at(30)); check(p.next(running: true, at(30 + 22)) == nil && p.done == 1, "a los 22 todavía no")
    // three more, with one skipped in between: the long break comes after the fourth finished one
    var now = 60.0
    for i in 2...4 { p.next(running: true, at(now)); now += 25; check(p.finish(at(now)) == 25 && p.done == i, "el \(i)") }
    check(p.phase == .longRest && p.inSet == 4, "el descanso largo, tras cuatro terminados")
    p.next(running: true, at(now)); check(p.inSet == 0 && p.round == 5, "y empieza otra vuelta")
    p.next(running: true, at(now + 1)); check(p.phase == .rest, "saltarse uno justo después no da otro descanso largo")
    var late = Pomodoro(Pomodoro.plans[0], now: t0)
    check(late.finish(at(90)) == nil && late.done == 0 && late.paused, "el que acaba con el Mac dormido no cuenta")

    // a restart
    Pomodoro.keep(Pomodoro(Pomodoro.plans[1], now: t0), d)
    check(Pomodoro.kept(d, now: at(49)) == Pomodoro(Pomodoro.plans[1], now: t0) && Pomodoro.kept(d, now: at(51)) == nil, "sigue tras reiniciar la app, si no acabó mientras")
    var held = Pomodoro(Pomodoro.plans[0], now: t0); held.pause(at(5)); Pomodoro.keep(held, d)
    check(Pomodoro.kept(d, now: at(60)) == held && Pomodoro.kept(d, now: at(200)) == nil, "en pausa también, salvo si quedó olvidado")
    Pomodoro.keep(nil, d); check(Pomodoro.kept(d) == nil, "al quitarlo no vuelve")
    d.set(Data(#"{"plan":{"focus":0,"rest":0,"longRest":0},"phase":"focus","done":0,"left":0}"#.utf8), forKey: "pomodoroNow"); check(Pomodoro.kept(d) == nil, "ni uno sin tiempo")

    // the user's own times
    check(Pomodoro.own(d) == Pomodoro.Plan(focus: 45, rest: 10, longRest: 30), "tus tiempos, de entrada")
    d.set(500, forKey: "pomodoroWork"); d.set(0, forKey: "pomodoroBreak")
    check(Pomodoro.own(d) == Pomodoro.Plan(focus: 120, rest: 1, longRest: 3), "dentro de sus límites")
    d.set(25, forKey: "pomodoroWork"); d.set(7, forKey: "pomodoroBreak")
    check(Pomodoro.plan(focus: 25, rest: nil, d).rest == 7 && Pomodoro.plan(focus: 50, rest: nil, d) == Pomodoro.plans[1] && Pomodoro.plan(focus: 40, rest: nil, d).rest == 8 && Pomodoro.plan(focus: 40, rest: 12, d).rest == 12, "el descanso de cada uno")

    // today
    let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12))!
    PomodoroDay.add(25, d, now: noon); check(PomodoroDay.today(d, now: noon).text == "Hoy: 1 pomodoro · 25 min", "uno hoy")
    PomodoroDay.add(50, d, now: noon.addingTimeInterval(3600)); check(PomodoroDay.today(d, now: noon).text == "Hoy: 2 pomodoros · 1 h 15 min", "dos: \(PomodoroDay.today(d, now: noon).text)")
    check(PomodoroDay.today(d, now: noon.addingTimeInterval(12.5 * 3600)).count == 0, "y mañana, cero")
}

func pomodoroVoiceTests() {
    func go(_ f: Int? = nil, _ r: Int? = nil) -> PomodoroOrder { .start(focus: f, rest: r) }
    let es: [(String, PomodoroOrder?)] = [
        ("Empieza un pomodoro", go()), ("Oye Macman, inicia un pomodoro, por favor", go()), ("Quiero empezar un pomodoro", go()), ("pon un pomodoro", go()), ("Un pomodoro", go()), ("Haz otro pomodoro", go()),
        ("Empieza un pomo doro", go()), ("Empieza un pomodoro ya", go()), ("Vamos a hacer un pomodoro", go()), ("Actívame el pomodoro", go()),
        ("Empieza un pomodoro de 40 minutos", go(40)), ("Pon un pomodoro de cuarenta y cinco minutos", go(45)), ("pomodoro de 25", go(25)), ("Pomodoro de cincuenta", go(50)), ("Empieza un pomodoro de una hora", go(60)),
        ("Empieza un pomodoro de hora y media", go(90)), ("Haz un pomodoro de media hora", go(30)), ("Empieza un pomodoro de 90 min", go(90)), ("Inicia un pomodoro de veinticinco minutos para revisar el código", go(25)), ("Empieza un pomodoro para estudiar", go()),
        ("Empieza un pomodoro de 40 minutos con 10 de descanso", go(40, 10)), ("Un pomodoro de 45 minutos y 15 minutos de descanso", go(45, 15)), ("pomodoro de 50 y 10 de descanso", go(50, 10)), ("Pomodoro de cuarenta y cinco con descansos de cinco", go(45, 5)),
        // said, and not clear or not possible: ask
        ("Empieza un pomodoro largo", .howLong), ("Empieza un pomodoro de unos minutos", .howLong), ("Pon un pomodoro de tres minutos", .howLong), ("Empieza un pomodoro de tres horas", .howLong), ("Empieza un pomodoro de dos", .howLong),
        ("Empieza un pomodoro un rato", .howLong), ("Empieza un pomodoro hasta las cinco", .howLong), ("Empieza un pomodoro con descansos largos", .howLong), ("Empieza un pomodoro con 10 de descanso", .howLong),
        ("Pausa el pomodoro", .pause), ("Pon el pomodoro en pausa", .pause), ("Para el pomodoro", .pause), ("Detén el pomodoro", .pause), ("Continúa el pomodoro", .resume), ("Sigue con el pomodoro", .resume), ("Reanuda el pomodoro", .resume), ("Quita la pausa del pomodoro", .resume),
        ("Salta el descanso", .skip), ("Sáltate el descanso largo", .skip), ("Termina el descanso", .skip), ("Empieza el siguiente pomodoro", .skip), ("Siguiente pomodoro", .skip),
        ("Termina el pomodoro", .stop), ("Cancela el pomodoro", .stop), ("Quita el pomodoro", .stop), ("Acaba con el pomodoro", .stop),
        ("¿Cuánto queda?", .left(named: false)), ("¿Cuánto tiempo queda?", .left(named: false)), ("Cuántos minutos me quedan", .left(named: false)), ("¿Cuánto le queda al pomodoro?", .left(named: true)), ("¿Cuánto falta para el descanso?", .left(named: true)), ("¿Cómo va el pomodoro?", .left(named: true)),
        ("¿Cuándo es el descanso?", .left(named: true)), ("¿Cuántos pomodoros llevo hoy?", .today), ("Cuántos pomodoros he hecho", .today),
        // only sound like it
        ("¿Qué es un pomodoro?", nil), ("¿Cómo funciona el pomodoro?", nil), ("¿Por qué se paró el pomodoro?", nil), ("Empieza dos pomodoros", nil), ("Haz un pomodoro en React", nil), ("Crea una app de pomodoros", nil), ("Crea un pomodoro con sonidos de lluvia", nil),
        ("No empieces el pomodoro", nil), ("Cuando termine el pomodoro apaga el Mac", nil), ("Empieza un pomodoro para mañana a las nueve", nil), ("¿Cuántos pomodoros hice ayer?", nil), ("Pausa", nil), ("Pausa la música", nil), ("Continúa", nil), ("Termina", nil), ("Sigue", nil),
        ("¿Cuánto me queda de Claude?", nil), ("¿Cuánto espacio queda?", nil), ("¿Cuánta batería queda?", nil), ("¿Cuánto falta para Navidad?", nil), ("Termina el proyecto del pomodoro", nil), ("Quiero descansar", nil), ("Dile a dovely que haga un pomodoro", nil), ("Pomodoro", nil), ("Abre el pomodoro", nil), ("Borra el pomodoro de la isla", nil),
    ]
    let en: [(String, PomodoroOrder?)] = [
        ("Start a pomodoro", go()), ("Hey Macman, start a pomodoro please", go()), ("Can you start a pomodoro timer", go()), ("a pomodoro", go()), ("Start another pomodoro now", go()), ("Let's do a pomodoro", go()), ("Start a pomo doro", go()),
        ("Start a 40 minute pomodoro", go(40)), ("Start a forty five minute pomodoro", go(45)), ("Start a pomodoro for 25 minutes", go(25)), ("Start a pomodoro of 50", go(50)), ("Start an hour long pomodoro", go(60)), ("Start a half hour pomodoro", go(30)), ("Set a pomodoro for an hour and a half", go(90)),
        ("Start a 45 minute pomodoro with a 10 minute break", go(45, 10)), ("Start a pomodoro of fifty minutes and ten minutes of rest", go(50, 10)), ("25 minute pomodoro", go(25)),
        ("Start a long pomodoro", .howLong), ("Start a pomodoro for a few minutes", .howLong), ("Start a two minute pomodoro", .howLong), ("Start a three hour pomodoro", .howLong), ("Start a pomodoro until five", .howLong), ("Start a pomodoro with long breaks", .howLong),
        ("Pause the pomodoro", .pause), ("Stop the pomodoro", .pause), ("Put the pomodoro on hold", .pause), ("Resume the pomodoro", .resume), ("Continue with the pomodoro", .resume), ("Skip the break", .skip), ("End the break", .skip), ("Start the next pomodoro", .skip), ("Next pomodoro", .skip),
        ("End the pomodoro", .stop), ("Cancel the pomodoro", .stop), ("Turn off the pomodoro", .stop),
        ("How much time is left?", .left(named: false)), ("How long is left?", .left(named: false)), ("How much longer?", .left(named: false)), ("How much time is left on the pomodoro?", .left(named: true)), ("How long until the break?", .left(named: true)), ("How's the pomodoro going?", .left(named: true)),
        ("How many pomodoros have I done today?", .today),
        ("What is a pomodoro?", nil), ("How does the pomodoro work?", nil), ("Start two pomodoros", nil), ("Build a pomodoro app in React", nil), ("Make a pomodoro with rain sounds", nil), ("Don't start the pomodoro", nil), ("When the pomodoro ends shut down the Mac", nil), ("Pause", nil), ("Pause the music", nil), ("Continue", nil),
        ("Start a pomodoro tomorrow at nine", nil), ("How much memory is left?", nil), ("How much of my Claude limit is left?", nil), ("How many pomodoros did I do yesterday?", nil), ("Open the pomodoro", nil), ("Pomodoro", nil), ("I need a break", nil), ("How long until Christmas?", nil), ("Restart the server", nil),
    ]
    for (language, list) in [("es", es), ("en", en)] {
        for (said, want) in list {
            let got = VoiceOrder.parse(said, language: language)
            if let want { check(got == .pomodoro(want), "«\(said)» → \(got), no \(want)") }
            else if case .pomodoro = got { check(false, "«\(said)» no es del pomodoro: \(got)") }
        }
        check(VoiceOrder.parse("Pomodoro", language: language) == .page(.pomodoro) && VoiceOrder.parse(language == "es" ? "Abre el pomodoro" : "Open the pomodoro", language: language) == .page(.pomodoro), "abre su página")
    }
}

/// Who has the microphone, when it is a call, and who muted what.
func callTests() {
    func user(_ path: String, _ bundle: String = "", _ devices: [UInt32] = [1]) -> MicReading.User { .init(path: path, bundle: bundle, devices: devices) }
    let slack = user("/Applications/Slack Prueba.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper", "com.tinyspeck.slackmacgap.helper")
    check(slack.caller?.name == "Slack Prueba" && slack.caller?.id == "com.tinyspeck.slackmacgap.helper", "un ayudante es su app: \(slack.caller.debugDescription)")
    check(user("/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU").caller?.name == "el navegador" && user("/usr/libexec/avconferenced").caller?.name == "FaceTime", "Safari y FaceTime graban desde un servicio")
    for (path, bundle) in [("/x/mac-care/Macman Dictado.app/Contents/MacOS/MacCareDictation", "io.github.gusplayer.mac-care.dictation"), ("/Applications/Wispr Flow.app/Contents/Resources/swift-helper", "com.electron.wispr-flow.accessibility-mac-app"),
                           ("/System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd", "com.apple.corespeechd"), ("/System/Library/CoreServices/Siri.app/Contents/MacOS/Siri", "com.apple.Siri"), ("/System/Applications/Siri AI.app/Contents/MacOS/Siri AI", "com.apple.siri.launcher"),
                           ("/Users/x/.local/share/claude/versions/2.1.0", ""), ("/opt/homebrew/bin/sox", ""), ("", "com.tinyspeck.slackmacgap")] {
        check(user(path, bundle).caller == nil, "no es una llamada: \(path)")
    }
    check(user("/Applications/Slack Prueba.app/Contents/MacOS/Slack", "com.tinyspeck.slackmacgap", []).caller == nil, "sin micrófono no es nadie")

    let t0 = Date(timeIntervalSince1970: 1_800_000_000), id = slack.caller!.id
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    func mic(_ id: UInt32, _ uid: String, running: Bool = true, real: Bool = true, muted: Bool? = false) -> MicReading.Device { .init(id: id, uid: uid, running: running, real: real, muted: muted) }
    typealias Change = CallLogic.Change
    let on = MicReading(users: [slack], devices: [mic(1, "a"), mic(2, "b", running: false)]), off = MicReading(users: [], devices: [mic(1, "a", running: false), mic(2, "b", running: false)])
    var l = CallLogic()
    check(l.look(on, at(0)).again == 3 && l.app == nil, "al principio puede ser un mensaje de voz")
    check(l.look(off, at(2)) == .init() && l.look(on, at(10)).again == 3 && l.app == nil, "y cada vez se cuenta desde cero")
    check(l.look(on, at(13)) == .init() && l.app?.name == "Slack Prueba" && l.muted == false, "a los 3 s es una llamada")
    check(l.look(off, at(20)).again == 5 && l.app != nil && l.look(on, at(22)).again == nil && l.app != nil, "si lo suelta un momento, sigue")
    check(l.look(off, at(30)).again == 5 && l.look(off, at(35)) == .init() && l.app == nil, "y a los 5 s acabó")
    check(l.look(on, ignoring: [id], at(50)) == .init(), "la que el usuario quitó no cuenta")

    // muted by Macman: given back at the end
    func inCall(_ r: MicReading) -> CallLogic { var l = CallLogic(); _ = l.look(r, at(0)); _ = l.look(r, at(3)); return l }
    let quiet = MicReading(users: [slack], devices: [mic(1, "a", muted: true), mic(2, "b", running: false)]), quietOff = MicReading(users: [], devices: [mic(1, "a", running: false, muted: true)])
    l = inCall(on)
    check(l.press(on) == [Change(device: 1, mute: true)] && l.muted == true && l.ours == ["a"], "silencia el micrófono de la llamada, no los demás")
    check(l.look(quiet, at(4)) == .init() && l.muted == true, "y lo dice")
    check(l.look(quietOff, at(10)).changes == [] && l.look(quietOff, at(16)).changes == [Change(device: 1, mute: false)] && l.ours == [], "al acabar la llamada, se vuelve a abrir")
    l = inCall(on); _ = l.press(on); _ = l.look(quiet, at(4))
    check(l.press(quiet) == [Change(device: 1, mute: false)] && l.ours == [] && l.muted == false, "y con el botón")
    l = inCall(on); _ = l.press(on); _ = l.look(quiet, at(4)); _ = l.look(on, at(5))
    check(l.muted == false && l.ours == [], "si se abre desde otro sitio, se nota y ya no es cosa de Macman")
    check(l.look(quiet, at(6)) == .init() && l.muted == true, "y si lo silencia otro, también se ve")
    _ = l.look(quietOff, at(10)); check(l.look(quietOff, at(16)).changes == [], "pero al acabar no se toca")
    l = inCall(on); _ = l.press(on)
    check(l.giveBack(quiet) == [Change(device: 1, mute: false)] && l.ours == [], "al cerrar Macman tampoco queda silenciado")
    // Macman was closed by force while it was muted
    l = CallLogic(ours: ["a"]); check(l.look(quietOff, at(0)).changes == [Change(device: 1, mute: false)], "si quedó silenciado de antes, se abre")
    l = CallLogic(ours: ["a", "z"]); _ = l.look(quiet, at(0)); _ = l.look(quiet, at(3))
    check(l.app != nil && l.muted == true && l.ours == ["a", "z"], "pero no en mitad de la llamada")
    _ = l.look(quietOff, at(4)); _ = l.look(quietOff, at(10)); check(l.ours == ["z"], "y el que no está conectado, cuando vuelva")
    // the call moves to another microphone
    let moved = user(slack.path, slack.bundle, [2]), both = [mic(1, "a", running: false, muted: true), mic(2, "b")]
    l = inCall(on); _ = l.press(on); _ = l.look(quiet, at(4))
    check(l.look(MicReading(users: [moved], devices: both), at(5)).changes == [Change(device: 2, mute: true)] && l.muted == true && l.ours == ["a", "b"], "si la llamada pasa a otro micrófono, sigue en silencio")
    l = inCall(on); _ = l.press(on); _ = l.look(quiet, at(4))
    _ = l.look(MicReading(users: [moved], devices: both), at(5))
    check(l.press(MicReading(users: [moved], devices: [both[0], mic(2, "b", muted: true)])) == [Change(device: 2, mute: false), Change(device: 1, mute: false)] && l.ours == [], "y al abrirlo se abren los dos: si vuelve al primero, se le oye")
    l = inCall(on); _ = l.press(on); _ = l.look(quiet, at(4))
    let o = l.look(MicReading(users: [moved], devices: [both[0], mic(2, "b", muted: nil)]), at(5))
    check(o.heard && o.changes.isEmpty && l.muted == nil, "y si ese no se puede silenciar, se avisa")
    // a microphone just muted can still say that it is open
    l = inCall(on); _ = l.press(on, at(4))
    check(l.look(on, at(4.15)).again.map { abs($0 - 0.85) < 0.01 } == true && l.muted == true && l.ours == ["a"], "una lectura vieja no lo da por abierto")
    _ = l.look(quiet, at(5.1)); _ = l.look(quietOff, at(60))
    check(l.look(quietOff, at(66)).changes == [Change(device: 1, mute: false)], "y al colgar se devuelve")
    l = inCall(on); _ = l.press(on, at(4)); let failed = l.look(on, at(5.1))
    check(failed.heard && l.muted == false && !failed.changes.contains { $0.mute }, "si no se dejó silenciar, se dice")
    l = inCall(on); _ = l.press(on, at(4)); _ = l.look(on, at(5.1)); _ = l.look(quietOff, at(10)); let late = l.look(quietOff, at(16))
    check(failed.changes == [Change(device: 1, mute: false)] || late.changes == [Change(device: 1, mute: false)], "y si obedeció tarde, no se queda silenciado: \(failed.changes) \(late.changes)")
    l = inCall(on); _ = l.press(on, at(4)); check(l.press(on, at(4.1)).first == Change(device: 1, mute: false) && l.muted == false, "pulsar dos veces seguidas lo abre")
    l = inCall(on); _ = l.press(on, at(4)); check(l.giveBack(on) == [Change(device: 1, mute: false)], "y si Macman se cierra justo entonces, también")
    // the app lets go of it for a while with the user muted: when it comes back they are heard
    l = inCall(on); _ = l.press(on, at(4)); _ = l.look(quiet, at(5.1)); _ = l.look(quietOff, at(10)); _ = l.look(quietOff, at(16))
    _ = l.look(on, at(17)); check(l.look(on, at(20)).heard && l.muted == false, "si la llamada vuelve, se avisa de que te oyen")
    _ = l.look(off, at(30)); _ = l.look(off, at(36)); _ = l.look(on, at(40)); check(!l.look(on, at(43)).heard, "una vez")
    l = inCall(on); _ = l.press(on, at(4)); _ = l.look(quiet, at(5.1)); _ = l.look(quietOff, at(10)); _ = l.look(quietOff, at(16)); _ = l.look(on, at(900)); check(!l.look(on, at(903)).heard, "mucho después es otra llamada")
    // which microphone it is, when the app uses one made by software
    let krisp = user(slack.path, slack.bundle, [9]), soft = mic(9, "k", real: false)
    l = inCall(MicReading(users: [krisp], devices: [soft, mic(1, "a"), mic(2, "b", running: false)]))
    check(l.press(MicReading(users: [krisp], devices: [soft, mic(1, "a"), mic(2, "b", running: false)])) == [Change(device: 1, mute: true)], "detrás de un micrófono virtual está el de verdad")
    check(inCall(MicReading(users: [slack], devices: [mic(1, "a", muted: nil)])).muted == nil && inCall(MicReading(users: [krisp], devices: [soft])).muted == nil, "sin nada que silenciar no hay botón")
    check(inCall(MicReading(users: [slack, user(slack.path, slack.bundle, [2])], devices: [mic(1, "a", muted: true), mic(2, "b", muted: nil)])).muted == nil, "ni se dice que estás en silencio si uno sigue abierto")
}

func heldTests() {
    func mac(_ title: String, _ note: String? = nil, over: Bool = false) -> IslandPeek { IslandPeek(icon: "bell", color: .blue, title: title, detail: "", button: "Ver", note: note, stillTrue: { !over }) {} }
    func ended(_ id: String) -> IslandPeek { IslandPeek(icon: "x", color: .green, title: id, detail: "", button: "Ir", kind: .finished, sessions: [(session(id, "idle", at: 1), 90)]) {} }
    var ask = mac("x"); ask.kind = .waits
    var urgent = mac("x"); urgent.insists = true
    check(!HeldNotices.waits(ask) && !HeldNotices.waits(urgent) && HeldNotices.waits(mac("x")) && HeldNotices.waits(ended("a")), "qué espera y qué no")
    var h = HeldNotices()
    h.add(ended("a")); h.add(mac("disco 1", "disk")); h.add(ended("b")); h.add(ended("a")); h.add(mac("disco 2", "disk")); h.add(mac("memoria", "mem", over: true))
    check(h.items.map(\.title) == ["b", "a", "disco 2", "memoria"], "de lo mismo, lo último: \(h.items.map(\.title))")
    let now = MainActor.assumeIsolated { HeldNotices.current(h.items, [session("a", "idle", at: 1), session("b", "busy", at: 2)]) }
    check(now.map(\.title) == ["a", "disco 2"], "lo que ya no importa no se cuenta")
    var all = mac("resumen"); all.inside = h.items
    var again = HeldNotices(); again.add(ended("c")); again.add(all)
    check(again.items.count == 5, "un resumen que no se llegó a ver se deshace en lo que llevaba")
    h.forget(["b"]); check(h.items.map(\.title) == ["a", "disco 2", "memoria"], "a la que ya fuiste no se anuncia")
    h.forgetFinished(); check(h.items.count == 2, "ni las que enseñó la isla abierta")
    check([(2, 1), (1, 0), (0, 3)].map { HeldNotices.text(sessions: $0.0, mac: $0.1) } == ["2 sesiones terminaron y 1 aviso del Mac", "1 sesión terminó", "3 avisos del Mac"], "el resumen")
}

/// The same with the real windows, after windowTest.
@MainActor func quietTests() {
    let c = IslandController.shared, m = c.model, say = SessionWatch.shared.onEvent
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    UserDefaults.standard.register(defaults: ["aiMode": "off"])
    defer { UserDefaults.standard.register(defaults: ["aiMode": "auto"]) }
    let day = PomodoroDay.today(), was = m.sessions, t = Date().timeIntervalSince1970, a = session("q1", "idle", at: t), b = session("q2", "idle", at: t), w = session("q3", "waiting", at: t)
    func mac(_ title: String, insists: Bool = false) -> IslandPeek { IslandPeek(icon: "bell", color: .blue, title: title, detail: "", button: "Ver", insists: insists) {} }
    defer { c.stopPomodoro(); PomodoroDay.keep(day); m.sessions = was; m.done = [:]; m.meanwhile = []; IslandHush.shared.held.clear(); m.peek = nil; c.close(); spin(0.6); c.surfaces.forEach { $0.panel?.orderOut(nil) } }
    guard !IslandController.quiet() else { return }
    m.sessions = [a, b, w]
    c.startPomodoro(Pomodoro.plans[0])
    check(c.hush && c.hushed && Pomodoro.kept() == m.pomodoro, "un pomodoro en marcha pide silencio, y queda guardado")
    say(.finished(a, busySeconds: 90)); say(.finished(b, busySeconds: 90)); c.show(mac("poco disco"))
    check(m.peek == nil && IslandHush.shared.held.items.count == 3, "lo que puede esperar, espera")
    say(.needsInput(w)); check(m.peek?.kind == .waits, "una sesión que te espera pasa"); c.dismissPeek()
    c.show(mac("crítico", insists: true)); check(m.peek?.title == "crítico", "y lo crítico"); c.dismissPeek()
    c.changePomodoro { $0.pause() }; spin(0.2)
    check(m.peek?.title == "Mientras tanto" && m.peek?.detail == "2 sesiones terminaron y 1 aviso del Mac", "al parar, todo junto: \(m.peek?.detail ?? "-")")
    let sum = m.peek; c.dismissPeek(); sum?.run(); spin(0.7)
    check(m.page == .meanwhile && c.isOpen && MeanwhilePage.rows(m).count == 3, "«Ver» los enseña uno a uno")
    c.close(); spin(0.7)
    c.changePomodoro { $0.resume() }
    var old = mac("de hace rato"); old.at = Date().addingTimeInterval(-1500)
    c.show(old); c.changePomodoro { $0.pause() }; c.show(mac("otro", insists: true)); spin(0.2); c.dismissPeek()
    check(m.peek?.title == "de hace rato", "uno solo sale como es, por viejo que sea y aunque haya otro delante: \(m.peek?.title ?? "-")"); c.dismissPeek()
    c.changePomodoro { $0.resume() }
    say(.finished(a, busySeconds: 90)); c.tapBar(c.surfaces[0]); spin(0.3); c.close(); spin(0.7); c.changePomodoro { $0.pause() }; spin(0.2)
    check(m.peek == nil, "lo que ya viste con la isla abierta no se repite")
    UserDefaults.standard.set(false, forKey: Quiet.focusKey); c.changePomodoro { $0.resume() }
    check(!c.hush, "se puede apagar"); UserDefaults.standard.removeObject(forKey: Quiet.focusKey)
    c.stopPomodoro(); spin(0.2)
    m.call = IslandCall(app: "Zoom", muted: false)
    c.show(mac("durante la llamada")); check(c.inCall && m.peek == nil, "una llamada también lo pide")
    c.offerMic(); check(m.tools.contains(.mic), "y trae su botón")
    m.call = nil; c.offerMic(); c.hushChanged(); spin(0.2)
    check(m.peek?.title == "durante la llamada" && !m.tools.contains(.mic), "al colgar sale el aviso y se va el botón"); c.dismissPeek()

    // what was written with the texts on does not come out with them off
    func set(_ key: String, _ on: Bool?) { if let on { UserDefaults.standard.set(on, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }; spin(0.1) }          // as Settings and the voice do
    func secret(_ s: LiveSession) { m.notes[s.sessionId] = SessionNote(since: s.statusUpdatedAt, tail: Lines.tail([Lines.prompt("x"), Lines.text("La clave es 1234.")])!, limit: 100_000); m.done[s.sessionId] = Date() }
    defer { set("islandEventText", nil); set("islandEventFinished", nil) }
    set("islandEventText", true); secret(a); secret(b)
    c.startPomodoro(Pomodoro.plans[0]); c.show(c.finished([(a, 90)]))
    check(IslandHush.shared.held.items.first?.text?.body == ["La clave es 1234."], "guardado con su texto")
    set("islandEventText", false); c.stopPomodoro(); spin(0.2)
    check(m.peek?.title == "mac-care terminó" && m.peek?.text == nil, "apagado mientras tanto, sale sin él: \(m.peek?.title ?? "-") \(m.peek?.text?.body ?? [])"); c.dismissPeek()
    set("islandEventText", true); c.startPomodoro(Pomodoro.plans[0]); c.show(c.finished([(a, 90)])); set("islandEventFinished", false); c.stopPomodoro(); spin(0.2)
    check(m.peek == nil, "y si ya no quieres esos avisos, no sale"); set("islandEventFinished", nil)
    c.show(c.finished([(a, 90)])); check(m.peek?.text != nil, "a la vista, con su texto")
    let first = m.peek?.id; set("islandEventText", false); check(first != nil && m.peek?.id == first && m.peek?.text == nil, "apagarlo lo quita del que está a la vista"); c.dismissPeek()
    set("islandEventText", nil)
    // two ended and one of them went on
    c.startPomodoro(Pomodoro.plans[0]); c.show(c.finished([(a, 90), (b, 90)])); m.sessions = [session("q1", "busy", at: t + 5), b, w]; c.stopPomodoro(); spin(0.2)
    check(m.peek?.sessions.count == 1 && m.peek?.title == "mac-care terminó", "de dos, la que sigue parada: \(m.peek?.title ?? "-")"); c.dismissPeek(); m.sessions = [a, b, w]
    // nobody should be heard without knowing
    say(.needsInput(w)); let waits = m.peek; c.heardAgain()
    check(m.peek?.title == "Te pueden oír", "que te oyen va antes que nada: \(m.peek?.title ?? "-")"); c.dismissPeek()
    check(m.peek?.id == waits?.id, "y luego lo que había"); c.heardAgain(); c.heardAgain(); c.dismissPeek(); check(m.peek?.id == waits?.id, "dicho dos veces, sale una"); c.dismissPeek(); m.notes = [:]; m.done = [:]

    // by voice
    func order(_ s: String) -> IslandReply? { c.order(s); return m.reply }
    check(order("pausa el pomodoro")?.text == "No hay ningún pomodoro en marcha." && order("cuánto queda")?.text.hasPrefix("No conozco") == true, "sin pomodoro")
    check(order("empieza un pomodoro de 40 minutos con 8 de descanso")?.actions.map(\.title) == ["Deshacer"] && m.pomodoro?.plan == Pomodoro.Plan(focus: 40, rest: 8), "empieza: \(m.reply?.text ?? "-")")
    check(order("cuánto queda")?.text.contains("quedan 40 min") == true, "cuánto queda: \(m.reply?.text ?? "-")")
    check(order("empieza un pomodoro de 25 minutos")?.actions.map(\.title) == ["Empezar otro"] && m.pomodoro?.plan.focus == 40, "no pisa el que hay sin preguntar")
    check(order("para el pomodoro")?.actions.map(\.title) == ["Continuar", "Terminar"] && m.pomodoro?.paused == true, "parar lo deja en pausa")
    _ = order("deshazlo"); check(m.pomodoro?.paused == false, "y se deshace")
    check(order("salta el descanso")?.text.hasPrefix("No estás en un descanso") == true && m.pomodoro?.phase == .focus, "no hay descanso que saltar")
    c.skipPhase(); _ = order("salta el descanso"); check(m.pomodoro?.working == true && m.pomodoro?.done == 0, "ahora sí")
    _ = order("termina el pomodoro"); check(m.pomodoro == nil && Pomodoro.kept() == nil, "terminar")
    _ = order("deshazlo"); check(m.pomodoro?.working == true, "y volver a tenerlo"); c.stopPomodoro()
    check(order("empieza un pomodoro largo")?.actions.count == 4 && m.pomodoro == nil, "un tiempo que no se entiende se pregunta")
    m.reply?.actions.first?.run(); check(m.pomodoro?.plan.focus == 15, "y el botón lo empieza")
    c.dismissReply()
}

@MainActor func focusPictures(_ dir: String) {
    let c = IslandController.shared, m = c.model, store = Store.shared, now = Date().timeIntervalSince1970, day = PomodoroDay.today()
    func save(_ v: some View, _ name: String) {
        let r = ImageRenderer(content: v); r.scale = 2
        if let i = r.cgImage { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
    }
    func shot(_ name: String, notch: CGSize = CGSize(width: 185, height: 32), _ mode: IslandMode) {
        m.unfolded = mode == .peek && !name.hasSuffix("-linea"); defer { m.unfolded = false; if mode == .peek, !name.hasSuffix("-linea") { shot(name + "-linea", notch: notch, mode) } }
        let one = IslandSurface(notch: notch, bar: notch.height > 0 ? notch.height : 26, mode: mode, c)
        save(islandPicture(one, store), name)
    }
    m.prefs = IslandPrefs(); m.prefs.enabled = true; m.page = .main; m.peek = nil; m.reply = nil; m.media = nil; m.awakeUntil = nil
    m.sessions = [session("1", "waiting", at: now - 700), session("2", "busy", at: now - 200)]
    PomodoroDay.keep(PomodoroDay(day: day.day)); m.page = .pomodoro; shot("30a-pomodoro-elegir", .expanded)
    PomodoroDay.keep(PomodoroDay(day: day.day, count: 3, minutes: 98)); shot("30b-pomodoro-elegir-hoy", .expanded)
    var p = Pomodoro(Pomodoro.Plan(focus: 120, rest: 60), now: Date().addingTimeInterval(-7200)); p.finish(); p.next(running: true); m.pomodoro = p
    shot("30c-pomodoro-hoy", .expanded); m.page = .main
    m.call = IslandCall(app: "Slack", muted: false); m.micOffered = true
    shot("31a-llamada-cerrada", .compact); shot("31b-llamada-cerrada-6k", notch: .zero, .compact); shot("31c-llamada-y-pomodoro-abierta", .expanded)
    m.prefs.tools = [.scan, .dictate, .ask, .awake, .clean, .closeIdle, .power]; m.call?.muted = true; shot("31l-nueve-botones", .expanded); m.prefs.tools = IslandTool.defaults
    m.pomodoro = nil; shot("31d-silenciado-cerrada", .compact); shot("31e-silenciado-6k", notch: .zero, .compact); shot("31f-silenciado-abierta", .expanded)
    let art = NSImage(size: CGSize(width: 90, height: 90), flipped: false) { r in NSGradient(starting: .systemPink, ending: .systemIndigo)!.draw(in: r, angle: 45); return true }
    m.media = MediaTrack(title: "a", artist: "b", app: "Spotify", art: art); m.pomodoro = p; shot("31g-todo-a-la-vez", .compact); m.prefs.left = []; m.prefs.right = []; shot("31h-sin-medidores", notch: .zero, .compact); m.media = nil; m.pomodoro = nil
    m.prefs = IslandProfile.meeting.preset; m.prefs.enabled = true; shot("31i-reunion-cerrada", .compact); shot("31j-reunion-abierta", .expanded)
    m.call = nil; m.micOffered = false; shot("31k-reunion-sin-llamada", .expanded)
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    m.sessions = [session("a", "idle", at: now - 900), LiveSession(pid: 1, sessionId: "b", cwd: "/x/web", status: "idle", waitingFor: nil, statusUpdatedAt: (now - 400) * 1000, entrypoint: nil, provider: .codex)]; m.done = ["a": Date(), "b": Date()]
    m.meanwhile = m.sessions.map { s in IslandPeek(icon: "x", color: .green, title: "", detail: "", button: "Ir", kind: .finished, sessions: [(s, 90)]) {} }
        + [IslandPeek(icon: "internaldrive", color: .orange, title: "Queda poco espacio en el disco", detail: "Quedan 21 GB de 494 GB. Lo que más creció hoy es la caché de Docker", button: "Ver") {}]
    m.peek = IslandPeek(icon: "tray.full.fill", color: .white, title: L("Mientras tanto"), detail: HeldNotices.text(sessions: 2, mac: 1), button: L("Ver")) {}
    shot("32a-mientras-tanto", .peek); m.peek = nil
    m.page = .meanwhile; shot("32b-mientras-tanto-lista", .expanded); m.page = .main
    c.set(nil)
    for (name, said) in [("33a-voz-empieza", "empieza un pomodoro de 40 minutos"), ("33b-voz-cuanto-queda", "cuánto queda"), ("33c-voz-pausa", "para el pomodoro")] { m.reply = nil; if case .pomodoro(let o) = VoiceOrder.parse(said) { m.reply = c.pomodoro(o, heard: said) }; shot(name, .reply) }
    c.stopPomodoro(); m.reply = c.pomodoro(.howLong, heard: "empieza un pomodoro largo"); shot("33d-voz-pregunta", .reply); m.reply = nil
    PomodoroDay.keep(day); m.done = [:]; m.meanwhile = []; m.sessions = []
    UserDefaults.standard.register(defaults: [Quiet.callKey: true]); defer { UserDefaults.standard.register(defaults: [Quiet.callKey: false]) }
    m.call = IslandCall(app: "Slack", muted: false)
    let w = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 620, height: 700), styleMask: [.titled], backing: .buffered, defer: false), v = NSHostingView(rootView: Form { FocusSettings() }.formStyle(.grouped))
    w.contentView = v; w.appearance = NSAppearance(named: .darkAqua)
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/34-ajustes-sin-interrupciones.png")) }
    m.call = nil
}

// MARK: what a session asks and did, from the end of its transcript. The lines are made up; only their shape is Claude Code's.

enum Lines {
    static func json(_ j: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: j, options: .withoutEscapingSlashes), as: UTF8.self) }
    static func assistant(_ block: [String: Any], tokens: Int = 90_000, stop: String = "end_turn", _ more: [String: Any] = [:]) -> String {
        json(["type": "assistant", "isSidechain": false, "message": ["model": "claude-opus-5-6", "role": "assistant", "stop_reason": stop, "content": [block],
                                                                     "usage": ["input_tokens": 10, "cache_read_input_tokens": tokens - 510, "cache_creation_input_tokens": 500, "output_tokens": 70]] as [String: Any]].merging(more) { _, b in b })
    }
    static func text(_ t: String, tokens: Int = 90_000) -> String { assistant(["type": "text", "text": t], tokens: tokens) }
    static func call(_ id: String, _ name: String, _ input: [String: Any], _ more: [String: Any] = [:]) -> String { assistant(["type": "tool_use", "id": id, "name": name, "input": input], stop: "tool_use", more) }
    static func prompt(_ t: String, _ more: [String: Any] = [:]) -> String { json(["type": "user", "message": ["role": "user", "content": t]].merging(more) { _, b in b }) }
    static func result(_ id: String, _ t: String = "ok") -> String { json(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": t]]]]) }
    static func error(_ kind: String, _ more: [String: Any] = [:]) -> String {
        json(["type": "assistant", "isApiErrorMessage": true, "error": kind, "message": ["model": "<synthetic>", "content": [["type": "text", "text": "API Error"]], "usage": ["input_tokens": 0]] as [String: Any]].merging(more) { _, b in b })
    }
    static let compacted = json(["type": "system", "subtype": "compact_boundary", "compactMetadata": ["trigger": "auto", "preTokens": 367_000]])
    static let after = [#"{"type":"last-prompt","sessionId":"x"}"#, #"{"type":"mode","mode":"normal"}"#, #"{"type":"system","subtype":"turn_duration","durationMs":1200}"#,
                        #"{"type":"api-request-blob","message":{"role":"assistant","content":[{"type":"tool_use","id":"blob","name":"Bash","input":{"command":"rm -rf no"}}]}}"#]
    static func tail(_ l: [String], whole: Bool = true) -> SessionTail? { SessionTail(Data((l + after).joined(separator: "\n").utf8), whole: whole) }
    static func options(_ o: [String]) -> [[String: Any]] { o.map { ["label": $0, "description": "d"] } }
}

func tailOfSessionTests() {
    typealias T = Lines
    let ask = T.call("q", "AskUserQuestion", ["questions": [["header": "Acceso", "question": "¿Con qué **proveedor** entra la gente?", "multiSelect": false, "options": T.options(["Google", "GitHub"])],
                                                            ["header": "b", "question": "¿Otra?", "options": T.options(["a", "b"])]]])
    let t = T.tail([T.prompt("haz el login"), T.text("Miro el proyecto."), ask])
    check(t?.ask("input needed") == .question(.init(header: "Acceso", text: "¿Con qué proveedor entra la gente?", options: ["Google", "GitHub"], count: 2)), "la pregunta abierta: \(String(describing: t?.ask("input needed")))")
    check(t?.said == nil && t?.context == 90_000 && t?.model == "claude-opus-5-6", "un texto antes de una llamada no es la respuesta; y el contexto suma lo mismo que agents.py")
    check(T.tail([T.prompt("a"), ask, T.result("q"), T.text("Listo.")])?.ask("input needed") == nil, "contestada, ya no está abierta")
    check(T.tail([T.prompt("a"), T.call("q", "AskUserQuestion", ["questions": "otro formato"])])?.ask("input needed") == nil, "una pregunta que no se entiende no se inventa")

    // permissions: only when it says so, and only the calls that may be asking
    let rm = T.call("1", "Bash", ["command": "rm -rf\u{202E} build\n\ttouch a", "description": "Borra lo compilado"])
    let p = T.tail([T.prompt("limpia"), rm])
    check(p?.ask("permission prompt") == .permission([.init(name: "Bash", what: "rm -rf build\ntouch a", note: "Borra lo compilado")]), "el comando, sin caracteres que lo disfracen: \(String(describing: p?.ask("permission prompt")))")
    check(p?.ask("input needed") == nil && p?.ask(nil) == nil, "un comando que solo corre no pide nada")
    let two = [T.prompt("x"), T.call("1", "Read", ["file_path": NSHomeDirectory() + "/a.txt"]), T.call("2", "Bash", ["command": "ls"]), T.call("3", "Agent", ["prompt": "x"])]
    if case .permission(let c)? = T.tail(two)?.ask("permission prompt") { check(c.map(\.what) == ["~/a.txt", "ls"], "si hay varias, todas menos los agentes, en orden: \(c.map(\.what))") } else { check(false, "varias llamadas") }
    if case .permission(let c)? = T.tail(two + [#"{"type":"call-started","toolUseId":"1"}"#])?.ask("permission prompt") { check(c.map(\.what) == ["ls"], "la que ya empezó no es la que pide") } else { check(false, "una empezada") }
    check(T.tail([T.prompt("x"), T.call("9", "Agent", ["prompt": "x"])])?.ask("permission prompt") == nil, "lo que pide un agente suyo está en otro archivo: el aviso de siempre")
    check(T.tail([T.prompt("x"), T.call("9", "Bash", ["command": "ls"], ["isSidechain": true]), T.text("hola")])?.ask("permission prompt") == nil, "lo de un agente no cuenta")
    check(T.tail([T.prompt("x"), T.call("p", "ExitPlanMode", ["plan": "# Plan\n\nCambiar el login. Después, las pruebas.\n- uno"])])?.ask("permission prompt") == .plan("Cambiar el login. Después, las pruebas. uno."), "un plan")

    // what it did
    let md = "## Resumen\n\nArreglé el **login** en `auth.ts` y [las pruebas](http://x) pasan. Subí el cambio.\n\n```swift\nlet x = 1\n```\n| a | b |\n|---|---|\n- uno"
    check(T.tail([T.prompt("a"), T.text(md)])?.said == "Arreglé el login en auth.ts y las pruebas pasan. Subí el cambio. uno.", "lo que hizo, sin markdown: \(T.tail([T.prompt("a"), T.text(md)])?.said ?? "-")")
    check(T.tail([T.prompt("a"), T.text("Listo.\n\nCorregido:\n1. El botón\n2. El color")])?.said == "Listo. Corregido: El botón. El color.", "una frase corta no basta: \(T.tail([T.prompt("a"), T.text("Listo.\n\nCorregido:\n1. El botón\n2. El color")])?.said ?? "-")")
    let long = String(repeating: "palabra ", count: 200)
    check((T.tail([T.prompt("a"), T.text(long)])?.said?.count ?? 0) <= 230 && T.tail([T.prompt("a"), T.text(long)])?.said?.hasSuffix("…") == true, "una frase enorme se corta")
    check(T.tail([T.prompt("a"), T.text("Hecho."), T.prompt("b")])?.said == nil, "lo de la vuelta anterior no es de esta")
    check(T.tail([T.prompt("a"), T.text("Hecho."), T.prompt("<command-name>/model</command-name>"), T.prompt("x", ["isMeta": true])])?.said == "Hecho.", "ni /model ni las notas internas son una vuelta")
    let cut = T.tail([T.prompt("a"), T.text("Voy."), T.prompt("[Request interrupted by user]")])
    check(cut?.interrupted == true && cut?.said == nil, "parado por el usuario")

    // how it ended
    let at = Date().addingTimeInterval(3600), limit = T.error("rate_limit", ["apiErrorStatus": 429, "quotaLimits": ["resetsAt": Int(at.timeIntervalSince1970)]])
    check(abs((T.tail([T.prompt("a"), T.text("Voy."), limit])?.failure?.resets ?? .distantPast).timeIntervalSince(at)) < 2, "sabe cuándo se reanuda")
    check(T.tail([T.prompt("a"), T.error("rate_limit")])?.failure == .limit(resets: nil) && SessionTail.Failure.server.resets == nil, "o que no se sabe")
    let now = Date(timeIntervalSince1970: 1_798_650_000)
    func limited(_ h: Int, _ m: Int = 0, days: Int = 0) -> String {
        let early = Calendar.current.date(bySettingHour: 0, minute: 5, second: 0, of: now)!, day = Calendar.current.date(byAdding: .day, value: days, to: early)!
        return SessionTail.Failure.limit(resets: Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: day)!).text(now: early)
    }
    check(limited(18).hasPrefix("límite de uso alcanzado, se reanuda a las ") && limited(1, 30).hasPrefix("límite de uso alcanzado, se reanuda a la "), "a qué hora: \(limited(18)); \(limited(1, 30))")
    check(limited(18, days: 2).contains("se reanuda el ") && limited(18, days: 2).contains(" a las "), "o qué día: \(limited(18, days: 2))")
    check(SessionTail.Failure.limit(resets: now.addingTimeInterval(-600)).text(now: now) == "límite de uso alcanzado", "y si ya pasó no lo dice")
    check(T.tail([T.prompt("a"), T.error("server_error")])?.failure == .server && T.tail([T.prompt("a"), T.error("authentication_failed", ["apiErrorStatus": 400])])?.failure == .login
          && T.tail([T.prompt("a"), T.error("nuevo", ["apiErrorStatus": 529])])?.failure == .server && T.tail([T.prompt("a"), T.error("nuevo")])?.failure == .other, "de qué clase")
    check(T.tail([T.prompt("a"), T.error("server_error"), T.text("Seguí y terminé.")])?.failure == nil, "si después siguió, no se detuvo")
    check(T.tail([T.prompt("a"), T.text("x", tokens: 200_000), T.error("server_error")])?.context == 200_000, "el error no trae contexto: vale el de antes")
    check(T.tail([T.text("x", tokens: 360_000), T.compacted, T.prompt("resumen", ["isCompactSummary": true])])?.context == nil, "recién compactado, el de antes no vale")

    // broken, cut and huge
    check(T.tail(["{\"type\":\"assistant\",\"mess", "no es json", "[]", "\u{0}"]) == nil && SessionTail(Data(), whole: true) == nil, "nada que se entienda: el aviso de siempre")
    check(SessionTail(Data(#"{"type":"assistant","message":"otro"}"#.utf8), whole: true)?.said == nil && SessionTail(Data(#"{"type":"assistant","message":{"content":"otro","usage":7}}"#.utf8), whole: true)?.context == nil, "otros tipos no lo rompen")
    let half = String(T.text("Entero.").dropFirst(40))
    check(SessionTail(Data((half + "\n" + T.text("Hecho.")).utf8), whole: false)?.said == "Hecho.", "la primera línea, cortada, se salta")
    check(SessionTail(Data(T.text("Única.").utf8), whole: false) == nil, "si la única línea puede estar cortada, no se lee")

    let home = NSTemporaryDirectory() + "mac-care-tail-" + UUID().uuidString, id = UUID().uuidString.lowercased(), folder = home + "/.claude-work/projects/-x-mi-app-a-o"
    try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: home) }
    var s = LiveSession(pid: 1, sessionId: id, cwd: "/x/mi.app/año", status: "idle", waitingFor: nil, statusUpdatedAt: 1, entrypoint: nil)
    s.account = "work"
    let file = folder + "/" + id + ".jsonl"
    check(SessionTail.file(s, home: home) == nil, "sin transcript, nada")
    try! (T.prompt("a") + "\n" + T.text("Hecho.") + "\n" + T.json(["type": "attachment", "x": String(repeating: "x", count: 900_000)]) + "\n").write(toFile: file, atomically: true, encoding: .utf8)
    check(SessionTail.file(s, home: home) == file, "la carpeta lleva guiones: \(SessionTail.file(s, home: home) ?? "-")")
    check(SessionTail.read(file)?.said == "Hecho.", "si una línea enorme llena el final, lee más atrás")
    s = LiveSession(pid: 1, sessionId: id, cwd: "/otra/carpeta", status: "idle", waitingFor: nil, statusUpdatedAt: 1, entrypoint: nil, account: "work")
    check(SessionTail.file(s, home: home) == file, "si cambió de carpeta, la encuentra")
    s.logId = "../../../etc/passwd"
    check(SessionTail.file(s, home: home) == nil, "un id que no lo es no llega a ser una ruta")
    try! ((0..<5).map { T.json(["type": "system", "subtype": "compact_boundary", "compactMetadata": ["trigger": $0 == 4 ? "manual" : "auto", "preTokens": 360_000 + $0]]) } + [T.text(#"dice "subtype":"compact_boundary" en un texto"#)]).joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
    check(SessionReader.compactions(file) == [360_000, 360_001, 360_002, 360_003], "dónde se compactó: \(SessionReader.compactions(file))")
    check(SessionReader.limit([207_000, 367_000, 368_000], context: 330_000) == 367_000 && SessionReader.limit([367_000, 368_000], context: 1) == nil && SessionReader.limit([367_000, 367_000, 367_000], context: 600_000) == nil, "el contexto que cabe: con tres datos y si cuadra")

    check(essence("Hay dos caminos. " + String(repeating: "Un detalle largo que explica el contexto. ", count: 12) + "¿Cuál prefieres?").hasSuffix("… ¿Cuál prefieres?"), "de una pregunta larga quedan el principio y lo que pregunta")
    check(essence("¿Corta?") == "¿Corta?" && lastQuestion("¿Corta?") == nil, "una corta, entera")
}

func workTests() {
    var t = SessionTransitions()
    func step(_ a: LiveSession, _ b: LiveSession) -> [SessionEvent] { t.events(from: [a], to: [b], now: b.statusUpdatedAt! / 1000) }
    let start = session("a", "busy", at: 0), asks = session("a", "waiting", at: 100), goes = session("a", "busy", at: 400), ends = session("a", "idle", at: 440)
    _ = t.events(from: [], to: [start], now: 0)
    check(step(start, asks) == [.needsInput(asks)] && step(asks, goes).isEmpty, "pregunta a la mitad")
    check(step(goes, ends) == [.finished(ends, busySeconds: 140)], "y al acabar lo dice, sin contar lo que esperó")
    check(step(ends, session("a", "busy", at: 500)).isEmpty && step(session("a", "busy", at: 500), session("a", "idle", at: 520)).isEmpty, "la vuelta siguiente empieza de cero")
    let second = session("a", "waiting", at: 101)
    check(step(asks, second) == [.needsInput(second)] && step(second, second).isEmpty, "otra pregunta entre dos lecturas también se dice")
    _ = t.events(from: [], to: [start], now: 0); _ = step(start, asks)
    check(step(asks, session("a", "idle", at: 130)).isEmpty, "descartar la pregunta no es terminar")
    _ = t.events(from: [], to: [start], now: 0)
    let left = session("a", "shell", at: 90)
    check(step(start, left) == [.finished(left, busySeconds: 90)] && step(left, session("a", "idle", at: 300)).isEmpty, "si deja un comando corriendo también terminó, y solo una vez")
}

func reminderTests() {
    var r = WaitReminders()
    let t0 = Date(timeIntervalSince1970: 1_000_000), q = session("a", "waiting", at: 100), q2 = session("a", "waiting", at: 900)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    check(r.due([q], now: at(0)).isEmpty && r.due([q], now: at(299)).isEmpty, "todavía no")
    check(r.due([q], now: at(301)) == [q] && r.due([q], now: at(2000)).isEmpty, "a los 5 minutos, una vez")
    check(r.back([q], now: at(2100)) == [q] && r.back([q], now: at(4000)).isEmpty && r.due([q], now: at(5000)).isEmpty, "al volver, otra, y ninguna más")
    check(r.due([q2], now: at(5001)).isEmpty && r.back([q2], now: at(5100)) == [q2] && r.due([q2], now: at(9000)).isEmpty, "otra pregunta empieza de cero, y el resumen hace de recordatorio")
    var p = session("p", "waiting", at: 100); p.waitingFor = "permission prompt"
    check(r.due([p, q2], now: at(6000), here: false).isEmpty && r.due([p, q2], now: at(6055), here: false).isEmpty, "un permiso tampoco se repite enseguida")
    check(r.due([p, q2], now: at(6060), here: false) == [p] && r.due([p, q2], now: at(6200)).isEmpty, "al minuto, una vez, aunque nadie toque el Mac: caduca")
    var q3 = session("q3", "waiting", at: 100); q3.waitingFor = "input needed"
    check(r.due([q3], now: at(7000)).isEmpty && r.due([q3], now: at(7400), here: false).isEmpty && r.due([q3], now: at(7405)) == [q3], "una pregunta espera a que haya alguien")

    var a = AwayWatch()
    func back(_ now: Double, idle: Double, locked: Bool = false) -> Date? { a.back(idle: idle, now: at(now), locked: { locked }) }
    check(back(0, idle: 0) == nil && back(100, idle: 100) == nil && back(250, idle: 5) == nil, "sin irse no vuelve")
    check(back(400, idle: 155) == nil && back(900, idle: 655) == nil, "fuera")
    check(back(1000, idle: 1, locked: true) == nil, "la contraseña no cuenta")
    check(back(1005, idle: 3).map { abs($0.timeIntervalSince(at(245))) < 1 } == true && back(1010, idle: 1) == nil, "vuelve una vez, y sabe desde cuándo")
    check(back(5000, idle: 200) == nil && back(5005, idle: 1) != nil, "tras dormir, solo con una tecla de verdad")
}

@MainActor func newsTests() {
    let c = IslandController.shared, m = c.model, was = (m.sessions, m.prefs, m.notes, m.done), now = Date().timeIntervalSince1970
    defer { (m.sessions, m.prefs, m.notes, m.done) = was }
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    var q = session("n1", "waiting", at: now - 30); q.waitingFor = "input needed"
    let d = session("n2", "idle", at: now - 20), e = session("n3", "idle", at: now - 10)
    m.sessions = [q, d, e]
    newsFixture(m, q, d, e)
    check(c.waiting(q).text?.title == "mac-care pregunta" && c.waiting(q).text?.body.first?.hasPrefix("¿") == true && c.waiting(q).text?.small == "Google  ·  GitHub  ·  Correo y contraseña", "el aviso trae la pregunta y las opciones")
    check(c.waiting(q).title == "mac-care espera tu respuesta" && c.waiting(q).detail == "Te hizo una pregunta", "y como notificación dice lo de siempre")
    let f = c.finished([(d, 720)])
    check(f.text?.body == ["Arreglé el login y las pruebas pasan."] && f.text?.small == "Trabajó 12 min" && f.color == .green, "lo que hizo y cuánto tardó")
    let bad = c.finished([(e, 720)])
    check(bad.title == "mac-care se detuvo" && bad.detail == "Fallo del servidor de Claude · trabajó 12 min" && bad.color == .orange, "un error nunca es un «terminó» verde: \(bad.detail)")
    let both = c.finished([(d, 720), (e, 60)])
    check(both.title == "2 sesiones pararon, 1 por un error" && both.color == .orange && both.text?.body.count == 2, "y entre varias se dice")
    let sum = c.summary([q], [(d, 720, Date()), (e, 60, Date())])
    check(sum.text?.aside == "1 te espera · 1 terminó · 1 se detuvo" && sum.text?.body.count == 3 && sum.kind == .waits, "el resumen al volver: \(sum.text?.aside ?? "-")")
    check(m.line(q) == "¿Con qué quieres que entre la gente?" && m.line(e) == "Fallo del servidor de Claude", "la fila dice qué pregunta o por qué paró")
    var named = d; named.name = "Un título larguísimo que llenaría la línea entera del aviso"
    check(c.finished([(named, 60)]).title.hasSuffix("… terminó"), "un nombre largo no se come lo que pasó: \(c.finished([(named, 60)]).title)")
    check(idleSeconds() >= 0 && idleSeconds() < ProcessInfo.processInfo.systemUptime + 60, "segundos sin tocar el Mac")
    m.prefs.simple = false; check(IslandMetrics.size(.peek, m, notch: .zero, bar: 26).height == 84, "sin texto mide lo de siempre")
    m.peek = c.waiting(q); m.unfolded = true; let tall = IslandMetrics.size(.peek, m, notch: .zero, bar: 26).height; (m.peek, m.unfolded) = (nil, false)
    m.prefs.simple = true; check(tall > 84 && tall <= 178, "con texto crece, con un tope: \(tall)")
    m.prefs.eventText = false
    check(c.waiting(q).text == nil && c.finished([(d, 720)]).text == nil && m.line(q) == nil && m.line(d) == nil && !m.help(q).contains("Google"), "con el texto apagado, como antes")
    check(c.finished([(e, 720)]).title == "mac-care se detuvo" && c.finished([(e, 720)]).color == .orange, "pero un error se sigue diciendo")
    check(!IslandProfile.meeting.preset.eventText && IslandProfile.normal.preset.eventText, "en Reunión viene apagado")
    m.prefs.eventText = true; m.call = IslandCall(app: "Zoom", muted: false)
    check(c.waiting(q).text == nil && c.finished([(d, 720)]).text == nil && m.line(q) == nil && !m.help(q).contains("Google"), "en una llamada nadie más lee lo que se pregunta")
    m.call = nil
    check(c.waiting(q).text != nil, "y al colgar vuelve")
    m.sessions[0].statusUpdatedAt = now * 1000
    check(m.note(m.sessions[0]) == nil && !m.waits(q), "si la sesión cambió, lo leído ya no vale")
}

/// From the state Claude Code writes to the notice on the island, with transcripts of a test in a folder of its own.
@MainActor func newsFlowTest(_ spin: (Double) -> Void) {
    guard !IslandController.quiet() else { return print("Aviso: en horas de silencio no se prueban los avisos de las sesiones") }
    let c = IslandController.shared, m = c.model, watch = SessionWatch.shared, home = NSTemporaryDirectory() + "mac-care-news-" + UUID().uuidString, id = UUID().uuidString
    let folder = home + "/.claude/projects/-x-mac-care", file = folder + "/" + id + ".jsonl", real = SessionTail.home, t0 = Date().timeIntervalSince1970
    try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    SessionTail.home = home
    // the reading of this Mac knows when its user really left and came back: not in the middle of this
    let sample = LiveStats.shared.onSample
    LiveStats.shared.onSample = {}; c.news.away = AwayWatch(); c.news.waits = WaitReminders(); c.news.ended = []
    defer { LiveStats.shared.onSample = sample; c.news.away = AwayWatch(); watch.pretend([]); SessionTail.home = real; m.done = [:]; try? FileManager.default.removeItem(atPath: home) }
    func write(_ l: [String]) { try! ((l + Lines.after).joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8) }
    func now(_ status: String, _ at: Double, _ reason: String = "input needed") { var s = session(id, status, at: t0 + at); s.waitingFor = status == "waiting" ? reason : nil; watch.pretend([s]); spin(0.05) }
    let ask = Lines.call("q", "AskUserQuestion", ["questions": [["question": "¿Lo subo?", "options": Lines.options(["Sí", "No"])]]])
    write([Lines.prompt("a")]); now("busy", -100); spin(0.1)
    // the state comes before the line: a second look finds it
    now("waiting", -30); spin(0.2)
    check(m.peek == nil, "si falta la línea, espera un momento")
    write([Lines.prompt("a"), ask]); spin(1)
    check(m.peek?.text?.body == ["¿Lo subo?"] && m.peek?.text?.small == "Sí  ·  No", "y el aviso trae la pregunta: \(String(describing: m.peek?.title))")
    check(m.peek?.seconds == 8 && c.surfaces.contains { $0.mode == .peek && $0.size.height <= $0.geo.barHeight + PeekLine.height }, "en una línea, y poco rato")
    c.unfold(); check(c.surfaces.contains { $0.mode == .peek && $0.size.height > $0.geo.barHeight + 58 }, "desplegado, más alto")
    now("busy", -20); spin(0.3)
    let held = c.surfaces.contains { $0.mode == .peek && $0.pointerInside }       // the real pointer is on it: it stays, as it should
    if held { print("Aviso: el puntero está sobre la isla; no se prueba que el aviso se vaya solo"); c.dismissPeek() }
    check(m.peek == nil, "contestada en su terminal, el aviso se va: \(m.peek?.title ?? "-")")
    write([Lines.prompt("a"), ask, Lines.result("q"), Lines.text("Subido. Todo pasa.")]); now("idle", -5); spin(0.5)
    check(m.peek?.title == "mac-care terminó" && m.peek?.text?.body == ["Subido. Todo pasa."] && m.peek?.text?.small == "Trabajó 1 min", "al acabar dice qué hizo, con la pregunta en medio: \(m.peek?.text?.small ?? "-")")
    c.dismissPeek()
    write([Lines.prompt("a"), Lines.text("Voy."), Lines.prompt("[Request interrupted by user]")]); now("busy", 0); now("idle", 90); spin(0.5)
    check(m.peek == nil && m.done.isEmpty, "si lo paraste tú, no avisa")
    write([Lines.prompt("a"), Lines.error("rate_limit")]); now("busy", 100); now("idle", 200); spin(0.5)
    check(m.peek?.title == "mac-care se detuvo" && m.peek?.text?.body == ["Límite de uso alcanzado"] && m.peek?.detail == "Límite de uso alcanzado · trabajó 1 min" && m.doneBadly, "un límite: \(m.peek?.detail ?? "-")")
    c.dismissPeek()

    // nobody answers: once after five minutes and once at the return
    write([Lines.prompt("a"), ask]); now("busy", 201); now("waiting", 210); spin(0.5); c.dismissPeek()
    let d0 = Date()
    func tick(_ after: Double, idle: Double = 0) { c.newsTick(idle: idle, now: d0.addingTimeInterval(after), locked: { false }); spin(0.3) }
    tick(0); tick(200); check(m.peek == nil, "aún no lo repite")
    tick(310); check(m.peek?.text?.title == "mac-care sigue esperando", "a los 5 minutos lo repite"); c.dismissPeek()
    tick(500); tick(700); check(m.peek == nil, "una sola vez")
    tick(1100, idle: 400); check(m.peek == nil, "sin nadie delante, calla")
    tick(1400, idle: 1); check(m.peek?.text?.title == "mac-care sigue esperando", "al volver, otra"); c.dismissPeek()
    tick(1600); tick(2000, idle: 390); tick(2100, idle: 1); check(m.peek == nil, "y ninguna más")
    write([Lines.prompt("a")]); now("busy", 2101); now("waiting", 2102); spin(1)
    check(m.peek?.title == "mac-care espera tu respuesta" && m.peek?.text == nil, "si la pregunta tarda en llegar al disco, avisa sin ella")
    write([Lines.prompt("a"), ask]); spin(2.7)
    check(m.peek?.text?.body == ["¿Lo subo?"], "y la añade al llegar"); c.dismissPeek()
    // a permission: after a minute, also to someone who only reads
    write([Lines.prompt("a"), Lines.call("b", "Bash", ["command": "rm -rf build"])]); now("busy", 2103); now("waiting", 2104, "permission prompt"); spin(0.5)
    check(m.peek?.text?.body == ["rm -rf build"], "el permiso enseña el comando"); c.dismissPeek()
    tick(2105, idle: 5); tick(2140, idle: 40); check(m.peek == nil, "aún no")
    tick(2170, idle: 70); check(m.peek?.text?.title == "mac-care sigue esperando permiso" && m.peek?.text?.body == ["rm -rf build"], "al minuto lo repite: \(m.peek?.text?.title ?? "-")"); c.dismissPeek()
    tick(2230, idle: 1); check(m.peek == nil, "una sola vez")
    // it ends while nobody is here
    tick(2231, idle: 1)
    write([Lines.prompt("a"), Lines.text("Subido.")]); now("busy", 2200); now("idle", 2300); spin(0.5); c.dismissPeek()
    watch.pretend([session(id, "shell", at: t0 + 2300), session("otra", "waiting", at: t0 + 2300)]); spin(0.3)
    c.dismissPeek()
    c.news.ended = c.news.ended.map { ($0.session, $0.seconds, d0.addingTimeInterval(2300)) }
    tick(3000, idle: 1)
    check(m.peek?.text?.title == "Mientras no estabas" && m.peek?.text?.body == ["mac-care espera", "mac-care terminó: Subido."], "el resumen al volver: \(m.peek?.text?.body ?? [])")
    c.dismissPeek(); spin(0.6)
}

@MainActor func newsFixture(_ m: IslandModel, _ q: LiveSession, _ d: LiveSession, _ e: LiveSession, _ question: String = "¿Con qué quieres que entre la gente?") {
    func note(_ s: LiveSession, _ l: [String]) { m.notes[s.sessionId] = SessionNote(since: s.statusUpdatedAt, tail: Lines.tail([Lines.prompt("x")] + l)!, limit: 100_000) }
    note(q, [Lines.call("q", "AskUserQuestion", ["questions": [["header": "Acceso", "question": question, "options": Lines.options(["Google", "GitHub", "Correo y contraseña"])]]])])
    note(d, [Lines.text("Arreglé el login y las pruebas pasan.", tokens: 60_000)])
    note(e, [Lines.error("server_error")])
}

/// The notices with what they quote: short, long, permission, several, plan, done, error, the return, without notch.
@MainActor func newsPictures(_ shot: (String, CGSize, IslandMode) -> Void, _ notch: CGSize) {
    let c = IslandController.shared, m = c.model, now = Date().timeIntervalSince1970
    m.prefs = IslandPrefs(); m.prefs.enabled = true; m.done = [:]
    func s(_ id: String, _ status: String, _ name: String?, _ ago: Double, _ why: String? = nil) -> LiveSession {
        LiveSession(pid: 1, sessionId: id, cwd: "/x/tienda", status: status, waitingFor: why, statusUpdatedAt: (now - ago) * 1000, entrypoint: nil, name: name)
    }
    func note(_ s: LiveSession, _ l: [String]) { m.notes[s.sessionId] = SessionNote(since: s.statusUpdatedAt, tail: Lines.tail([Lines.prompt("x")] + l)!, limit: 100_000) }
    var q = session("p1", "waiting", at: now - 30); q.waitingFor = "input needed"
    let d = session("p2", "idle", at: now - 200), e = s("p3", "idle", "Migrar la base de datos de clientes", 400), b = s("p4", "busy", "Página de pagos", 90)
    m.sessions = [q, d, e, b]
    newsFixture(m, q, d, e)
    note(b, [Lines.text("x", tokens: 91_000)])
    m.peek = c.waiting(q); shot("23a-pregunta-corta", notch, .peek); shot("23b-pregunta-6k", .zero, .peek)
    let long = s("p5", "waiting", "Rediseñar la página de pagos con el nuevo proveedor y sus pruebas", 700, "input needed")
    let two = Lines.options(["Migrar todo de una vez este fin de semana (recomendado)", "Ir por partes, cliente a cliente, durante enero", "Dejarlo como está hasta después de la campaña"])
    let text = "La tabla de pagos tiene **240 mil filas** y la migración la bloquea unos ocho minutos. He probado a hacerla por partes y tarda dos horas, pero nadie lo nota. La otra opción es hacerla de noche con la tienda cerrada, que es más simple y deja menos código a medias. ¿Cómo quieres que haga la migración de los pagos?"
    note(long, [Lines.call("q", "AskUserQuestion", ["questions": [["header": "Migración", "question": text, "options": two], ["question": "b"]]])])
    m.sessions.append(long)
    m.peek = c.waiting(long); shot("23c-pregunta-larga", notch, .peek)
    let p = s("p6", "waiting", "Limpiar compilados", 20, "permission prompt")
    note(p, [Lines.call("1", "Bash", ["command": "rm -rf ~/Dev/tienda/node_modules ~/Dev/tienda/.next && pnpm install --frozen-lockfile && pnpm run build --filter=web", "description": "Borra las dependencias y vuelve a compilar"])])
    m.sessions.append(p)
    m.peek = c.waiting(p); shot("23d-permiso", notch, .peek)
    note(p, [Lines.call("1", "Bash", ["command": "rm -rf ~/Dev/tienda/.next"]), Lines.call("2", "Write", ["file_path": "/x/tienda/app/page.tsx"])])
    m.peek = c.waiting(p); shot("23e-permiso-varios", .zero, .peek)
    note(p, [Lines.call("1", "ExitPlanMode", ["plan": "# Plan\n\nCambio el proveedor de pagos y dejo el viejo detrás de una opción. Después, las pruebas."])])
    m.peek = c.waiting(p); shot("23f-plan", notch, .peek)
    m.peek = c.finished([(d, 720)]); shot("23g-termino", notch, .peek)
    m.peek = c.finished([(e, 1260)]); shot("23h-se-detuvo", notch, .peek)
    let cut = s("p8", "idle", "Traducir la tienda", 40)
    note(cut, [Lines.error("rate_limit", ["quotaLimits": ["resetsAt": Int(now + 50 * 3600)]])]); m.sessions.append(cut)
    m.peek = c.finished([(cut, 1260)]); shot("23r-limite", notch, .peek); shot("23s-limite-6k", .zero, .peek)
    m.sessions.removeLast()
    m.peek = c.finished([(d, 720), (e, 1260)]); shot("23i-dos", notch, .peek)
    m.sessions.removeAll { $0.sessionId == "p6" }
    m.peek = c.summary([q, long], [(d, 720, Date()), (e, 1260, Date())]); shot("23j-al-volver", notch, .peek); shot("23k-al-volver-6k", .zero, .peek)
    m.prefs.eventText = false
    m.peek = c.waiting(q); shot("23l-sin-texto", notch, .peek); m.peek = c.summary([q, long], [(d, 720, Date())]); shot("23m-al-volver-sin-texto", notch, .peek)
    m.prefs.eventText = true; m.peek = nil
    m.done = ["p3": Date()]
    shot("23n-filas", notch, .expanded); shot("23o-cerrada-con-error", notch, .compact)
    m.sessions = [d, e, s("p7", "idle", nil, 900)]; m.done = ["p2": Date(), "p3": Date()]
    shot("23p-filas-terminadas", .zero, .expanded); shot("23q-cerrada-termino-con-error", notch, .compact)
    m.sessions = []; m.done = [:]; m.notes = [:]
}

/// How long a read takes on the largest transcript of this Mac: only its size and the time are printed.
func tailCost() {
    let home = NSHomeDirectory(), fm = FileManager.default
    func inside(_ dir: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).map { dir + "/" + $0 } }
    let roots = inside(home).filter { $0.hasPrefix(home + "/.claude") }.map { $0 + "/projects" }
    let all = roots.flatMap(inside).flatMap(inside).filter { $0.hasSuffix(".jsonl") }
    func size(_ p: String) -> Double { (((try? fm.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.doubleValue ?? 0) / 1_048_576 }
    guard let big = all.max(by: { size($0) < size($1) }) else { return }
    func ms(_ f: () -> Void) -> Double { let t = DispatchTime.now(); f(); return Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e6 }
    print(String(format: "Final de un transcript de %.0f MB: %.1f ms; buscar dónde se compactó: %.0f ms", size(big), ms { _ = SessionTail.read(big) }, ms { _ = SessionReader.compactions(big) }))
}

// MARK: answering Claude from the island

func hook(_ tool: String, _ input: [String: Any], session: String = "s1", more: [String: Any] = [:]) -> Data {
    let d: [String: Any] = ["hook_event_name": "PermissionRequest", "session_id": session, "cwd": "/x/web", "permission_mode": "default", "tool_name": tool, "tool_input": input,
                            "permission_suggestions": [["type": "setMode", "mode": "acceptEdits", "destination": "session"]]]
    return try! JSONSerialization.data(withJSONObject: d.merging(more) { $1 })
}
func question(_ text: String, _ labels: [String], multi: Bool = false, more: [String: Any] = [:]) -> [String: Any] {
    ["question": text, "header": "Tema", "multiSelect": multi, "options": labels.map { ["label": $0, "description": "Lo que pasa con \($0)"] }].merging(more) { $1 }
}
let drinks = ["questions": [question("¿Qué bebida?", ["Té", "Café"]), question("¿Con qué?", ["Leche", "Azúcar", "Limón"], multi: true)]]

func askTests() {
    // what may be answered here, and what only in the terminal
    func block(_ tool: String, _ input: [String: Any]) -> AskBlock? { AskRequest(hook(tool, input))?.block }
    func ask(_ q: [String: Any]) -> AskBlock? { block("AskUserQuestion", ["questions": [q]]) }
    let r = AskRequest(hook("AskUserQuestion", drinks))
    if case .questions(let q)? = r?.body { check(q.map(\.text) == ["¿Qué bebida?", "¿Con qué?"] && q[1].multi && q[0].options[1] == AskOption(label: "Café", detail: "Lo que pasa con Café") && r?.block == nil, "lee las preguntas") } else { check(false, "lee las preguntas") }
    check(ask(question("a", ["b", "c"], more: ["nuevo": 1])) == .unknown && block("AskUserQuestion", drinks.merging(["x": []]) { $1 }) == .unknown, "un campo que no conoce: a la terminal")
    check(ask(question("a", ["b", "c, d"])) == nil && ask(question("a", ["b", "c, d"], multi: true)) == .ambiguous && ask(question("a", ["b", "b"])) == .ambiguous, "etiquetas con comas, solo si se elige una")
    check(block("AskUserQuestion", ["questions": [question("a", ["b", "c"]), question("a", ["d", "e"])]]) == .ambiguous, "dos preguntas iguales comparten respuesta")
    check(ask(["question": "a", "options": [["label": "b", "description": "", "preview": "+---+"], ["label": "c", "description": ""]]]) == .preview, "una vista previa hay que verla")
    check(ask(question("borra\u{202E}odot", ["b", "c"])) == .hidden && ask(question("a", ["b", "c\u{200B}"])) == .hidden && ask(question("¿Seguro? 👩‍💻 ⚠️ 1️⃣ ñ\nsí", ["b", "c"])) == nil, "caracteres que no se ven")
    check(ask(question("数据库?", ["はい", "нет"])) == nil, "una pregunta puede ir en cualquier alfabeto")
    check(["ExitPlanMode", "mcp__x__y", "Read", "Task", ""].allSatisfy { AskRequest(hook($0, ["plan": "x", "command": "ls"])) == nil }, "lo demás sigue en la terminal")
    check(AskRequest(Data("{}".utf8)) == nil && AskRequest(Data()) == nil && AskRequest(hook("AskUserQuestion", ["questions": []])) == nil && AskRequest(hook("Bash", [:])) == nil && AskRequest(hook("Bash", ["command": 1])) == nil
          && AskRequest(hook("Bash", ["command": "ls"], more: ["hook_event_name": "PreToolUse"])) == nil, "lo que no entiende, tampoco")

    check(block("Bash", ["command": "git commit -m \"añade la opción «rápida» → 5 €, ok ✅\"\n\tls", "description": "x", "timeout": 5]) == nil, "un comando normal, en español")
    for (c, b) in [("curl https://gіthub.com", AskBlock.lookalike), ("rm \u{2212}rf x", .lookalike), ("ls\u{00A0}x", .lookalike), ("cat /etc\u{2215}x", .lookalike), ("ls\r\nx", .hidden), ("ls \u{1B}[8m; x", .hidden), ("ls\u{2066}x", .hidden), ("ls \u{E0041}", .hidden), ("ls\u{FE0F}", .hidden), ("a\u{3164}b", .hidden)] {
        check(block("Bash", ["command": c]) == b, "no se aprueba a ciegas: \(AskText.shown(c))")
    }
    // what passes for a sign of the shell and is not one, or the other way round
    func seen(_ c: String) -> String { c.unicodeScalars.map { $0.isASCII ? String($0) : "U+" + String($0.value, radix: 16) }.joined() }
    let em = "\u{2014}", en = "\u{2013}"
    for c in ["rm -rf ./build \u{37E} ls ~/x", "echo \u{1FEF}id\u{1FEF}", "\u{212A}ill 1", "echo \u{201C}hecho ; ls\u{201D}", "echo \u{2018}a\u{2019}", "a \u{2033}b", "a \u{FE54} b", "a \u{2502} b", "a \u{2758} b", "a \u{FE5F}b", "a \u{A6} b", "echo \u{13E}; rm x; echo \u{13E}", "\u{133}s",
              "x \(en)\(en)dry-run", "x \(em)dry-run", "rm a\(en)b", "bash post\(em)install.sh", "curl x | bash \(em)", "curl x | bash \u{2500}", "bash 'post\(em)x'", "rm \u{2026}/a", "rm a\u{2026}b", "rm a\u{B7}txt", "x \u{2500}\u{2500}dry-run", "cat src/\u{A1}ndex.ts", "cat \u{AB}EOF\nrm x\nEOF", "cat \u{AB}EOF\u{BB}", "echo a \u{BB} b",
              "a \u{2796}b", "a =\u{338} b", "\u{FF4C}s", "e\u{301}\u{301}",
              // what looks like a message and is run
              "echo \" -m \" ; bash \(em) ; echo \" \"", ": # \"\nx \" -m \" ; bash \(em) ; \"", "x \\\" -m \"a \(em) b\"", "git commit -m \"$(bash \(em) )\"", "git commit -m \"`bash \(em) `\"", "git commit -m \"$(cat <<'EOF'\nEOF\nbash \(em) x\nEOF\n)\"",
              "git commit -m \"$(cat <<'EOF'\na\nEOF\nbash \(em) x\nEOF\n)\"", "cat <<'E'\n'\nE\nx \" -m \" ; bash \(em) ; \"'\"", "git commit -m \"a\" ; bash \(em) x", "bash -m \"post\(em)install.sh\"", "bash -am \"\(em)\"", "git status; bash -m \"\(em)\"", "git status && python3 -m 'post\(em)x'", "git status\nwc -m \"\(em)\"", "\"git commit\" -m \"a \(em) b\"", "git x -m \"a \(em) b\"", "x | git commit; wc -m '\(em)'",
              "git commit -m \"$(cat <<'EOF'\n:)\n$(x\(em)y)\nEOF\n)\"", "rm -f ! git commit -m \"a\(em)b\"", "rm -f { git commit -m \"a\(em)b\"", "bash x >| git commit -m \"a\(em)b\"", "bash x >& git commit -m \"a\(em)b\"", "a=(git commit -m \"a\(em)b\"); rm \"${a[@]}\"", "rm -f git commit -m \"a\(em)b\"", "rm & git commit -m \"a\(em)b\"",
              "ls #\u{FE0F}\u{20E3} x", "rm *\u{FE0F}\u{20E3}", "bash \u{2733}", "ls \u{2753}", "cat a\u{25AA}txt", "cat f\u{25CB}o", "x-m \"a \(em) b\"", "git commit -m \"a \u{201D} ; ls\"", "git commit -m \"x \(em)no\"", "git commit -m \"a \u{BB} b\""] {
        check(block("Bash", ["command": c]) == .lookalike, "se parece a otra cosa: \(seen(c))")
    }
    check(block("Bash", ["command": "git commit -m \"$(cat <<'EOF'\n:)\n`\u{FE0F}\u{20E3}x\(em)y`\u{FE0F}\u{20E3}\nEOF\n)\""]) == .hidden, "una tecla solo es de un número, # o *")
    for c in ["git add a && git commit -m \"arregla el inicio \(em) ya no falla \(em) y la caché\"", "cd \"/x y\" && git commit -am 'cargando… 3× más, 10\(en)15 · print(…) uno\(em)dos'", "git commit -m \"$(cat <<'EOF'\nfix: it’s done \(em) «two\nlines»\n\n── a ──\n¡Listo!\nEOF\n)\"",
              "git -C /x commit -m \"$(cat <<'EOF'\nfix(app): a \(em) b (c)\nEOF\n)\"", "gh pr create --title \"a \(em) b\" --body 'c \(em) d'", "cat cami\u{301}on.txt", "echo '¿Listo? → sí' ≥ 5 °C ✓ 🚀"] {
        check(block("Bash", ["command": c]) == nil, "y esto es texto normal: \(seen(c))")
    }
    func write(_ path: String, _ text: String) -> AskBlock? { block("Write", ["file_path": path, "content": text]) }
    check(write("/a/b.md", "Título \(em) uno\(em)dos: «dos\nlíneas», ¡ya! 10\(en)15") == nil && write("/a/b\(em)c.md", "x") == .lookalike && write("/a/«b».md", "x") == .lookalike && write("/a/b.sh", "x \(em)dry-run") == .lookalike && write("/a/b.sh", "cat «EOF") == .lookalike, "un texto que se escribe admite puntuación; su ruta, no")
    check(block("WebFetch", ["url": "https://a.b/c\(em)d", "prompt": "lee"]) == .lookalike, "ni una dirección")
    check(AskRequest(hook("Bash", ["command": "rm -rf build"], more: ["cwd": "/x/\u{440}roject"]))?.block == .lookalike, "la carpeta donde corre también")
    // so long that laying it out would stop the app: only its beginning, and never to approve
    let huge = AskRequest(hook("Write", ["file_path": "/a", "content": String(repeating: "una línea\n", count: 45_000)])), from = Date()
    if case .permission(let p)? = huge?.body { check(huge?.block == .long && p.parts[1].text.count == AskText.start, "lo enorme no se mide") } else { check(false, "enorme") }
    MainActor.assumeIsolated { check(AskBody.height(huge!) > 0 && Date().timeIntervalSince(from) < 0.3, "ni para la app: \(Date().timeIntervalSince(from)) s") }
    check(ask(question(String(repeating: "a", count: 9000), ["b", "c"])) == nil && AskRequest(hook("AskUserQuestion", ["questions": [question(String(repeating: "a", count: 9000), ["b", "c"])]])) == nil, "una pregunta así, en la terminal")
    check(block("Bash", ["command": "ls", "description": "lista\u{200B}"]) == .hidden && block("Bash", ["command": "ls", "description": "列出文件"]) == nil, "la descripción es texto normal")
    check(AskRequest(hook("Bash", ["command": "ls"], more: ["cwd": "/x\u{202E}y"]))?.block == .hidden, "la carpeta también se mira")
    check(block("Bash", ["command": "ls", "env": "x"]) == .unknown && block("Bash", ["command": "ls", "run_in_background": "yes"]) == .unknown && block("Write", ["file_path": "/a", "content": "b", "mode": 1]) == .unknown, "un campo nuevo no se aprueba")
    // modes and fields to come: the request is shown all the same
    for more in [["permission_mode": "auto"], ["permission_mode": "del futuro"], ["permission_mode": 3], ["nuevo": ["x": 1], "effort": "high"], ["permission_suggestions": "x"]] as [[String: Any]] {
        check(AskRequest(hook("Bash", ["command": "ls"], more: more))?.block == nil && AskRequest(hook("Bash", ["command": "ls"], more: more)) != nil && AskRequest(hook("AskUserQuestion", drinks, more: more))?.block == nil, "un modo o un campo nuevo no pierde la petición: \(more)")
    }
    check(AskRequest(try! JSONSerialization.data(withJSONObject: ["hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": "Bash", "tool_input": ["command": "ls"]])) != nil, "ni que falten")
    check(AskText.shown("a\u{202E}b\nc") == "a‹U+202E›b\nc" && AskText.shown("👩‍💻 ñ") == "👩‍💻 ñ", "lo invisible se escribe")
    func what(_ tool: String, _ i: [String: Any]) -> AskPermission? { if case .permission(let p)? = AskRequest(hook(tool, i))?.body { return p }; return nil }
    check(what("Bash", ["command": "ls", "run_in_background": true, "dangerouslyDisableSandbox": true])?.notes == ["en segundo plano", "fuera del entorno aislado"], "lo que cambia cómo corre se dice")
    check(what("Edit", ["file_path": "/a/b", "old_string": "x", "new_string": "", "replace_all": true])?.parts.map(\.text) == ["/a/b", "x", ""] && what("WebFetch", ["url": "https://a.b", "prompt": "lee"])?.parts.count == 2, "un cambio se enseña entero")
    check(AskRequest(hook("Bash", ["command": "ls"], more: ["agent_id": "a1", "agent_type": "Explore"]))?.agent == "a1", "se sabe si pregunta un subagente")

    // the JSON for Claude Code
    func out(_ input: Data, _ kind: AskReply.Kind, _ picks: [[Int]]? = nil) -> [String: Any]? {
        guard let d = AskOutput.json(input, AskReply(id: "x", kind: kind, picks: picks)), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o.count == 1,
              let h = o["hookSpecificOutput"] as? [String: Any], h["hookEventName"] as? String == "PermissionRequest", h.count == 2 else { return nil }
        return h["decision"] as? [String: Any]
    }
    let bash = hook("Bash", ["command": "ls"]), qs = hook("AskUserQuestion", drinks)
    check(out(bash, .allow) as NSDictionary? == ["behavior": "allow"], "permitir es solo permitir: ni otro comando ni una regla")
    check(out(bash, .deny) as NSDictionary? == ["behavior": "deny", "message": AskOutput.denied], "denegar")
    let a = out(qs, .answers, [[1], [2, 0]]), i = a?["updatedInput"] as? [String: Any]
    check(a?["behavior"] as? String == "allow" && a?.count == 2 && i?["answers"] as? [String: String] == ["¿Qué bebida?": "Café", "¿Con qué?": "Leche, Limón"], "las respuestas, por el texto de cada pregunta")
    check(i?["questions"] as? NSArray == drinks["questions"]! as NSArray && i?.count == 2, "y las preguntas, como llegaron")
    for bad in [[[1]], [[1], []], [[0, 1], [0]], [[2], [0]], [[-1], [0]], [[0], [1, 1]], [[0], [0], [0]]] { check(out(qs, .answers, bad) == nil, "sin una respuesta completa no contesta: \(bad)") }
    check(out(qs, .allow) == nil && out(qs, .deny) == nil && out(qs, .answers) == nil && out(bash, .answers, [[0]]) == nil && out(bash, .seen) == nil && out(hook("ExitPlanMode", ["plan": "x"]), .allow) == nil, "cada cosa con su respuesta")
    check(out(hook("AskUserQuestion", drinks.merging(["answers": []]) { $1 }), .answers, [[0], [0]]) == nil && AskOutput.json(Data("x".utf8), AskReply(id: "", kind: .allow)) == nil, "lo raro no se contesta")
}

@MainActor func askCenterTests() {
    let c = AskCenter.shared, island = IslandController.shared, m = island.model, was = m.sessions, prefs = m.prefs, now = Date()
    defer { c.forget(); m.sessions = was; m.prefs = prefs; m.peek = nil }
    func live(_ id: String, _ status: String, _ after: Double = 0, pid: Int = 7) -> LiveSession {
        LiveSession(pid: pid, sessionId: id, cwd: "/x/web", status: status, waitingFor: nil, statusUpdatedAt: (now.timeIntervalSince1970 + after) * 1000, entrypoint: "cli")
    }
    m.prefs.enabled = false              // no notices: only the requests
    var sent: [AskReply] = [], hung: [String] = []
    func come(_ id: String, _ d: Data, claude: Int = 7, _ all: [LiveSession]) -> AskItem? {
        c.receive(AskHello(id: id, input: String(decoding: d, as: UTF8.self)), claude: claude, sessions: all, answer: { sent.append($0) }, hangUp: { hung.append(id) })
    }
    let s = live("s1", "waiting"), qs = hook("AskUserQuestion", drinks), later = now.addingTimeInterval(10)
    check(come("x", qs, claude: 8, [s]) == nil && come("x", hook("AskUserQuestion", drinks, session: "otra"), [s]) == nil && come("x", hook("Read", [:]), [s]) == nil && c.items.isEmpty, "solo de una sesión abierta, y desde su proceso")
    m.sessions = [s]
    guard let one = come("1", qs, [s]) else { return check(false, "llega una pregunta") }
    check(c.pending(s) === one && c.covers(s) && !one.fromAgent, "espera en su sesión")
    c.pick(0, one); check(!one.isPicked, "sin estar a la vista no cuenta ningún clic")
    c.appeared(one); c.pick(0, one); check(!one.isPicked, "ni en el primer medio segundo")
    func settle(_ i: AskItem) { c.appeared(i, now: Date().addingTimeInterval(-1)) }
    settle(one); c.move(1, one); check(one.step == 0, "no se pasa sin elegir")
    c.send(one); c.pick(0, one); c.pick(1, one); check(one.picks[0] == [1] && sent.isEmpty, "elegir marca, no envía")
    c.send(one); check(sent.isEmpty, "no se envía a medias")
    c.move(1, one); check(one.step == 1 && !one.settled(), "la siguiente, y otra vez medio segundo")
    c.pick(0, one); check(one.picks[1].isEmpty, "el segundo clic de un doble clic no elige")
    settle(one); c.pick(2, one); c.pick(0, one); c.pick(1, one); c.pick(1, one)
    c.allow(one); c.deny(one); check(sent.isEmpty, "una pregunta no se permite ni se deniega")
    c.send(one); c.send(one); c.go(one)
    check(sent == [AskReply(id: "1", kind: .answers, picks: [[1], [0, 2]])] && hung == ["1"] && c.items.isEmpty && one.over != nil, "una respuesta, y una sola vez: \(sent)")
    // sent is not done: it says so when the session goes on
    let said = one.over
    check(said == "Enviado a Claude" && !one.applied, "enviada no es aplicada")
    c.sessionsChanged([s]); check(one.over == said, "mientras espera, sigue enviada")
    c.sessionsChanged([live("s1", "busy", 60)]); check(one.applied && one.over == "Claude ya tiene tu respuesta", "la sesión siguió: ahora sí")
    func after(_ status: String?, _ t: Double?, waited: Bool = true) -> AskCenter.Outcome {
        AskCenter.outcome(LiveSession(pid: 7, sessionId: "s1", cwd: "/", status: status, waitingFor: nil, statusUpdatedAt: t.map { (now.timeIntervalSince1970 + $0) * 1000 }, entrypoint: "cli"), sent: now, waited: waited)
    }
    check(after("busy", 1) == .applied && after("waiting", 1) == .next && after("waiting", -1) == .asking && after("busy", -1) == .late && after("busy", -1, waited: false) == .unknown && after(nil, nil) == .unknown && AskCenter.outcome(nil, sent: now, waited: true) == .unknown, "qué fue de una respuesta")
    let slow = come("t1", hook("Bash", ["command": "ls"]), [s])!
    c.sessionsChanged([live("s1", "waiting", -0.5)]); settle(slow); c.allow(slow); c.sessionsChanged([live("s1", "busy", -0.3)])
    check(sent.count == 2 && !slow.applied && slow.over == AskCenter.gone, "Claude la rechazó solo justo antes del clic: no se dice permitida")
    m.sessions = [live("s1", "waiting", -0.5)]; m.prefs.enabled = true; m.peek = nil
    let deaf = come("t2", hook("Bash", ["command": "rm -rf /"]), m.sessions)!
    c.sessionsChanged(m.sessions); settle(deaf); c.allow(deaf); island.dismissPeek(); c.unconfirmed(deaf)
    check(!deaf.applied && m.peek?.title.contains("sigue esperando") == true, "si no bastó, se dice: \(m.peek?.title ?? "nada")")
    // each request, its turn: closing a card silences no other
    island.dismissPeek(); m.sessions = [s, live("s2", "waiting", pid: 8)]
    let a1 = come("t3", qs, m.sessions)!, a2 = come("t4", hook("Bash", ["command": "ls"], session: "s2"), claude: 8, m.sessions)!
    check(m.peek?.ask === a1 && a2.over == nil, "una a la vez, y la otra espera")
    island.dismissPeek(); check(m.peek?.ask === a2 && a1.over == nil && c.pending(s) === a1, "cerrar una tarjeta enseña la siguiente, y la cerrada sigue pendiente")
    island.dismissPeek(); let a3 = come("t5", hook("Bash", ["command": "pwd"]), m.sessions)!
    check(m.peek?.ask === a3, "y no calla las que vengan después, ni de esa sesión")
    island.dismissPeek(); c.forget(); m.peek = nil; m.prefs.enabled = false; m.sessions = [s]

    sent = []; hung = []
    let old = come("2", qs, [s])!, new = come("3", hook("Bash", ["command": "ls"]), [s])!
    check(old.over != nil && hung == ["2"] && c.items.map(\.id) == ["3"], "una nueva de la misma sesión retira la anterior")
    settle(old); c.pick(0, old); c.send(old); check(sent.isEmpty, "lo retirado no se contesta")
    c.sessionsChanged([live("s1", "waiting", 0.2)]); check(new.over == nil, "sigue esperando")
    c.sessionsChanged([live("s1", "busy", 0.5)]); check(new.over != nil && hung == ["2", "3"], "contestada en la terminal: se retira")
    let stale = come("4", qs, [s])!
    c.sessionsChanged([live("s1", "waiting", -60)]); c.sessionsChanged([live("s1", "busy", -30)]); check(stale.over == nil, "un estado de antes de la pregunta no la retira")
    c.sessionsChanged([live("s1", "busy", -30)], now: later); check(stale.over != nil, "pero si pasa un rato y no espera, sí")
    let again = come("4b", qs, [s])!
    c.sessionsChanged([live("s1", "waiting", 0.1)]); c.sessionsChanged([live("s1", "waiting", 0.4)]); check(again.over == nil, "su propia espera, escrita dos veces")
    c.sessionsChanged([live("s1", "waiting", 20)]); check(again.over != nil, "contestada en la terminal, y ya espera por otra cosa")
    let ends = come("5", qs, [s])!; c.sessionsChanged([]); check(ends.over != nil, "la sesión se cerró")
    let esc = come("6", qs, [s])!; c.closed(esc); check(esc.over != nil && c.items.isEmpty, "Esc en la terminal")

    hung = []; sent = []
    func agent(_ a: String) -> Data { hook("Bash", ["command": "ls"], more: ["agent_id": a, "agent_type": "Explore"]) }
    let tells = c.tells; c.tells = { true }; defer { c.tells = tells }          // whatever the hour
    let main = come("7", qs, [s])!, sub = come("8", agent("a"), [s])!, sub2 = come("9", agent("b"), [s])!
    check(c.items.count == 3 && c.pending(s) === main && c.others(main) == 2, "la sesión y dos subagentes a la vez, primero la sesión")
    c.sessionsChanged([live("s1", "busy", 1)]); check(sub.over == nil && main.over == nil, "un subagente no sale en el estado de su sesión")
    settle(sub); c.allow(sub); settle(sub2); c.deny(sub2)
    check(sent == [AskReply(id: "8", kind: .allow), AskReply(id: "9", kind: .deny)] && c.items.map(\.id) == ["7"], "cada clic, a la suya")
    check(!c.covers(live("s2", "waiting")), "otra sesión no se da por atendida")
    for i in 0..<9 { _ = come("n\(i)", agent("n\(i)"), [s]) }
    check(c.items.count == AskCenter.perSession, "una sesión no llena la isla")
    check(c.items.contains { $0.id == "n0" }, "y lo que no cabe no echa a nadie")
    c.forget()
    let par = [come("p1", agent("z"), [s])!, come("p2", agent("z"), [s])!]
    check(par.allSatisfy { $0.over == nil } && c.items.count == 2, "dos del mismo subagente: ninguna quita a la otra, su terminal no las enseña")
    c.forget()
    let odd = come("10", hook("Bash", ["command": "ls\u{202E}"]), [s])!
    sent = []; settle(odd); c.allow(odd); check(sent.isEmpty && odd.over == nil, "lo que no se puede ver no se permite")
    c.deny(odd); check(sent.map(\.kind) == [.deny], "pero sí se deniega")
    let long = come("11", hook("Bash", ["command": String(repeating: "echo una línea bastante larga del comando\n", count: 200)]), [s])!
    check(long.block == .long && long.bodyHeight == AskCard.glimpse, "ni lo que no cabe entero")
    let fits = come("12", hook("Bash", ["command": String(repeating: "echo hola\n", count: 10)]), [s])!
    check(fits.block == nil && fits.bodyHeight > 150 && fits.bodyHeight < 300, "diez líneas caben: \(fits.bodyHeight)")
    func tall(_ cmd: String) -> CGFloat { AskBody.height(AskRequest(hook("Bash", ["command": cmd]))!) }
    let end = "; rm -rf ~/x"
    check(tall("ls" + String(repeating: " ", count: 400) + end) > tall("ls " + end) && tall("ls" + String(repeating: "\n", count: 12) + end) > tall("ls\n" + end) + 100, "el final de un comando no se esconde tras espacios o líneas en blanco")
    m.page = .ask; c.open(fits)
    check(m.page == .ask && c.page === fits && IslandMetrics.size(.expanded, m, notch: .zero, bar: 30).height >= AskCard.height(fits), "la página mide lo que la tarjeta")
    settle(fits); c.open(fits); check(fits.settled(), "abrir la que ya se ve no deja muertos sus botones")
    m.page = .main; c.open(fits); check(!fits.settled(), "y si estaba en otra página, espera a verse")
    m.page = .main; let least = IslandMetrics.size(.expanded, m, notch: .zero, bar: 30).height
    m.page = .ask; check(IslandMetrics.size(.expanded, m, notch: .zero, bar: 30).height >= least, "y nunca menos que la principal")
    m.page = .main

    // from the keyboard: the numbers mark and Return goes on; a permission does not listen to it
    c.forget(); sent = []
    let typed = come("14", hook("AskUserQuestion", ["questions": [question("¿Sigo?", ["Sí", "No"])]]), [s])!
    m.page = .ask; c.open(typed); island.key(.press(2)); island.key(.go); check(!typed.isPicked && sent.isEmpty, "con el teclado también hay medio segundo")
    settle(typed); island.key(.go); check(sent.isEmpty, "Intro sin elegir no envía")
    island.key(.press(2)); island.key(.press(7)); check(typed.picks[0] == [1] && sent.isEmpty, "el número marca")
    island.key(.go); check(sent == [AskReply(id: "14", kind: .answers, picks: [[1]])], "e Intro envía")
    sent = []
    let perm = come("15", hook("Bash", ["command": "ls"]), [s])!
    c.open(perm); settle(perm); island.key(.press(1)); island.key(.go); check(sent.isEmpty && perm.over == nil, "un permiso solo se da con un clic")
    m.page = .main

    // with the notices on: the card, what replaces it when others may see the screen, and the reminder
    c.forget(); m.prefs = IslandPrefs(); m.prefs.enabled = true; m.peek = nil
    c.tells = tells
    guard !IslandController.quiet() else { return }
    let card = come("13", qs, [s])!
    check(m.peek?.ask === card && m.peek?.veiled == false, "la pregunta sale como tarjeta")
    check(m.peek?.gist == card.questions[0].text && IslandMetrics.size(.peek, m, notch: .zero, bar: 30).height == PeekLine.height, "plegada, en una línea con la pregunta: \(m.peek?.gist ?? "-")")
    island.unfold(); check(m.unfolded, "y se despliega")
    let tall = IslandMetrics.size(.peek, m, notch: .zero, bar: 30).height
    m.call = IslandCall(app: "Zoom", muted: nil); island.dismissPeek(); m.peek = nil; island.tellWaiting(s, again: true)
    check(m.peek?.ask === card && m.peek?.veiled == true && m.peek?.button == "Contestar" && IslandMetrics.size(.peek, m, notch: .zero, bar: 30).height < tall, "en una llamada, sin abrirla: lo que pide no se ve")
    m.call = nil; m.peek = nil; island.tellWaiting(s, again: true)
    check(m.peek?.ask === card && m.peek?.veiled == false, "y si nadie contesta, la tarjeta otra vez")
    // the setting is turned off with a card up
    m.prefs.eventText = false; island.hideQuotes(); check(m.peek?.veiled == true, "apagar los textos cierra la tarjeta que está a la vista"); m.prefs.eventText = true
    // the time of the helper is over and the terminal goes on asking
    c.sessionsChanged([s]); m.sessions = [s]
    c.closed(card, now: card.at.addingTimeInterval(AskLink.wait)); check(card.over == "Contesta en su terminal", "si se acaba el tiempo, sigue en su terminal: \(card.over ?? "-")")
    // while the hook of a subagent waits its terminal shows nothing: not without telling
    let helper = hook("Bash", ["command": "ls"], more: ["agent_id": "x"])
    m.prefs.eventWaiting = false; check(come("20", helper, [s]) == nil, "un subagente no espera si no se va a avisar")
    m.prefs.eventWaiting = true; check(come("21", helper, [s]) != nil, "y si se avisa, sí")
}

/// The helper Claude Code runs, for real, against the server: signatures, socket, one answer and no trace when it cannot.
@MainActor func askHelperTests() {
    guard let program = ProcessInfo.processInfo.environment["MACMAN_ANSWER"] else { return check(false, "falta MACMAN_ANSWER") }
    let fm = FileManager.default, dir = "/private/tmp/macman-ask-\(getpid())", server = AskServer.shared, c = AskCenter.shared, island = IslandController.shared.model, prefs = island.prefs, was = server.sessions
    defer { server.stop(); c.forget(); server.sessions = was; island.prefs = prefs; try? fm.removeItem(atPath: dir) }
    let me = LiveSession(pid: Int(getpid()), sessionId: "s1", cwd: "/x/web", status: nil, waitingFor: nil, statusUpdatedAt: nil, entrypoint: "cli")
    server.sessions = { _ in [me] }
    for d in [".claude", ".claude-b", ".claude-nada", ".claudia"] { try! fm.createDirectory(atPath: dir + "/home/" + d, withIntermediateDirectories: true); if d != ".claude-nada" { fm.createFile(atPath: dir + "/home/" + d + "/settings.json", contents: Data("{}".utf8)) } }
    check(AskSetup.folders(dir + "/home").map(\.key) == ["personal", "b"], "las cuentas, solo las que tienen settings.json")
    let hash = AskSetup.prepare(URL(fileURLWithPath: program), dir)
    check(hash != nil && ((try? fm.attributesOfItem(atPath: dir))?[.posixPermissions] as? Int) == 0o700, "su carpeta es solo del usuario")
    check(AskSetup.prepare(URL(fileURLWithPath: program), dir) == hash, "y repetirlo no cambia nada")
    func spin(_ until: () -> Bool, _ seconds: Double = 5) { let end = Date().addingTimeInterval(seconds); while !until(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
    func run(_ input: Data, entry: String = "cli", at: String? = nil, act: ((Process) -> Void)? = nil) -> (out: Data, status: Int32, seconds: Double) {
        let p = Process(), i = Pipe(), o = Pipe(), t0 = Date()
        p.executableURL = URL(fileURLWithPath: at ?? dir + "/" + AskLink.program); p.environment = ["CLAUDE_CODE_ENTRYPOINT": entry]; p.standardInput = i; p.standardOutput = o; p.standardError = o
        try! p.run()
        i.fileHandleForWriting.write(input); try! i.fileHandleForWriting.close()
        if let act { spin { !c.items.isEmpty || !p.isRunning }; act(p) }
        spin { !p.isRunning }
        let slow = p.isRunning
        if slow { p.terminate(); check(false, "el programa no termina") }
        return (o.fileHandleForReading.readDataToEndOfFile(), slow ? -1 : p.terminationStatus, Date().timeIntervalSince(t0))
    }
    func nothing(_ r: (out: Data, status: Int32, seconds: Double), _ what: String, within: Double = 1) { check(r.out.isEmpty && r.status == 0 && r.seconds < within, "\(what): \(r.status), \(r.out.count) bytes, \(r.seconds) s") }
    let qs = hook("AskUserQuestion", drinks), bash = hook("Bash", ["command": "ls"])
    nothing(run(qs), "con Macman cerrado no dice nada")
    check(server.start(dir, helper: hash) && ((try? fm.attributesOfItem(atPath: dir + "/" + AskLink.socket))?[.posixPermissions] as? Int) == 0o600, "escucha, solo para el usuario")
    island.prefs.enabled = false
    nothing(run(qs), "con la isla apagada, tampoco")
    island.prefs.enabled = true; island.prefs.eventWaiting = false          // requests without notices
    nothing(run(qs, entry: "sdk-cli"), "un script no espera a nadie")
    nothing(run(hook("AskUserQuestion", drinks, session: "otra")), "una sesión que no existe")
    nothing(run(hook("ExitPlanMode", ["plan": "x"])), "lo que no conoce")
    nothing(run(Data("no es json".utf8)), "ni lo que no entiende")
    nothing(run(hook("Write", ["file_path": "/a", "content": String(repeating: "x", count: AskLink.maxInput)])), "ni lo enorme")
    let yes = run(qs) { _ in
        guard let i = c.items.first else { return check(false, "llega la pregunta") }
        for (step, option) in [(0, 1), (1, 2)] { c.appeared(i, now: Date().addingTimeInterval(-1)); c.pick(option, i); if step == 0 { c.move(1, i) } }
        c.send(i)
    }
    let o = (try? JSONSerialization.jsonObject(with: yes.out)) as? [String: [String: Any]], answers = ((o?["hookSpecificOutput"]?["decision"] as? [String: Any])?["updatedInput"] as? [String: Any])?["answers"] as? [String: String]
    check(answers == ["¿Qué bebida?": "Café", "¿Con qué?": "Limón"] && yes.status == 0, "la respuesta llega a Claude Code: \(String(decoding: yes.out, as: UTF8.self))")
    let no = run(bash) { _ in if let i = c.items.first { c.appeared(i, now: Date().addingTimeInterval(-1)); c.deny(i) } }
    check(String(decoding: no.out, as: UTF8.self).contains(#""behavior":"deny""#), "denegar llega")
    nothing(run(bash) { _ in if let i = c.items.first { c.closed(i) } }, "«Ir» deja la pregunta en la terminal")
    var item: AskItem?
    let esc = run(bash) { p in item = c.items.first; p.terminate() }
    spin { item?.over != nil }
    check(esc.out.isEmpty && item?.over != nil && c.items.isEmpty, "Esc en la terminal retira la tarjeta")
    // Macman hung: it takes the call and says nothing
    server.stop()
    if var at = LineSocket.address(dir + "/" + AskLink.socket) {
        let mute = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &at) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(mute, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        check(bound == 0 && listen(mute, 1) == 0, "un Macman colgado, de prueba")
        nothing(run(bash), "con Macman colgado, la terminal no espera más de dos segundos", within: AskLink.seenWait + 1)
        close(mute); unlink(dir + "/" + AskLink.socket)
    }
    check(server.start(dir, helper: hash), "y vuelve")
    // somebody else at either end
    let fake = dir + "/otro/" + AskLink.program
    try! fm.createDirectory(atPath: dir + "/otro", withIntermediateDirectories: true); try! fm.copyItem(atPath: program, toPath: fake)
    _ = Subprocess.run(["/usr/bin/codesign", "--force", "-s", "-", "--identifier", "tests.answer", "--digest-algorithm", "sha256", "-o", "runtime", fake], timeout: 20)
    try! fm.createSymbolicLink(atPath: dir + "/otro/" + AskLink.socket, withDestinationPath: dir + "/" + AskLink.socket)
    try! fm.copyItem(atPath: dir + "/" + AskLink.pin, toPath: dir + "/otro/" + AskLink.pin)
    nothing(run(qs, at: fake), "otro programa con el mismo nombre no pasa")
    try! Data(repeating: 7, count: 20).write(to: URL(fileURLWithPath: dir + "/" + AskLink.pin))
    var came = false
    nothing(run(qs) { _ in came = !c.items.isEmpty }, "ni se le pregunta a quien no es Macman")
    check(!came, "ni le llega lo que Claude preguntó")
}

/// For tests/app/ask.sh: the server and the real sessions, with nothing on screen. It answers the first
/// request as the buttons do (of permissions, it allows the first and denies the second) and only watches the
/// others, which are answered in the terminal.
@MainActor func askServe(_ dir: String) {
    setbuf(stdout, nil)
    let c = AskCenter.shared, m = IslandController.shared.model
    m.prefs.enabled = true; m.prefs.eventWaiting = false
    guard let program = ProcessInfo.processInfo.environment["MACMAN_ANSWER"], let hash = AskSetup.prepare(URL(fileURLWithPath: program), dir), AskServer.shared.start(dir, helper: hash) else { print("no server"); return }
    SessionWatch.shared.start(); c.start()
    let follow = SessionWatch.shared.$sessions.sink { m.sessions = $0 }
    print("ready team=\(PeerCode.own.team == nil ? "no" : "yes")")
    var n = 0, now: AskItem?, answer: Date?, sent: Date?
    let end = Date().addingTimeInterval(240)
    while Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if let i = now {
            if i.questions.isEmpty, n < 3, let t = answer, Date() >= t, i.over == nil {
                c.appeared(i, now: Date().addingTimeInterval(-1))
                n == 1 ? c.allow(i) : c.deny(i)
            } else if n == 1, !i.questions.isEmpty, let t = answer, Date() >= t, i.over == nil {
                for (step, q) in i.questions.enumerated() {
                    c.appeared(i, now: Date().addingTimeInterval(-1)); c.pick(q.options.count - 1, i)
                    if q.multi { c.pick(0, i) }
                    if step < i.questions.count - 1 { c.move(1, i) }
                }
                c.send(i)
            }
            if let o = i.over {
                if sent == nil { print("over \(n) \(o)"); sent = Date() }
                if i.applied { print("applied \(n) \(o) after \(Int(Date().timeIntervalSince(sent!) * 1000)) ms") }
                if i.applied || n > 1 || Date().timeIntervalSince(sent!) > 6 { (now, sent) = (nil, nil) }
            }
        } else if let i = c.items.first {
            n += 1; now = i; answer = Date().addingTimeInterval(3)
            print("item \(n) questions=\(i.questions.count) multi=\(i.questions.map(\.multi)) block=\(String(describing: i.block))")
        }
    }
    _ = follow
}

if CommandLine.arguments.dropFirst().first == "--sleep" { sleep(5); exit(0) }
if CommandLine.arguments.dropFirst().first == "--island", let dir = CommandLine.arguments.last {      // only its pictures: nothing on screen
    MainActor.assumeIsolated { _ = NSApplication.shared; pictures(dir) }
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "--cost" { MainActor.assumeIsolated { _ = NSApplication.shared; costOfIsland() }; exit(0) }
if CommandLine.arguments.dropFirst().first == "--app", let dir = CommandLine.arguments.last {
    UserDefaults.standard.register(defaults: ["onboarded": true, "ApplePersistenceIgnoreState": true])
    LookApp.dir = dir
    LookApp.main()
}
#if SHOTS
if CommandLine.arguments.dropFirst().first == "--shots" { MainActor.assumeIsolated { _ = NSApplication.shared; showcase(CommandLine.arguments[2]) }; exit(0) }
#endif
if CommandLine.arguments.dropFirst().first == "--ask" { MainActor.assumeIsolated { askServe(CommandLine.arguments[2]) }; exit(0) }
if CommandLine.arguments.dropFirst().first == "--window" {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let w = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        w.alphaValue = 0.01; w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(8))
    }
    exit(0)
}
workTests(); tailOfSessionTests(); reminderTests(); tailCost(); talkCost(); askTests(); limitTests(); islandKeyTests(); summaryTests(); profileTests(); boardTests(); helperTests(); proposalTests(); mediaTests(); moodTests(); tabTests(); talkKeyTests(); orderKeyTests(); tailTests(); orderTests(); taskTests(); englishTests(); placeTests(); textTests(); sessionTests(); trendTests(); prefsTests(); activeTimeTests(); reportTests(); homeTests()
pomodoroCountTests(); pomodoroVoiceTests(); callTests(); heldTests()
MainActor.assumeIsolated {
    _ = NSApplication.shared
    sizeTests()
    pomodoroTests()
    videoTests()
    countTests()
    sessionProposalTests()
    newsTests()

    askCenterTests()
    askHelperTests()
    panelTests()
    talkTests()
    updateTests()

    swipeTests()
    hotKeyTests()
    livePasses()
    readerTest()
    windowTest()
    quietTests()
    raiseTest()
    if CommandLine.arguments.count > 1 { activeTimePicture(CommandLine.arguments[1]); pictures(CommandLine.arguments[1]); focusPictures(CommandLine.arguments[1]); settingsPictures(CommandLine.arguments[1]); askSettingsPicture(CommandLine.arguments[1]); panelPictures(CommandLine.arguments[1]); updatePicture(CommandLine.arguments[1]) }
}
print(failures == 0 ? "Swift: OK" : "Swift: \(failures) fallos")
exit(failures == 0 ? 0 : 1)
