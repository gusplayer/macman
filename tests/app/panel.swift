import AppKit
import SwiftUI

// Settings → Panel (PanelSettings.swift) with the real engine and an empty home. Only `mac-care panel on` is
// pretended: the real one would put a LaunchAgent on this Mac.

private final class Bench {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("macman-panel-\(UUID().uuidString)").path
    var data: String { home + "/Library/Application Support/mac-care/panel" }

    init() {
        let fm = FileManager.default, engine = (ProcessInfo.processInfo.environment["MACMAN_ROOT"] ?? Paths.root) + "/bin/panel.py"
        try! fm.createDirectory(atPath: home + "/root/bin", withIntermediateDirectories: true)
        try! fm.createSymbolicLink(atPath: home + "/root/bin/panel.py", withDestinationPath: engine)
        write(home + "/root/bin/mac-care", """
        P="$HOME/Library/LaunchAgents/\(PanelSetup.label).plist"
        [ -e "$HOME/broken" ] && { echo "No pudo arrancar"; exit 1; }
        case "$1 $2" in "panel on") mkdir -p "${P%/*}"; echo x > "$P";; "panel off") rm -f "$P";; esac
        """)
    }
    func clean() { try? FileManager.default.removeItem(atPath: home) }

    func write(_ path: String, _ text: String) { try! text.write(toFile: path, atomically: true, encoding: .utf8) }
    /// What the server writes when a device uses the code.
    func join(_ names: String...) {
        let now = Int(Date().timeIntervalSince1970)
        write(data + "/devices.json", "[" + names.map { "{\"hash\": \"\($0)00000000000000\", \"name\": \"\($0)\", \"login\": \"\", \"paired_at\": \(now - 86_400 * 3), \"seen_at\": \(now)}" }.joined(separator: ",") + "]")
        write(data + "/pairing.json", "{}")
    }
}

@MainActor private func wait(_ what: @escaping @MainActor () async -> Void) {
    var done = false
    Task { await what(); done = true }
    let end = Date().addingTimeInterval(30)
    while !done, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    check(done, "el panel tarda demasiado")
}

@MainActor func panelTests() {
    let b = Bench(), p = PanelSetup(root: b.home + "/root", home: b.home)
    defer { b.clean() }
    wait { await p.refresh() }
    check(!p.on && p.status == nil && p.problem == nil, "apagado de fábrica")
    check(!FileManager.default.fileExists(atPath: b.data), "y mirarlo no deja nada")

    b.write(b.home + "/broken", "")
    wait { await p.set(true) }
    check(!p.on && p.problem == "No pudo arrancar" && p.code == nil, "si no arranca, dice por qué: \(p.problem ?? "-")")
    try? FileManager.default.removeItem(atPath: b.home + "/broken")

    wait { await p.set(true) }
    check(p.on && p.problem == nil && p.wanted == nil && p.status?.devices == [], "encendido: \(p.problem ?? "-")")
    check(p.code?.code.count == 9 && (p.code?.until ?? 0) > Date().timeIntervalSince1970 + 500, "y con un código: \(String(describing: p.code))")
    wait { await p.refresh() }
    check(p.code != nil, "el código sigue mientras vale")

    b.join("iPhone")
    wait { await p.refresh() }
    check(p.code == nil && p.ended == L("\("iPhone") ya está conectado.") && p.status?.devices.map(\.name) == ["iPhone"], "usado, se va y dice quién entró: \(p.ended ?? "-")")
    wait { await p.newCode() }
    check(p.code != nil && p.ended == nil, "otro código")
    b.write(b.data + "/pairing.json", "{}")
    wait { await p.refresh() }
    check(p.code == nil && p.ended == L("Ese código ya no vale."), "caducado o gastado sin que entre nadie: \(p.ended ?? "-")")

    b.join("iPhone", "iPad")
    wait { await p.refresh() }
    if let d = p.status?.devices.first { wait { await p.forget(d) } }
    check(p.status?.devices.map(\.name) == ["iPad"] && p.problem == nil, "olvidar uno deja a los demás")

    // what happens outside the page is seen without touching it
    let watching = Task { await p.watch() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    b.join("iPad", "Android")
    let end = Date().addingTimeInterval(8)
    while p.status?.devices.count != 2, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    watching.cancel()
    check(p.status?.devices.map(\.name) == ["iPad", "Android"], "la página se entera sola")

    wait { await p.set(false) }
    check(!p.on && p.status == nil && p.code == nil && p.problem == nil, "apagado")

    check(Tailscale.command { _ in false } == nil && Tailscale.command { $0 == "/usr/local/bin/tailscale" } == "tailscale"
        && Tailscale.command { $0.hasPrefix("/Applications/") } == "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "la orden, según cómo esté instalado")

    // an app that was moved takes its panel along
    let agents = b.home + "/Library/LaunchAgents"
    check(WatchmanInstaller.runs("x", from: "/a/core", home: b.home) == nil, "sin agente")
    (try! PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": ["/a/core/bin/mac-care", "panel", "serve"]], format: .xml, options: 0) as NSData).write(toFile: agents + "/x.plist", atomically: true)
    check(WatchmanInstaller.runs("x", from: "/a/core", home: b.home) == true && WatchmanInstaller.runs("x", from: "/b/core", home: b.home) == false
        && WatchmanInstaller.runs("x", from: "/a/cor", home: b.home) == false, "de esta copia o de otra")
}

/// Its page turned on, in both themes.
@MainActor func panelPictures(_ dir: String) {
    let b = Bench(), p = PanelSetup(root: b.home + "/root", home: b.home)
    defer { b.clean() }
    wait { await p.set(true) }
    b.join("iPhone", "iPad")
    wait { await p.refresh(); await p.newCode(); await p.refresh() }
    for (name, look, background) in [("oscuro", NSAppearance.Name.darkAqua, Color.black), ("claro", .aqua, Color(nsColor: .windowBackgroundColor))] {
        let w = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 720, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        let v = NSHostingView(rootView: Form { PanelSettings(setup: p) }.formStyle(.grouped).scrollContentBackground(.hidden).background(background))
        w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: look); w.contentView = v
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/26-ajustes-panel-\(name).png"))
    }
}
