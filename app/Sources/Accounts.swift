import AppKit
import SwiftUI

// Sign in to Claude (per account, via CLAUDE_CONFIG_DIR) and to ChatGPT (Codex) from the app.
// Both CLIs run a browser OAuth flow: we start them headless, open the URL they print, and wait.
// If a CLI needs a terminal (e.g. asks to paste a code), we fall back to opening Terminal.

@MainActor
final class AccountsStore: ObservableObject {
    @Published var inProgress: String?      // account being signed in
    @Published var message: String?
    private var failures: [String: Int] = [:]   // failed sign-ins in a row, per account

    nonisolated static func isCodex(_ account: String) -> Bool { account == "codex" || account.hasPrefix("codex-") }

    /// Claude: ~/.claude (personal) or ~/.claude-<name>. Codex: ~/.codex or ~/.codex-<name>.
    nonisolated static func configDir(_ account: String) -> String {
        let home = NSHomeDirectory()
        if isCodex(account) { return account == "codex" ? home + "/.codex" : home + "/." + account }
        return account == "personal" ? home + "/.claude" : home + "/.claude-" + account
    }

    /// Creates the account folder (so mac-care detects it) and signs in.
    func addAccount(codex: Bool, _ rawName: String, onDone: @escaping () -> Void) {
        let name = rawName.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        guard !name.isEmpty, name != "personal", !name.hasPrefix("codex") else {
            message = L("Usa un nombre corto sin espacios, por ejemplo: trabajo")
            return
        }
        let key = codex ? "codex-" + name : name
        let dir = AccountsStore.configDir(key) + (codex ? "" : "/projects")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        signIn(key, onDone: onDone)
    }

    func signIn(_ account: String, email: String? = nil, onDone: @escaping () -> Void) {
        let isCodex = AccountsStore.isCodex(account)
        inProgress = account
        Task {
            guard let bin = await ChatStore.binary(isCodex ? "codex" : "claude") else {
                inProgress = nil
                message = isCodex ? L("Falta Codex: instálalo con brew install codex.") : L("Falta Claude Code: instálalo desde claude.com/claude-code.")
                return
            }
            startLogin(bin: bin, account: account, email: email, onDone: onDone)
        }
    }

    private var login: Process?

    /// The CLI waits for the browser for ever: closing that tab would leave the card spinning.
    func cancelSignIn() { login?.terminate() }

    /// Output and exit of one login run; it is judged once both the EOF and the exit arrived.
    private final class LoginRun {
        var transcript = ""
        var opened = false
        var eof = false
        var status: Int32?
    }

    private func startLogin(bin: String, account: String, email: String?, onDone: @escaping () -> Void) {
        let isCodex = AccountsStore.isCodex(account)
        var args = isCodex ? ["login"] : ["auth", "login", "--claudeai"]
        if !isCodex, let email, !email.isEmpty { args += ["--email", email] }
        var env = ProcessInfo.processInfo.environment
        env[isCodex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"] = AccountsStore.configDir(account)
        env["PATH"] = Paths.childPATH

        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        let run = LoginRun()
        let finish = { [weak self] in
            guard let self, run.eof, let status = run.status else { return }
            self.inProgress = nil
            self.login = nil
            if p.terminationReason == .uncaughtSignal {
                self.message = L("Se canceló el inicio de sesión.")
            } else if status == 0 {
                self.message = L("Sesión iniciada en \(isCodex ? L("ChatGPT (Codex)") : account).")
                onDone()
                self.failures[account] = nil
            } else if AccountsStore.needsTerminal(run.transcript) || self.failures[account, default: 0] >= 1 {
                // second failure in a row: Terminal shows what the CLI is asking for
                self.failures[account] = nil
                self.openInTerminal(bin: bin, args: args, account: account)
            } else {
                self.failures[account, default: 0] += 1
                self.message = L("No se pudo iniciar sesión. Inténtalo de nuevo; si vuelve a fallar, lo abriré en Terminal.")
            }
        }
        // The main queue keeps output and exit in order.
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }   // EOF: stop polling
            let s = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if data.isEmpty { run.eof = true; finish(); return }
                    run.transcript += s
                    if !run.opened, let r = run.transcript.range(of: #"https://\S+"#, options: .regularExpression),
                       let url = URL(string: String(run.transcript[r])) {
                        run.opened = true   // most CLIs open the browser themselves; opening it again is harmless
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { run.status = status; finish() } }
        }
        do {
            try p.run()
            login = p
            message = L("Completa el inicio de sesión en el navegador…")
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak p] in if p?.isRunning == true { p?.terminate() } }
        } catch {
            inProgress = nil
            message = L("No pude iniciar el proceso de inicio de sesión.")
        }
    }

    /// The CLI stopped because it wanted a terminal: to paste a code by hand, or no TTY.
    nonisolated static func needsTerminal(_ transcript: String) -> Bool {
        let lower = transcript.lowercased()
        return ["paste the code", "paste code", "paste this code", "paste the authorization", "authorization code",
                "enter the code", "not a tty", "stdin is not a terminal", "raw mode is not supported", "requires a tty",
                "interactive terminal"].contains { lower.contains($0) }
    }

    /// Fallback: run the same login command in Terminal, where the CLI can ask for input. The
    /// command is single-quoted for the shell and handed to AppleScript as an argument, so no
    /// account or path name can break out of either.
    func openInTerminal(bin: String, args: [String], account: String?) {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let envPart = account.map { (AccountsStore.isCodex($0) ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR") + "=" + q(AccountsStore.configDir($0)) + " " } ?? ""
        let cmd = envPart + ([bin] + args).map(q).joined(separator: " ")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv", "-e", "tell application \"Terminal\" to do script (item 1 of argv)",
                       "-e", "tell application \"Terminal\" to activate", "-e", "end run", cmd]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            message = L("Abrí Terminal para terminar el inicio de sesión.")
        } catch {
            message = L("No pude abrir Terminal.")
        }
    }
}
