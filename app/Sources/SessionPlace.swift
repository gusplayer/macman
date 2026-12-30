import AppKit
import CoreServices

// Where a session is on the screen, by the app it runs in. Warp has an address for each tab
// (terminalTab); Terminal and iTerm find theirs by its terminal device; VS Code and its relatives, by
// the folder of the window. If the exact place is not found, the app comes to the front anyway.

/// VS Code and the editors made from it.
struct CodeEditor {
    let bundle: String, data: String, scheme: String
    static let all = [CodeEditor(bundle: "com.microsoft.VSCode", data: "Code", scheme: "vscode"),
                      CodeEditor(bundle: "com.microsoft.VSCodeInsiders", data: "Code - Insiders", scheme: "vscode-insiders"),
                      CodeEditor(bundle: "com.todesktop.230313mzl4w4u92", data: "Cursor", scheme: "cursor"),
                      CodeEditor(bundle: "com.exafunction.windsurf", data: "Windsurf", scheme: "windsurf"),
                      CodeEditor(bundle: "com.vscodium", data: "VSCodium", scheme: "vscodium")]
    static func of(_ app: NSRunningApplication?) -> CodeEditor? { all.first { $0.bundle == app?.bundleIdentifier } }
}

enum SessionPlace {
    /// The exact window or tab, once its app is known. What is slow happens apart.
    @MainActor static func show(_ s: LiveSession, in app: NSRunningApplication, at url: URL) {
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        if let editor = CodeEditor.of(app) {
            let launched = app.launchDate ?? .distantPast
            Task {
                let folder = await Task.detached { () -> String? in
                    window(for: s.cwd, storage: NSHomeDirectory() + "/Library/Application Support/" + editor.data + "/User/workspaceStorage", since: launched)
                }.value
                guard let folder else { _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: c); return }
                _ = try? await NSWorkspace.shared.open([URL(fileURLWithPath: folder, isDirectory: true)], withApplicationAt: url, configuration: c)
                guard s.isPanel, let talk = conversation(s, editor) else { return }
                try? await Task.sleep(for: .milliseconds(700))       // the address goes to the window in front
                _ = try? await NSWorkspace.shared.open([talk], withApplicationAt: url, configuration: c)
            }
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: c)
        guard let script = tabScripts[app.bundleIdentifier ?? ""], let tty = tty(of: s.pid) else { return }
        // macOS asks once whether Macman may control that app; without it, the app is in front and that is all
        Task.detached { _ = Subprocess.run(["/usr/bin/osascript", "-e", script, tty], timeout: 60) }
    }

    static func conversation(_ s: LiveSession, _ e: CodeEditor) -> URL? {
        guard s.sessionId.range(of: "^[0-9a-fA-F-]{36}$", options: .regularExpression) != nil else { return nil }
        return URL(string: e.scheme + "://anthropic.claude-code/open?session=" + s.sessionId)
    }

    /// The folder open in a window that holds `dir`. Asking the editor for any other one would open a
    /// new window, so only those it has used since it was launched count; the closest one to `dir`.
    static func window(for dir: String, storage: String, since: Date) -> String? {
        struct Workspace: Decodable { let folder: String? }
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: storage)) ?? []).compactMap { id -> String? in
            let at = storage + "/" + id
            guard let used = (try? fm.attributesOfItem(atPath: at + "/state.vscdb"))?[.modificationDate] as? Date, used >= since,
                  let d = fm.contents(atPath: at + "/workspace.json"), let w = try? JSONDecoder().decode(Workspace.self, from: d),
                  let u = w.folder.flatMap(URL.init(string:)), u.isFileURL else { return nil }
            return dir == u.path || dir.hasPrefix(u.path + "/") ? u.path : nil
        }.max { $0.count < $1.count }
    }

    static func tty(of pid: Int) -> String? {
        guard let dev = kernelInfo(pid_t(pid))?.kp_eproc.e_tdev, dev != -1, let name = devname(dev, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// The device is an argument, never part of the script.
    static let tabScripts = [
        "com.apple.Terminal": """
        on run argv
          tell application id "com.apple.Terminal"
            repeat with w in windows
              try
                repeat with t in tabs of w
                  if tty of t is (item 1 of argv) then
                    if miniaturized of w then set miniaturized of w to false
                    set selected of t to true
                    set index of w to 1
                    return "yes"
                  end if
                end repeat
              end try
            end repeat
          end tell
          return "no"
        end run
        """,
        "com.googlecode.iterm2": """
        on run argv
          tell application id "com.googlecode.iterm2"
            repeat with w in windows
              repeat with t in tabs of w
                repeat with s in sessions of t
                  if tty of s is (item 1 of argv) then
                    select w
                    select t
                    select s
                    return "yes"
                  end if
                end repeat
              end repeat
            end repeat
          end tell
          return "no"
        end run
        """]
}

/// Works for any process: Terminal puts one of root's (`login`) between itself and the shell.
func kernelInfo(_ pid: pid_t) -> kinfo_proc? {
    var k = kinfo_proc(), n = MemoryLayout<kinfo_proc>.size, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    return sysctl(&mib, 4, &k, &n, nil, 0) == 0 && n > 0 ? k : nil
}
func parentPid(_ pid: pid_t) -> pid_t? { kernelInfo(pid)?.kp_eproc.e_ppid }

extension LiveSession {
    /// In Claude Code's panel inside an editor, not in a terminal.
    var isPanel: Bool { entrypoint == "claude-vscode" }
}
