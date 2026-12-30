import Foundation
import SwiftUI

// Chat with the watchman through the user's own subscription (no API key): the app runs the local
// `claude` CLI (print mode, stream-json) or `codex exec --json` (ChatGPT login), with only the
// mac-care MCP tools and a plain-language system prompt.
// The assistant only reads: the two tools that change something
// (chatDeniedTools) are denied, and actions go through the app's own buttons. So do
// the changes it proposes for the island (IslandProposal.swift) and the sessions to close (SessionProposal.swift).

struct ChatMessage: Identifiable {
    enum Role { case user, assistant, notice }
    let id = UUID()
    let role: Role
    var text: String
    var tools: [String] = []
    var signInAccount: String? = nil   // notice with an "Iniciar sesión" button
    var proposal: IslandProposal? = nil
    var sessions: SessionProposal? = nil
}

let toolLabels: [String: String] = [
    "mac_health": L("revisando la salud del Mac"),
    "top_apps": L("mirando qué apps consumen más"),
    "list_agents": L("mirando las sesiones de IA"),
    "ai_usage": L("calculando el gasto de IA"),
    "plan_limits": L("consultando los límites del plan"),
    "metrics_history": L("leyendo el historial"),
    "recommendations": L("preparando consejos"),
    "disk_report": L("analizando el disco"),
    "recent_alerts": L("leyendo los avisos"),
    "crash_history": L("revisando reinicios"),
    "process_info": L("investigando un proceso"),
    "stop_process": L("preparando detener un proceso"),
    "clean_regenerable": L("preparando la limpieza"),
    "pause_process": L("preparando una pausa"),
    "resume_process": L("preparando reanudar lo pausado"),
    "explore_docker": L("revisando Docker"),
    "explore_databases": L("revisando las bases de datos"),
    "explore_projects": L("revisando tus proyectos"),
    "security_audit": L("revisando la seguridad"),
    "explore_ports": L("revisando los puertos"),
    "explore_worktrees": L("revisando las copias de trabajo"),
    "mac_specs": L("leyendo las características del Mac"),
    "active_time": L("sumando tu tiempo en el Mac"),
    "disk_space": L("midiendo el disco"),
    "smart_care_report": L("leyendo el informe semanal"),
    "island_settings": L("leyendo los ajustes de la isla"),
    "propose_island": L("preparando cambios en la isla"),
    "propose_sessions": L("buscando esa sesión"),
]

/// The tools that change something: in the app, actions go through its own buttons.
let chatDeniedTools = ["stop_process", "clean_regenerable", "pause_process", "resume_process"]

let chatSystemPrompt = L("""
Eres Macman, el vigilante de este Mac. Hablas con una persona que puede no ser técnica.
- Responde en español, claro y breve: primero la respuesta, luego 1-3 pasos concretos. Evita jerga; si usas un término técnico, explícalo en pocas palabras.
- Formato: texto y listas cortas con guiones; **negritas** para lo importante. Nunca uses tablas ni encabezados (la ventana no los muestra).
- Usa siempre las herramientas mac-care para obtener datos reales; nunca inventes cifras.
- Los montos de IA son "equivalentes a precio de API": con suscripción no es lo que se paga. Los límites reales del plan están en plan_limits.
- Solo puedes consultar: no detienes procesos ni borras nada. Para actuar, indica el botón de la app: **Espacio → Liberar espacio** para limpiar, **Sesiones → Detener** (o Pausar/Cerrar) para procesos y sesiones de IA.
- Sí puedes personalizar la isla (la barra negra de arriba): qué medidores se ven y en qué lado, las caras, el estilo, los botones, los avisos y el perfil (Normal, Programar, Reunión, Batería). Mira primero island_settings y llama a propose_island solo con lo que cambia. No se aplica solo: la app muestra el cambio con un botón **Aplicar**; dilo en una frase corta, sin repetir la lista. Si piden algo que esas opciones no permiten, dilo y ofrece lo más parecido.
- Si piden cerrar sesiones de Claude o Codex, o ir a una, averigua cuáles en list_agents (age_s: cuánto llevan abiertas; idle_s: cuánto sin uso) y llama a propose_sessions con sus pid. No se cierran solas: la app enseña el botón para confirmarlo; dilo en una frase. Ten en cuenta lo que se acaba de hablar: «la más antigua», «esa» o «la segunda» se refieren a eso. Si hay una lectura razonable, propónla en vez de preguntar.
""")

/// Paths of CLIs found through the login shell (slow), kept for the app's lifetime.
enum BinaryCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var paths: [String: String] = [:]
    static func get(_ name: String) -> String? { lock.lock(); defer { lock.unlock() }; return paths[name] }
    static func set(_ name: String, _ path: String) { lock.lock(); paths[name] = path; lock.unlock() }
}

@MainActor
final class ChatStore: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var running = false
    @Published var account = "personal"
    @Published var model = "sonnet"
    @Published var lastLimits: [String: LimitWindow] = [:]

    private var process: Process?
    private var sessionIds: [String: String] = [:]   // per account
    private var buffer = Data()
    private var runId = 0                  // output of a stopped run must not leak into the next one
    private var eofSeen = false, exited = false
    private var unknown: [String: Any]?    // sessions proposed that the app does not know (yet)
    let root: String

    init(root: String) { self.root = root }

    static let codexAccount = "codex"
    var isCodex: Bool { AccountsStore.isCodex(account) }
    var configDir: String { AccountsStore.configDir(account) }

    /// Where a CLI is installed. Known folders first; otherwise the user's login shell (which
    /// knows nvm/asdf paths), off the main thread with a timeout. Found paths are cached.
    nonisolated static func binary(_ name: String) async -> String? {
        let home = NSHomeDirectory()
        for c in [home + "/.local/bin/" + name, "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name]
        where FileManager.default.isExecutableFile(atPath: c) { return c }
        if let c = BinaryCache.get(name), FileManager.default.isExecutableFile(atPath: c) { return c }
        let found: String? = await Task.detached {
            guard let r = Subprocess.run(["/bin/zsh", "-l", "-c", "command -v " + name], timeout: 5) else { return nil }
            // a login shell may print banners: the path is the last non-empty line
            let last = String(data: r.out, encoding: .utf8)?.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
            guard let last, last.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: last) else { return nil }
            return last
        }.value
        if let found { BinaryCache.set(name, found) }
        return found
    }

    /// It can answer: its session has not expired.
    static func ready(_ a: String, _ limits: [String: AccountLimit]) -> Bool { limits[a]?.loggedIn != false && limits[a]?.status != "expired" }

    /// The ready Claude account with the most weekly room left; without Claude, ChatGPT.
    static func best(_ limits: [String: AccountLimit]) -> String? {
        let all = limits.keys.sorted().filter { ready($0, limits) }
        return all.filter { !AccountsStore.isCodex($0) }
            .min { (limits[$0]?.windows?["seven_day"]?.used_pct ?? 0) < (limits[$1]?.windows?["seven_day"]?.used_pct ?? 0) } ?? all.first
    }

    /// The conversation that was here before `adopt`.
    @Published private(set) var previous: (account: String, messages: [ChatMessage], session: String?)?

    func restorePrevious() {
        guard let p = previous else { return }
        stop()
        (account, messages, previous) = (p.account, p.messages, nil)
        sessionIds[account] = p.session
    }

    /// Carries on a conversation started somewhere else. What was here is kept: if it is the same
    /// conversation, only what is new is added; if not, it can be brought back.
    func adopt(_ other: ChatStore) {
        guard !other.messages.isEmpty, !other.running else { return }
        let known = Set(messages.map(\.id))
        if account == other.account, other.messages.contains(where: { known.contains($0.id) }) {
            stop()
            messages += other.messages.filter { !known.contains($0.id) }
            sessionIds[account] = other.sessionIds[account]
            return
        }
        stop()
        previous = messages.isEmpty ? nil : (account, messages, sessionIds[account])
        account = other.account
        messages = other.messages
        sessionIds[account] = other.sessionIds[account]
    }

    func newConversation() {
        stop()
        previous = nil
        messages = []
        sessionIds[account] = nil
    }

    func stop() {
        runId += 1   // late output and the exit of the stopped run are ignored
        process?.terminate()
        process = nil
        running = false
    }

    /// `context`: the module on screen, so answers start from what the user is looking at. `note`: how to answer.
    func send(_ text: String, context: String? = nil, note: String? = nil) {
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shown.isEmpty, !running else { return }
        messages.append(ChatMessage(role: .user, text: shown))
        let text = context.map { L("[El usuario está viendo la sección «\($0)» de Macman.]\n") + shown } ?? note.map { "[\($0)]\n" + shown } ?? shown
        running = true
        unknown = nil
        runId += 1
        let run = runId
        let codex = isCodex
        Task {
            let bin = await ChatStore.binary(codex ? "codex" : "claude")
            guard run == runId else { return }   // stopped while looking
            guard let bin else {
                running = false
                messages.append(ChatMessage(role: .notice, text: codex
                    ? L("No encontré Codex en este Mac. Instálalo con: brew install codex (y luego codex login).")
                    : L("No encontré Claude Code en este Mac. Instálalo desde claude.com/claude-code y vuelve a intentarlo.")))
                return
            }
            launch(bin: bin, text: text, run: run)
        }
    }

    private func launch(bin: String, text: String, run: Int) {
        let state = NSHomeDirectory() + "/Library/Application Support/mac-care"
        let cwd = state + "/chat"
        try? FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        IslandPrefs.publish(to: state)
        let mcpConfig = state + "/mcp-chat.json"
        let cfg = ["mcpServers": ["mac-care": ["command": Paths.python, "args": ["-I", "-B", root + "/bin/mcp_server.py", "--app"]]]]
        if let data = try? JSONSerialization.data(withJSONObject: cfg) {
            try? data.write(to: URL(fileURLWithPath: mcpConfig))
        }
        var args: [String]
        if isCodex {
            // codex exec: no system-prompt flag, so the instructions open the first turn; the
            // mac-care server is injected with -c and the user's own config/MCPs are ignored.
            // Read-only: Codex's own shell tools are switched off (features shell_tool and
            // unified_exec), the sandbox is read-only in case one remains, and the mac-care
            // tools that change something are disabled. `sandbox_mode` goes through -c because
            // `exec resume` has no -s flag. The prompt goes after `--` so a leading "-" is text.
            let effort = ["haiku": "low", "sonnet": "medium", "opus": "high"][model] ?? "medium"
            let common = ["--json", "--skip-git-repo-check", "--ignore-user-config",
                          "--disable", "shell_tool", "--disable", "unified_exec",
                          "-c", "sandbox_mode=\"read-only\"",
                          "-c", "mcp_servers.mac-care.command=\"\(Paths.python)\"",
                          "-c", "mcp_servers.mac-care.args=[\"-I\",\"-B\",\"\(root)/bin/mcp_server.py\",\"--app\"]",
                          "-c", "mcp_servers.mac-care.disabled_tools=[\"\(chatDeniedTools.joined(separator: "\",\""))\"]",
                          "-c", "approval_policy=\"never\"",
                          "-c", "model_reasoning_effort=\"\(effort)\""]
            if let tid = sessionIds[account] {
                args = ["exec", "resume"] + common + ["--", tid, text]
            } else {
                args = ["exec", "-C", cwd] + common + ["--", chatSystemPrompt + L("\n\nPregunta: ") + text]
            }
        } else {
            // Only the mac-care tools, minus the ones that change something (deny wins over allow).
            // The prompt goes last, after `--`, so a message starting with "-" is not a flag.
            args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--model", model, "--tools", "", "--allowedTools", "mcp__mac-care",
                    "--disallowedTools"] + chatDeniedTools.map { "mcp__mac-care__" + $0 } + [
                    "--mcp-config", mcpConfig, "--strict-mcp-config", "--setting-sources", "",
                    "--system-prompt", chatSystemPrompt]
            if let sid = sessionIds[account] { args += ["--resume", sid] }
            args += ["--", text]
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        env[isCodex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"] = configDir
        env["MAC_CARE_CHILD"] = "1"   // agents.py leaves the app's own assistant out of the sessions list
        env["PATH"] = Paths.childPATH
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice   // codex exec waits on stdin if it is left open
        messages.append(ChatMessage(role: .assistant, text: ""))
        buffer = Data()
        eofSeen = false
        exited = false
        // The main queue keeps chunks in order; finished() waits for both EOF and the exit, so
        // the last chunk is always processed before the run is closed.
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil }   // EOF: stop polling
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.runId == run else { return }
                    if chunk.isEmpty { self.eofSeen = true; self.finishIfDone() } else { self.consume(chunk) }
                }
            }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.runId == run else { return }
                    self.exited = true
                    self.finishIfDone()
                }
            }
            // a grandchild holding stdout open must not leave the chat "thinking" forever
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    guard let self, self.runId == run, !self.eofSeen else { return }
                    self.eofSeen = true
                    self.finishIfDone()
                }
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            running = false
            messages[messages.count - 1].text = L("No pude iniciar \(isCodex ? "Codex" : "Claude"): \(error.localizedDescription)")
        }
    }

    private func finishIfDone() {
        if eofSeen && exited { finished() }
    }

    private func consume(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { handle(obj) }
        }
    }

    private func appendText(_ s: String) {
        guard let i = messages.indices.last, messages[i].role == .assistant else { return }
        messages[i].text += s
    }

    func proposal(of id: UUID) -> Binding<IslandProposal>? {
        guard let p = messages.first(where: { $0.id == id })?.proposal else { return nil }
        return Binding(get: { self.messages.first { $0.id == id }?.proposal ?? p },
                       set: { v in if let i = self.messages.firstIndex(where: { $0.id == id }) { self.messages[i].proposal = v } })
    }

    private func addTool(_ raw: String, _ input: Any? = nil) {
        let name = raw.replacingOccurrences(of: "mcp__mac-care__", with: "")
        guard let i = messages.indices.last else { return }
        // checked here again: what the model sends is only a request (the last valid one counts)
        if name == IslandProposal.tool, let args = input as? [String: Any], let p = IslandProposal(args) { messages[i].proposal = p }
        if name == SessionProposal.tool, let args = input as? [String: Any] {
            if let p = SessionProposal(args, open: IslandController.shared.model.sessions) { messages[i].sessions = p } else { unknown = args }
        }
        messages[i].tools.append(toolLabels[name] ?? name)
        if !messages[i].text.isEmpty, !messages[i].text.hasSuffix("\n\n") { messages[i].text += "\n\n" }
    }

    /// codex exec --json events: thread.started, item.started/completed (agent_message,
    /// mcp_tool_call, reasoning…), turn.completed, turn.failed, error (transient retries).
    private func handleCodex(_ e: [String: Any]) {
        switch e["type"] as? String {
        case "thread.started":
            if let tid = e["thread_id"] as? String { sessionIds[account] = tid }
        case "item.started":
            if let item = e["item"] as? [String: Any], item["type"] as? String == "mcp_tool_call" {
                addTool(item["tool"] as? String ?? L("herramienta"), item["arguments"])
            }
        case "item.completed":
            if let item = e["item"] as? [String: Any], item["type"] as? String == "agent_message",
               let t = item["text"] as? String {
                if let i = messages.indices.last, !messages[i].text.isEmpty { messages[i].text += "\n\n" }
                appendText(t)
            }
        case "turn.failed":
            let msg = (e["error"] as? [String: Any])?["message"] as? String ?? L("Codex devolvió un error.")
            let auth = msg.contains("401") || msg.lowercased().contains("unauthorized")
            messages.append(ChatMessage(role: .notice,
                                        text: auth ? L("La sesión de ChatGPT (Codex) venció.") : msg,
                                        signInAccount: auth ? ChatStore.codexAccount : nil))
        default:
            break
        }
    }

    private func handle(_ e: [String: Any]) {
        if isCodex { handleCodex(e); return }
        switch e["type"] as? String {
        case "system":
            if e["subtype"] as? String == "init", let sid = e["session_id"] as? String { sessionIds[account] = sid }
        case "stream_event":
            if let ev = e["event"] as? [String: Any], ev["type"] as? String == "content_block_delta",
               let d = ev["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String {
                appendText(t)
            }
        case "assistant":
            let content = (e["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for block in content where block["type"] as? String == "tool_use" {
                addTool(block["name"] as? String ?? "", block["input"])   // also starts a new paragraph
            }
        case "rate_limit_event":
            if let info = e["rate_limit_info"] as? [String: Any], let w = info["unifiedWindows"] as? [String: [String: Any]] {
                var out: [String: LimitWindow] = [:]
                for (k, v) in w {
                    out[k] = LimitWindow(used_pct: Int(((v["utilization"] as? Double) ?? 0) * 100),
                                         resets_at: v["resetsAt"] as? Double)
                }
                lastLimits = out
            }
        case "result":
            if e["is_error"] as? Bool == true || (e["subtype"] as? String ?? "success") != "success" {
                let msg = e["result"] as? String ?? L("Claude devolvió un error.")
                let lower = msg.lowercased()
                let auth = lower.contains("login") || lower.contains("auth") || lower.contains("401")
                messages.append(ChatMessage(role: .notice,
                                            text: auth ? L("La cuenta \(account) de Claude no tiene sesión activa.") : msg,
                                            signInAccount: auth ? account : nil))
            }
        default:
            break
        }
    }

    private func finished() {
        process = nil
        guard let args = unknown, let i = messages.indices.last, messages[i].sessions == nil else { unknown = nil; return ended() }
        // sessions the app did not know: a Codex one is only seen when the engine looks
        unknown = nil
        let run = runId, id = messages[i].id
        Task {
            await Store.shared.loadFull()
            guard run == runId, let i = messages.firstIndex(where: { $0.id == id }) else { return }
            messages[i].sessions = SessionProposal(args, open: IslandController.shared.model.sessions)
            if messages[i].sessions == nil { messages[i].text += L("\n\nNo puedo enseñarte el botón: esa sesión no está en una terminal. Mírala en Sesiones de IA.") }
            ended()
        }
    }

    private func ended() {
        running = false
        if let i = messages.indices.last, messages[i].role == .assistant, messages[i].text.isEmpty, messages[i].tools.isEmpty {
            messages[i].text = isCodex
                ? L("No hubo respuesta. Revisa que Codex tenga sesión iniciada (en Terminal: codex login).")
                : L("No hubo respuesta. Revisa que la cuenta \(account) tenga sesión iniciada en Claude Code.")
        }
    }
}

// MARK: - View

struct ChatView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var auth: AccountsStore
    @ObservedObject private var router = Router.shared
    @State private var input = ""
    @State private var useContext = true

    var section: Section { router.section ?? .home }
    var limits: [String: AccountLimit] { store.full?.agents.limits?.accounts ?? [:] }

    /// Claude accounts first, then Codex; ready accounts before signed-out ones.
    var accounts: [String] {
        let keys = limits.keys.sorted()
        let ordered = keys.filter { !AccountsStore.isCodex($0) } + keys.filter { AccountsStore.isCodex($0) }
        return ordered.isEmpty ? ["personal"] : ordered.sorted { ready($0) && !ready($1) }
    }

    func ready(_ a: String) -> Bool { ChatStore.ready(a, limits) }
    var bestAccount: String? { ChatStore.best(limits) }

    /// Another account is another conversation.
    private func choose(_ a: String) {
        guard a != chat.account else { return }
        chat.account = a
        chat.newConversation()
    }

    private func adoptVoice() {
        guard router.adoptVoice else { return }
        router.adoptVoice = false
        chat.adopt(VoiceAssistant.shared.chat)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            signedOutBanner
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if chat.previous != nil {
                            Button { chat.restorePrevious() } label: { Label("Volver a la conversación anterior", systemImage: "arrow.uturn.backward") }.buttonStyle(.link)
                        }
                        if chat.messages.isEmpty { emptyState }
                        ForEach(chat.messages) { m in bubble(m).id(m.id) }
                        if chat.running {
                            HStack { ProgressView().controlSize(.small); Text("Pensando…").foregroundStyle(.secondary) }.id("typing")
                        }
                    }
                    .padding(14)
                }
                .onChange(of: chat.messages.count) { _, _ in proxy.scrollTo(chat.messages.last?.id, anchor: .bottom) }
                .onChange(of: chat.messages.last?.text) { _, _ in proxy.scrollTo(chat.messages.last?.id, anchor: .bottom) }
            }
            Divider()
            inputBar
        }
        .onAppear {
            if !ready(chat.account) || limits[chat.account] == nil, let b = bestAccount { choose(b) }
            askPending()
            adoptVoice()
        }
        .onChange(of: router.adoptVoice) { _, _ in adoptVoice() }
        .onChange(of: router.pendingQuestion) { _, _ in askPending() }
    }

    private var header: some View {
        let id = store.identity(chat.account)
        return HStack(spacing: DS.Space.s) {
            Text("Asistente").font(.headline).lineLimit(1)
            Spacer(minLength: DS.Space.xs)
            // outside the Menu label: macOS turns that label into a pop-up button that drops the
            // frame, so the logo showed at its full size
            AccountAvatar(id: id, size: 16)
            Menu {
                ForEach(accounts, id: \.self) { a in
                    Button(accountLabel(a)) { choose(a) }
                }
            } label: {
                Text(id.name).lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Cuenta que responde")
            Menu {
                Button("Rápido (gasta menos)") { chat.model = "haiku" }
                Button("Equilibrado") { chat.model = "sonnet" }
                Button("Potente") { chat.model = "opus" }
            } label: {
                Text(["haiku": L("Rápido"), "sonnet": L("Equilibrado"), "opus": L("Potente")][chat.model] ?? chat.model)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Modelo")
            Button { chat.newConversation() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless).help("Nueva conversación")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func accountLabel(_ a: String) -> String {
        let id = store.identity(a)
        var parts = [(id.isCodex ? "ChatGPT · " : "Claude · ") + (id.isCodex ? (id.plan ?? id.name) : id.name)]
        if !ready(a) {
            parts.append(limits[a]?.status == "expired" ? L("sesión vencida") : L("sin sesión"))
        } else if let w = limits[a]?.windows?["seven_day"] {
            parts.append(L("semana \(w.used_pct)%"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var signedOutBanner: some View {
        if !ready(chat.account), limits[chat.account] != nil {
            let id = store.identity(chat.account)
            VStack(alignment: .leading, spacing: 8) {
                Text(limits[chat.account]?.status == "expired" ? "La sesión de \(id.name) venció" : "\(id.name) no tiene sesión iniciada")
                    .font(.callout.weight(.semibold))
                HStack {
                    if auth.inProgress == chat.account {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Iniciar sesión") { auth.signIn(chat.account, email: id.email) { Task { await store.refreshLimits() } } }
                            .buttonStyle(.borderedProminent)
                    }
                    if let b = bestAccount { Button("Usar \(store.identity(b).name)") { choose(b) } }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.10), in: .rect(cornerRadius: 10))
            .padding(12)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pregúntame sobre tu Mac").font(.title3.weight(.semibold))
            Text("Respondo con datos reales de este Mac y puedo ayudarte a liberar espacio, cerrar lo que sobra, entender qué pasa o personalizar la isla. Uso tu propia suscripción (\(store.identity(chat.account).name)).")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Sobre \(section.title)").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
            ForEach(section.suggestions, id: \.self) { s in
                Button { if ready(chat.account) { chat.send(s, context: section.title) } } label: {
                    Text(s).frame(maxWidth: .infinity, alignment: .leading).padding(DS.Space.m)
                        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.row))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func bubble(_ m: ChatMessage) -> some View {
        switch m.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(m.text).padding(10).background(Color.accentColor.opacity(0.16), in: .rect(cornerRadius: 12)).textSelection(.enabled)
            }
        case .assistant:
            if !m.text.isEmpty || !m.tools.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if !m.tools.isEmpty {
                        DisclosureGroup("Consultó \(Set(m.tools).count) \(Set(m.tools).count == 1 ? L("fuente") : L("fuentes"))") {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(Set(m.tools)).sorted(), id: \.self) { t in
                                    Label(t, systemImage: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    if !m.text.isEmpty {
                        Text(inlineMarkdown(m.text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let p = chat.proposal(of: m.id) { ProposalCard(proposal: p) }
                    if let p = m.sessions { SessionCard(proposal: p) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .notice:
            VStack(alignment: .leading, spacing: 6) {
                Label(m.text, systemImage: "exclamationmark.bubble").foregroundStyle(.orange)
                if let acc = m.signInAccount {
                    Button("Iniciar sesión") { auth.signIn(acc) { Task { await store.refreshLimits() } } }
                        .disabled(auth.inProgress != nil)
                }
            }
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if useContext {
                HStack(spacing: 4) {
                    Image(systemName: section.icon)
                    Text("Viendo: \(section.title)")
                    Button { useContext = false } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.background.secondary, in: .capsule)
            }
            HStack(spacing: 8) {
                TextField("Escribe tu pregunta…", text: $input, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...5)
                    .padding(9).background(.background.secondary, in: .rect(cornerRadius: 10))
                    .onSubmit(send)
                if chat.running {
                    Button("Detener") { chat.stop() }
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.plain).disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || !ready(chat.account))
                }
            }
        }
        .padding(12)
        .onChange(of: router.section) { _, _ in useContext = true }
    }

    /// A question handed over by a notification, a tip or a category ("Preguntar").
    private func askPending() {
        guard let q = router.pendingQuestion else { return }
        router.pendingQuestion = nil
        if !ready(chat.account), let b = bestAccount { chat.account = b }
        chat.newConversation()
        chat.send(q, context: section.title)
    }

    private func send() {
        guard ready(chat.account) else { return }
        let t = input
        input = ""
        chat.send(t, context: useContext ? section.title : nil)
    }
}

struct FlowChips: View {
    let items: [String]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(Set(items)).sorted(), id: \.self) { t in
                Label(t, systemImage: "magnifyingglass").font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.purple.opacity(0.12), in: .capsule).foregroundStyle(.purple)
            }
        }
    }
}
