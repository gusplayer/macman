import Observation
import SwiftUI

// The panel (bin/panel.py): a web page with this Mac's summary, for the user's other devices. Off until the user
// turns the switch here or asks for it in the terminal; nothing else in the app turns it on.

@MainActor @Observable
final class PanelSetup {
    static let shared = PanelSetup()
    nonisolated static let label = "io.github.gusplayer.mac-care.panel"

    struct Device: Decodable, Identifiable, Equatable { let id: String, name: String, paired_at: Double, seen_at: Double }
    struct Status: Decodable, Equatable { let answers: Bool, port: Int, code_until: Double?, devices: [Device] }
    struct Code: Decodable, Equatable { let code: String, until: Double }

    private(set) var on = false
    private(set) var wanted: Bool?             // what the switch was turned to, until it is done
    private(set) var status: Status?           // only while it is on
    private(set) var code: Code?
    private(set) var ended: String?            // what became of the last code
    private(set) var published = false         // just turned off, and Tailscale may still offer its address
    private(set) var problem: String?
    private let root: String, home: String
    private var plist: String { home + "/Library/LaunchAgents/\(Self.label).plist" }

    init(root: String = Paths.root, home: String = NSHomeDirectory()) { (self.root, self.home) = (root, home) }

    func set(_ want: Bool) async {
        guard wanted == nil, want != on else { return }
        guard !want || !WatchmanInstaller.runsFromTemporaryPlace else { problem = L("Mueve Macman a la carpeta Aplicaciones antes de encender el panel."); return }
        (wanted, problem, ended, published) = (want, nil, nil, false)
        defer { wanted = nil }
        let r = await run(["/bin/bash", root + "/bin/mac-care", "panel", want ? "on" : "off"], timeout: 60)
        await refresh()
        guard on == want, !want || r?.status == 0 else {
            let said = String(decoding: r?.out ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            problem = want && !said.isEmpty ? said : want ? L("No pude encender el panel.") : L("No pude apagar el panel.")
            return
        }
        if want { await newCode() } else { published = Tailscale.command() != nil }
    }

    func newCode() async {
        ended = nil
        code = await panel(["pair", "--json"])
        problem = code == nil ? L("No pude pedir un código.") : nil
    }

    func forget(_ d: Device) async {
        problem = await run([Paths.python, "-I", "-B", root + "/bin/panel.py", "forget", d.id])?.status == 0 ? nil : L("No pude quitar ese dispositivo.")
        await refresh()
    }

    func refresh() async {
        on = FileManager.default.fileExists(atPath: plist)
        guard on else { (status, code) = (nil, nil); return }
        let (shown, known) = (code, status)
        guard let s: Status = await panel(["status"]) else { problem = L("No pude leer el estado del panel."); return }
        status = s
        // used, expired, out of tries, or changed for another one in the terminal
        if let shown, shown == code, s.code_until != shown.until {
            code = nil
            let new = s.devices.last { d in known?.devices.contains { $0.id == d.id } == false }
            ended = new.map { L("\($0.name) ya está conectado.") } ?? L("Ese código ya no vale.")
        }
    }

    /// While its page is on screen: what another device or the terminal changed. Without changes it is a look at two dates.
    func watch() async {
        var seen: [Date?]?
        while !Task.isCancelled {
            let now = [plist, home + "/Library/Application Support/mac-care/panel"].map { (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
            if wanted == nil, now != seen || status?.answers == false || code.map({ $0.until < Date().timeIntervalSince1970 }) == true {
                seen = now
                await refresh()
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func panel<T: Decodable>(_ args: [String]) async -> T? {
        await run([Paths.python, "-I", "-B", root + "/bin/panel.py"] + args).flatMap { try? JSONDecoder().decode(T.self, from: $0.out) }
    }

    private func run(_ argv: [String], timeout: Double = 20) async -> (status: Int32, out: Data)? {
        let home = self.home
        return await Task.detached {
            var env = ProcessInfo.processInfo.environment
            (env["PATH"], env["HOME"]) = (Paths.childPATH, home)
            return Subprocess.run(argv, env: env, timeout: timeout)
        }.value
    }
}

/// The private network that takes the panel to another device. Macman does not touch it: it shows the order to run.
enum Tailscale {
    /// Its name in the terminal; nil if it is not installed. The app alone does not put the command in the PATH.
    static func command(_ exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        let app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        if exists("/opt/homebrew/bin/tailscale") || exists("/usr/local/bin/tailscale") { return "tailscale" }
        return exists(app) ? app : nil
    }
}

/// Settings → Panel.
struct PanelSettings: View {
    var setup = PanelSetup.shared

    var body: some View {
        SwiftUI.Section {
            Toggle("Ver este Mac desde tus otros dispositivos", isOn: Binding(get: { setup.wanted ?? setup.on }, set: { on in Task { await setup.set(on) } }))
                .disabled(setup.wanted != nil)
            note("Una página web con tus sesiones de IA, los límites, el estado del Mac, los avisos y el gasto, para el teléfono u otra computadora. Solo mira: desde ella no se puede cambiar nada en este Mac. No salen conversaciones, comandos, carpetas ni correos.")
            if let p = setup.problem { warning(p) }
            else if setup.status?.answers == false { warning(L("El panel está encendido, pero no contesta. ¿Usa otro programa su puerto?")) }
            if setup.published {
                note("Si lo publicaste con Tailscale, quítalo también. En la Terminal:")
                CommandRow(command: (Tailscale.command() ?? "tailscale") + " serve --https=443 off")
            }
        }
        .task { await setup.watch() }
        if setup.on, let s = setup.status {
            SwiftUI.Section("Conectar un dispositivo") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if let c = setup.code {
                            Text(verbatim: c.code).speechSpellsOutCharacters().font(.system(size: 28, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                            note("Vale 10 minutos y para un solo dispositivo.")
                        } else {
                            Text(setup.ended ?? L("Cada dispositivo entra con su propio código."))
                        }
                    }
                    Spacer()
                    Button(setup.code == nil ? "Pedir un código" : "Pedir otro") { Task { await setup.newCode() } }.disabled(!s.answers)
                }
                HStack {
                    Text("1. Instala Tailscale en este Mac y en el otro dispositivo, con la misma cuenta. Para uso personal es gratis.")
                    Spacer()
                    Link("Descargar", destination: URL(string: "https://tailscale.com/download")!)
                }
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text("2. Ejecuta esto en la Terminal de este Mac:")
                    CommandRow(command: "\(Tailscale.command() ?? "tailscale") serve --bg \(s.port)")
                }
                Text("3. Abre en el otro dispositivo la dirección que te dé y escribe el código.")
                HStack {
                    Text("Para verlo en este Mac no hace falta Tailscale.").foregroundStyle(.secondary)
                    Spacer()
                    Link("Abrir aquí", destination: URL(string: "http://127.0.0.1:\(s.port)")!)
                }
            }
            SwiftUI.Section("Dispositivos conectados") {
                if s.devices.isEmpty { Text("Ninguno todavía.").foregroundStyle(.secondary) }
                ForEach(s.devices) { d in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: d.name)
                            Text("Conectado el \(day(d.paired_at)), visto el \(day(d.seen_at))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Olvidar") { Task { await setup.forget(d) } }.accessibilityLabel("Olvidar \(d.name)")
                    }
                }
            }
        }
    }

    private func day(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(.dateTime.day().month().year().locale(L10n.locale)) }
    private func note(_ t: LocalizedStringKey) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func warning(_ t: String) -> some View { Label(t, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
}

/// An order for the terminal, to copy.
private struct CommandRow: View {
    let command: String
    @State private var copied = false
    var body: some View {
        HStack {
            Text(verbatim: command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button(copied ? "Copiado" : "Copiar") { copyText(command); copied = true }
        }
    }
}
