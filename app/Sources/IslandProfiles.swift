import SwiftUI

// Profiles: each one is a whole set of island settings. What the user changes stays in the profile
// that is active, so going to a meeting and back never loses anything.

enum IslandProfile: String, CaseIterable, Identifiable {
    case normal, coding, meeting, battery
    var id: String { rawValue }
    private var index: Int { Self.allCases.firstIndex(of: self)! }
    var title: String { [L("Normal"), L("Programar"), L("Reunión"), L("Batería")][index] }
    var icon: String { ["circle.grid.2x2", "chevron.left.forwardslash.chevron.right", "person.2.fill", "battery.50percent"][index] }
    var help: String {
        [L("El de todos los días."), L("Sesiones de IA, procesador y servidores a mano."),
         L("Lo mínimo y en silencio: solo se abre con un clic y no avisa de nada que no sea crítico."),
         L("La carga y qué la está gastando.")][index]
    }

    /// What it comes with.
    var preset: IslandPrefs {
        var p = IslandPrefs()
        p.profile = self
        switch self {
        case .normal: break
        case .coding:
            p.left = [.sessions, .cpu]; p.right = [.memory, .network]
            p.widgets = [.cpu, .memory, .account, .topApp]
            p.tools = [.ask, .dictate, .pomodoro, .awake, .scan, .closeIdle]
        case .meeting:
            p.simple = false; p.left = []; p.right = [.battery]; p.style = .icon; p.hover = false; p.media = false
            p.widgets = [.battery, .network, .memory, .cpu]
            p.tools = [.mic, .awake, .ask, .power]
            p.eventWaiting = false; p.eventFinished = false; p.eventAlerts = false; p.eventText = false
        case .battery:
            p.simple = false; p.left = [.battery]; p.right = [.cpu]
            p.widgets = [.battery, .topApp, .cpu, .memory]
            p.tools = [.closeIdle, .awake, .power]
        }
        return p
    }

    var key: String { "islandProfile_" + rawValue }

    /// Going on battery turns its profile on, and the charger brings back the one before; nil: no change.
    static func automatic(was: Bool?, plugged: Bool?, now: IslandProfile, before: IslandProfile?) -> IslandProfile? {
        guard let was, let plugged, was != plugged else { return nil }
        if !plugged { return now == .battery ? nil : .battery }
        return now == .battery ? before : nil          // the user chose another one meanwhile: it stays
    }
}

extension IslandPrefs {
    /// These settings under another profile: as the user left it, or as it comes. Whether the island
    /// shows, and on which displays, belongs to no profile.
    func switching(to new: IslandProfile, _ d: UserDefaults = .standard) -> IslandPrefs {
        guard new != profile else { return self }
        var p = new.preset
        if let s = d.string(forKey: new.key), var j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] {
            if let l = j["tools"] as? [String] { j["tools"] = l.filter { $0 != "time" } }        // a button until it became a page
            if let own = p.applying(j) { p = own }
        }
        p.profile = new; p.enabled = enabled; p.screen = screen
        return p
    }

    func keep(_ d: UserDefaults) {
        var j = json
        ["profile", "enabled", "screen"].forEach { j[$0] = nil }
        if let data = try? JSONSerialization.data(withJSONObject: j) { d.set(String(decoding: data, as: UTF8.self), forKey: profile.key) }
    }

    /// The active profile as it comes.
    var restored: IslandPrefs { var p = profile.preset; p.enabled = enabled; p.screen = screen; return p }
}

struct ProfilesPage: View {
    let model: IslandModel
    let controller: IslandController
    var body: some View {
        PageHeader(L("Perfil de la isla"), controller, more: L("Personalizar"), .settings)
        HStack(spacing: 8) {
            ForEach(IslandProfile.allCases) { p in
                let on = model.prefs.profile == p
                IslandTile(icon: p.icon, title: p.title, help: p.title + ". " + p.help + (on ? L(" Activo.") : ""), tint: on ? .black : .white,
                           background: on ? .white.opacity(0.9) : nil) { controller.use(p) }
            }
        }
        .frame(maxHeight: .infinity)
        Text(model.prefs.profile.help).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            .lineLimit(2).multilineTextAlignment(.center).frame(height: IslandMetrics.tools)
    }
}
