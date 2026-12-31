import Observation
import SwiftUI

// Turning on the answers from the island: off until the user turns a switch, one for each Claude account.
// What it does is add a hook to that account's settings.json (bin/hooks.py), which runs `macman-answer`
// from Macman's folder. The helper is there before the hook and stays after it.

@MainActor @Observable
final class AskSetup {
    static let shared = AskSetup()

    struct Account: Identifiable, Equatable {
        let key: String, dir: String           // "personal", ~/.claude
        var on = false, others = 0, disabled = false
        var error: String?
        var id: String { key }
        var file: String { ("~" + dir.dropFirst(NSHomeDirectory().count)) + "/settings.json" }
    }
    private(set) var accounts: [Account] = []
    private(set) var text = ""                 // exactly what gets added
    private(set) var working: String?
    private(set) var read: Bool?               // the accounts have been looked at, or could not be
    var problem: String?
    @ObservationIgnored var root = Paths.root

    private static let key = "askEnabled"      // in some account: what starts the server at launch
    private struct Status: Decodable {
        struct One: Decodable { let dir: String, installed: Bool; var others: Int?, disabled: Bool?, error: String? }
        let text: String, accounts: [One]
    }

    /// At launch. The hook may be there with an older helper: it is brought up to date.
    func start() {
        guard UserDefaults.standard.bool(forKey: Self.key) else { return }
        Task { if let e = await open() { problem = e } }
    }

    /// Folders with a settings.json: `~/.claude` is "personal", `~/.claude-work` is "work".
    nonisolated static func folders(_ home: String = NSHomeDirectory()) -> [(key: String, dir: String)] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: home)) ?? []).filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.sorted()
            .filter { fm.fileExists(atPath: home + "/" + $0 + "/settings.json") }
            .map { ($0 == ".claude" ? "personal" : String($0.dropFirst(".claude-".count)), home + "/" + $0) }
    }

    func refresh() async {
        let found = Self.folders()
        guard let d = await engine(["status"] + found.flatMap { ["--dir", $0.dir] }), let s = try? JSONDecoder().decode(Status.self, from: d) else { read = false; return }
        (text, read) = (s.text, true)
        accounts = zip(found, s.accounts).map { f, a in Account(key: f.key, dir: f.dir, on: a.installed, others: a.others ?? 0, disabled: a.disabled ?? false, error: a.error) }
        // a file that cannot be read now may still have the hook: Macman goes on listening
        if accounts.contains(where: \.on) || !accounts.contains(where: { $0.error != nil }) { UserDefaults.standard.set(accounts.contains(where: \.on), forKey: Self.key) }
    }

    func set(_ on: Bool, _ a: Account) async {
        guard working == nil else { return }
        working = a.key
        problem = nil
        defer { working = nil }
        if on, let e = await open() { problem = e; return }
        struct Done: Decodable { let ok: Bool; var error: String? }
        let done = await engine([on ? "install" : "uninstall", "--dir", a.dir]).flatMap { try? JSONDecoder().decode(Done.self, from: $0) }
        if done?.ok != true { problem = done?.error ?? L("No pude cambiar settings.json.") }
        await refresh()
        if !accounts.contains(where: \.on) { AskServer.shared.stop() }
    }

    private func engine(_ args: [String]) async -> Data? {
        let root = self.root
        return await Task.detached {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = Paths.childPATH
            return Subprocess.run([Paths.python, "-I", "-B", root + "/bin/hooks.py"] + args, env: env, timeout: 20)?.out
        }.value
    }

    // MARK: the helper

    /// The helper in its place and Macman listening. nil: ready; else, what went wrong.
    private func open() async -> String? {
        let from = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + AskLink.program)
        guard let hash = await Task.detached(operation: { Self.prepare(from, AskLink.folder) }).value, AskServer.shared.start(AskLink.folder, helper: hash) else {
            return L("No pude preparar el programa que habla con Claude Code.")
        }
        AskCenter.shared.start()
        return nil
    }

    /// The folder for the user alone, the helper as it came in this version, and Macman's own hash for it
    /// to compare (see AskLink.trusts). The hash of the helper, or nil.
    nonisolated static func prepare(_ from: URL, _ folder: String) -> Data? {
        let to = URL(fileURLWithPath: folder + "/" + AskLink.program), fm = FileManager.default
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var s = stat()
        guard lstat(folder, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_uid == getuid(), chmod(folder, 0o700) == 0 else { return nil }
        if !HelperInstall.upToDate(from, to) { guard (try? HelperInstall.copy(from, to)) != nil else { return nil } }
        guard let own = PeerCode.own.hash, (try? own.write(to: URL(fileURLWithPath: folder + "/" + AskLink.pin), options: .atomic)) != nil else { return nil }
        return HelperInstall.identity(to)
    }
}

/// In Settings → Isla.
struct AskSettings: View {
    private var setup: AskSetup { .shared }
    @ObservedObject private var store = Store.shared
    @State private var showsText = false

    var body: some View {
        SwiftUI.Section("Contestar a Claude desde la isla") {
            note(L("Cuando Claude Code te haga una pregunta o te pida permiso, saldrá una tarjeta para contestar con un clic. La terminal sigue preguntando lo mismo: puedes contestar en cualquiera de los dos sitios."))
            ForEach(setup.accounts) { a in
                Toggle(isOn: Binding(get: { a.on }, set: { on in Task { await setup.set(on, a) } })) {
                    Text(verbatim: store.identity(a.key).name)
                    Text(verbatim: a.file)
                    if let e = a.error { Text(verbatim: e).foregroundStyle(.orange) }
                    else if a.on, a.disabled { Text("Esta cuenta tiene los hooks apagados (disableAllHooks): no funcionará.").foregroundStyle(.orange) }
                    else if a.on, a.others > 0 { Text("Tienes otros hooks de permisos: su respuesta espera a la tuya.") }
                }
                .disabled(setup.working != nil || a.error != nil)
            }
            if setup.read == true, setup.accounts.isEmpty { note(L("No encontré ninguna cuenta de Claude Code con settings.json.")) }
            if let p = setup.read == false ? L("No pude leer tus cuentas de Claude Code.") : setup.problem { Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
            DisclosureGroup("Qué se añade a settings.json", isExpanded: $showsText) {
                Text(verbatim: setup.text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                note(L("Al apagarlo se quita solo eso. Las peticiones no se guardan ni salen de tu Mac."))
            }
        }
        .task {
            await setup.refresh()
            showsText = !setup.accounts.contains(where: \.on)
        }
    }

    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
}
