import AppKit
import SwiftUI

/// Closing AI sessions, or going to one, asked for in words ("cierra la más antigua"). The assistant only
/// says which (its propose_sessions tool changes nothing); the app checks them, shows what they are and
/// closes them when the user presses the button.
struct SessionProposal {
    static let tool = "propose_sessions"
    enum Action: String { case close, go }
    let action: Action
    let sessions: [LiveSession]

    init(_ action: Action, _ sessions: [LiveSession]) { self.action = action; self.sessions = sessions }

    /// nil unless every one of them is open.
    init?(_ args: [String: Any], open: [LiveSession]) {
        guard let a = (args["action"] as? String).flatMap(Action.init), let pids = args["pids"] as? [Int], !pids.isEmpty, Set(pids).count == pids.count else { return nil }
        let found = pids.compactMap { p in open.first { $0.pid == p } }
        guard found.count == pids.count, a == .close || found.count == 1 else { return nil }
        self.init(a, found)
    }

    var button: String { action == .go ? L("Ir") : (sessions.count == 1 ? L("Cerrar \(sessions[0].title == nil ? sessions[0].project : L("la sesión"))") : L("Cerrar las \(sessions.count)")) }

    /// From what the app knows, not from what the assistant says: two sessions can share a project.
    func question(now: Date = Date()) -> String {
        func about(_ s: LiveSession) -> String {
            var facts: [String] = (s.title == nil ? [] : [s.project]) + (s.provider == .codex ? ["Codex"] : [])
            if let o = s.startedAt { facts.append(L("abierta hace ") + fmtSpan(max(0, Int((now.timeIntervalSince1970 - o / 1000).rounded())))) }
            if s.isBusy { facts.append(L("**trabajando ahora: se interrumpirá**")) }
            else if s.isWaiting { facts.append(L("**espera tu respuesta**")) }
            else if let q = s.since { facts.append(L("sin uso desde hace ") + fmtSpan(max(0, Int(now.timeIntervalSince(q).rounded())))) }
            return "**\(s.label)**" + (facts.isEmpty ? "" : " (" + facts.joined(separator: ", ") + ")")
        }
        if action == .go { return L("Ir a ") + about(sessions[0]) }
        if sessions.count > 3 {              // too many to describe on the island: what matters goes first
            let busy = sessions.filter(\.isBusy).count, waiting = sessions.filter(\.isWaiting).count
            var warn: [String] = []
            if busy > 0 { warn.append(busy == 1 ? L("1 está trabajando y se interrumpirá") : L("\(busy) están trabajando y se interrumpirán")) }
            if waiting > 0 { warn.append(waiting == 1 ? L("1 espera tu respuesta") : L("\(waiting) esperan tu respuesta")) }
            return L("¿Cierro estas \(sessions.count) sesiones? ") + (warn.isEmpty ? "" : "**" + warn.joined(separator: "; ") + ".** ") + sessions.map(\.label).joined(separator: ", ")
                + L(". Las conversaciones quedan guardadas.")
        }
        return (sessions.count == 1 ? L("¿Cierro ") : L("¿Cierro estas \(sessions.count) sesiones? ")) + sessions.map(about).joined(separator: ", ") + (sessions.count == 1 ? "?" : ".")
            + L(" La conversación queda guardada.")
    }

    /// Closes the ones that are still the same session. `resume`: the commands that bring them back.
    @MainActor func close() async -> (text: String, ok: Bool, resume: String) {
        let root = Paths.root, open = IslandController.shared.model.sessions
        var closed: [String] = [], resume: [String] = [], problem: String?
        for s in sessions {
            guard open.contains(where: { $0.id == s.id && $0.pid == s.pid }) else { problem = L("\(s.project) ya no estaba abierta."); continue }
            let data = await Task.detached { Store.run(root, ["session", "close", String(s.pid)]) }.value
            let r = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if r["ok"] as? Bool == true { closed.append(s.label); (r["resume"] as? String).map { resume.append($0) } } else { problem = r["error"] as? String ?? L("No pude cerrar \(s.project).") }
        }
        Store.shared.refreshFull()
        let done = closed.isEmpty ? nil : (closed.count == 1 ? L("Cerré **\(closed[0])**.") : L("Cerré \(closed.count) sesiones: \(closed.joined(separator: ", "))."))
        return ([done, problem].compactMap { $0 }.joined(separator: " "), problem == nil, resume.joined(separator: "\n"))
    }
}

func copyText(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

/// The same proposal in the app's chat.
struct SessionCard: View {
    let proposal: SessionProposal
    @State private var result: (text: String, ok: Bool, resume: String)?
    @State private var working = false
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(inlineMarkdown(result?.text ?? proposal.question())).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let r = result {
                if !r.resume.isEmpty { Button("Copiar el comando para retomarla") { copyText(r.resume) } }
            } else {
                Button(proposal.button, role: proposal.action == .close ? .destructive : nil) {
                    if proposal.action == .go { IslandController.shared.goTo(proposal.sessions[0]); return }
                    working = true
                    Task { result = await proposal.close(); working = false }
                }
                .disabled(working)
            }
        }
        .padding(DS.Space.m).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: DS.Radius.row))
    }
}
