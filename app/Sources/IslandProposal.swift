import SwiftUI

// Customizing the island by chatting. The assistant cannot change anything: its propose_island tool
// (bin/mcp_server.py, only offered to this app's chat) just checks the values; the app reads the
// call, shows what would change and applies it when the user presses the button.

extension IslandPrefs {
    /// The settings with the names the assistant uses. Same keys and values as ISLAND in mcp_server.py.
    var json: [String: Any] {
        ["profile": profile.rawValue, "enabled": enabled, "always_visible": always, "open_on_hover": hover, "simple": simple, "in_fullscreen": fullscreen, "screen": screen,
         "left": left.map(\.rawValue), "right": right.map(\.rawValue), "style": style.rawValue, "faces": faces,
         "panel": widgets.map(\.rawValue), "tools": tools.map(\.rawValue),
         "now_playing": media, "notify_waiting": eventWaiting, "notify_finished": eventFinished, "notify_alerts": eventAlerts, "notify_text": eventText]
    }

    /// These settings with the given ones changed; nil if anything in them is not valid.
    func applying(_ change: [String: Any]) -> IslandPrefs? {
        var p = self
        func list<T: RawRepresentable & Hashable>(_ v: Any, max: Int) -> [T]? where T.RawValue == String {
            guard let names = v as? [String] else { return nil }
            let all = names.compactMap { T(rawValue: $0) }
            return all.count == names.count && Set(all).count == all.count && all.count <= max ? all : nil
        }
        func bool(_ v: Any, _ key: WritableKeyPath<IslandPrefs, Bool>) -> Bool {
            guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
            p[keyPath: key] = n.boolValue
            return true
        }
        if let v = change["profile"] {           // first: the rest is changed on top of it
            guard let new = (v as? String).flatMap(IslandProfile.init) else { return nil }
            p = p.switching(to: new)
        }
        for (k, v) in change where k != "profile" {
            switch k {
            case "enabled": guard bool(v, \.enabled) else { return nil }
            case "always_visible": guard bool(v, \.always) else { return nil }
            case "open_on_hover": guard bool(v, \.hover) else { return nil }
            case "simple": guard bool(v, \.simple) else { return nil }
            case "in_fullscreen": guard bool(v, \.fullscreen) else { return nil }
            case "now_playing": guard bool(v, \.media) else { return nil }
            case "notify_waiting": guard bool(v, \.eventWaiting) else { return nil }
            case "notify_finished": guard bool(v, \.eventFinished) else { return nil }
            case "notify_alerts": guard bool(v, \.eventAlerts) else { return nil }
            case "notify_text": guard bool(v, \.eventText) else { return nil }
            case "screen": guard let s = v as? String, ["all", "notch", "main"].contains(s) else { return nil }; p.screen = s
            case "style": guard let s = (v as? String).flatMap(IslandStyle.init) else { return nil }; p.style = s
            case "faces": guard let f = v as? [String], Self.valid(faces: f) else { return nil }; p.faces = f
            case "left": guard let l: [IslandWing] = list(v, max: IslandWing.maxPerSide) else { return nil }; p.left = l
            case "right": guard let l: [IslandWing] = list(v, max: IslandWing.maxPerSide) else { return nil }; p.right = l
            case "panel": guard let l: [IslandWidget] = list(v, max: IslandWidget.maxCount) else { return nil }; p.widgets = l
            case "tools": guard let l: [IslandTool] = list(v, max: IslandTool.maxCount) else { return nil }; p.tools = l
            default: return nil
            }
        }
        // choosing the sides is asking to see them
        if change["left"] != nil || change["right"] != nil, change["simple"] == nil { p.simple = false }
        // a measure is on one side only: naming a side moves it there
        let (l, r) = (p.left, p.right)
        if change["left"] != nil { p.right = r.filter { !l.contains($0) } } else { p.left = l.filter { !r.contains($0) } }
        return p
    }

    /// Five single emoji.
    static func valid(faces: [String]) -> Bool {
        faces.count == 5 && faces.allSatisfy { f in
            guard f.count == 1, let first = f.unicodeScalars.first else { return false }
            return first.properties.isEmoji && (first.value > 0x238C || f.unicodeScalars.count > 1)
        }
    }

    /// What is different in `new`, one line each, for the user.
    func changes(to new: IslandPrefs) -> [String] {
        if profile != new.profile { return [L("Perfil: ") + new.profile.title] + switching(to: new.profile).changes(to: new) }
        func names(_ l: [String]) -> String { l.isEmpty ? L("nada") : l.joined(separator: ", ") }
        func onOff(_ v: Bool) -> String { v ? L("sí") : "no" }
        var out: [String] = []
        if enabled != new.enabled { out.append(new.enabled ? L("Mostrar la isla") : L("Ocultar la isla")) }
        if simple != new.simple { out.append(new.simple ? L("Cerrada, una cosa a la vez") : L("Cerrada, siempre los medidores")) }
        if left != new.left { out.append(L("Izquierda: ") + names(new.left.map(\.title))) }
        if right != new.right { out.append(L("Derecha: ") + names(new.right.map(\.title))) }
        if style != new.style { out.append(L("Estilo: ") + new.style.title.lowercased()) }
        if faces != new.faces { out.append(L("Caras: ") + new.faces.joined(separator: " ")) }
        if widgets != new.widgets { out.append(L("Al abrirla: ") + names(new.widgets.map(\.title))) }
        if tools != new.tools { out.append(L("Botones: ") + names(new.tools.map(\.title))) }
        if screen != new.screen { out.append(L("Pantalla: ") + (["all": L("todas"), "notch": L("solo la del notch"), "main": L("solo la principal")][new.screen] ?? new.screen)) }
        if always != new.always { out.append(new.always ? L("Siempre visible") : L("Visible solo cuando pase algo")) }
        if hover != new.hover { out.append(new.hover ? L("Se abre al pasar el puntero") : L("Se abre solo con un clic")) }
        if fullscreen != new.fullscreen { out.append(L("En pantalla completa: ") + onOff(new.fullscreen)) }
        if media != new.media { out.append(L("Lo que está sonando: ") + onOff(new.media)) }
        if eventWaiting != new.eventWaiting { out.append(L("Avisar cuando una sesión espera: ") + onOff(new.eventWaiting)) }
        if eventFinished != new.eventFinished { out.append(L("Avisar cuando una sesión termina: ") + onOff(new.eventFinished)) }
        if eventAlerts != new.eventAlerts { out.append(L("Avisos del Mac en la isla: ") + onOff(new.eventAlerts)) }
        if eventText != new.eventText { out.append(L("Enseñar el texto en los avisos: ") + onOff(new.eventText)) }
        return out
    }

    /// For the island_settings tool: the settings of now, the ones it comes with and those of each profile.
    static func publish(to dir: String) {
        var fresh = IslandPrefs(); fresh.enabled = true
        let now = load(), profiles = Dictionary(uniqueKeysWithValues: IslandProfile.allCases.map { ($0.rawValue, now.switching(to: $0).json) })
        if let d = try? JSONSerialization.data(withJSONObject: ["now": now.json, "defaults": fresh.json, "profiles": profiles]) {
            try? d.write(to: URL(fileURLWithPath: dir + "/island.json"), options: .atomic)
        }
    }
}

struct IslandProposal {
    static let tool = "propose_island"
    let change: [String: Any]
    let lines: [String]
    var before: IslandPrefs?       // set once applied: what "Deshacer" brings back

    /// nil if it is not valid or changes nothing.
    init?(_ change: [String: Any]) {
        let now = IslandPrefs.load()
        guard let new = now.applying(change), new != now else { return nil }
        self.change = change
        lines = now.changes(to: new)
    }

    mutating func apply() {
        let now = IslandPrefs.load()          // it may have changed since the proposal
        guard let new = now.applying(change) else { return }
        new.save()
        before = now
    }

    mutating func undo() { before?.save(); before = nil }
}

struct ProposalCard: View {
    @Binding var proposal: IslandProposal
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Label("Cambios en la isla", systemImage: "rectangle.topthird.inset.filled").font(.callout.weight(.semibold))
            ForEach(proposal.lines, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if proposal.before == nil {
                    Button("Aplicar") { proposal.apply() }.buttonStyle(.borderedProminent)
                } else {
                    Label("Aplicado", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                    Button("Deshacer") { proposal.undo() }
                }
            }
        }
        .padding(DS.Space.m).frame(maxWidth: .infinity, alignment: .leading)
        .surface(DS.Radius.row)
    }
}
