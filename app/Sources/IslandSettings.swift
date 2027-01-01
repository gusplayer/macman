import SwiftUI

// Settings → Isla, by what the user is doing: what tells them about their sessions first, how it looks
// afterwards. One property per group, in the order they show; a feature with settings of its own adds a
// line with its view to the group it belongs to.

struct IslandSettings: View {
    @State private var p = IslandPrefs.load()
    @State private var faces = IslandPrefs.load().faces.joined()
    @AppStorage("islandBatteryAuto") private var batteryAuto = false
    @AppStorage(IslandTouch.key) private var touch = true

    var body: some View {
        Group {
            shown
            if p.enabled {
                sessions
                focus
                looks
                media
                places
                keyboard
            }
        }
        .onChange(of: p) { old, v in
            v.save()
            if old.profile != v.profile || old.faces != v.faces, faces != v.faces.joined() { faces = v.faces.joined() }
        }
        // changed from the chat while this is on screen
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            let now = IslandPrefs.load()
            if now != p { p = now; faces = now.faces.joined() }
        }
    }

    // MARK: whether it shows, and the profile

    @ViewBuilder private var shown: some View {
        SwiftUI.Section {
            Toggle("Mostrar la isla", isOn: $p.enabled)
            Text("Un panel junto al notch (o arriba, en una pantalla sin notch) con lo que elijas. Pasa el puntero para abrirlo; un clic lo deja fijo. Con dos dedos pasas de página y, hacia arriba, lo cierras.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if p.enabled {
            SwiftUI.Section("Perfil") {
                IslandPreview(prefs: p)
                Picker("Perfil", selection: Binding(get: { p.profile }, set: { p = p.switching(to: $0) })) {
                    ForEach(IslandProfile.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                HStack {
                    Text(p.profile.help + L(" Lo que cambies abajo se guarda en este perfil.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Restablecer") { p = p.restored }.disabled(p == p.restored).help("Dejar el perfil \(p.profile.title) como venía")
                }
                Toggle("Usar «Batería» al desconectar el cargador", isOn: $batteryAuto)
            }
        }
    }

    // MARK: your AI sessions

    @ViewBuilder private var sessions: some View {
        SwiftUI.Section("Tus sesiones de IA") {
            Toggle("Avisarme cuando una sesión de Claude espera mi respuesta", isOn: $p.eventWaiting)
            Toggle("Avisarme cuando una sesión de Claude termina una tarea larga", isOn: $p.eventFinished)
            Toggle("Enseñar el texto en los avisos", isOn: $p.eventText)
            Text("La pregunta, el comando que pide permiso y lo que Claude dice que hizo. Apágalo si otros ven tu pantalla; en el perfil Reunión viene apagado. Se lee en tu Mac: no se guarda ni se envía.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            QuietHoursNote()
        }
        AskSettings()
        SwiftUI.Section("Tu Mac y tus límites de IA") {
            Toggle("Avisos del Mac y de los límites de tus cuentas", isOn: $p.eventAlerts)
            Text("Lo crítico llega además como notificación.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: concentration: the pomodoro and the calls

    private var focus: some View { FocusSettings() }

    // MARK: what is seen

    @ViewBuilder private var looks: some View {
        SwiftUI.Section("Qué se ve cerrada") {
            Picker("Cerrada enseña", selection: $p.simple) { Text("Una cosa a la vez").tag(true); Text("Siempre los medidores").tag(false) }
            if p.simple {
                Text("Tus sesiones de IA o, si lo hay, el pomodoro o lo que suena; lo demás, en una cápsula al lado. Un medidor del Mac solo sale cuando algo va mal.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ChipBoard(kind: "wing", names: [L("Izquierda"), L("Derecha")], zones: [p.left, p.right], all: IslandWing.allCases, max: IslandWing.maxPerSide, title: \.title) {
                    var q = p; q.left = $0[0]; q.right = $0[1]; p = q
                }
                Picker("Estilo", selection: $p.style) { ForEach(IslandStyle.allCases) { Text($0.title).tag($0) } }
            }
            if p.simple || p.style != .icon {
                TextField("Caras (cinco emojis)", text: $faces)
                    .onChange(of: faces) { _, v in if IslandPrefs.valid(faces: v.map(String.init)) { p.faces = v.map(String.init) } }
                Text(IslandPrefs.valid(faces: faces.map(String.init)) ? zip(p.faces, Mood.words).map { $0 + " " + $1 }.joined(separator: " · ")
                     : L("Escribe cinco emojis seguidos, de «poco usado» a «al límite»."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("También puedes pedírselo al asistente: «pon la batería a la izquierda», «usa gatos en vez de caras».")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Pedírselo") { Router.shared.showChat = true }
            }
        }
        SwiftUI.Section("Qué se ve abierta: arrastra para elegir y ordenar") {
            ChipBoard(kind: "widget", names: [L("Tarjetas")], zones: [p.widgets], all: IslandWidget.allCases, max: IslandWidget.maxCount, title: \.title) { p.widgets = $0[0] }
        }
        SwiftUI.Section {
            ChipBoard(kind: "tool", names: [L("Botones")], zones: [p.tools], all: IslandTool.allCases, max: IslandTool.maxCount, title: \.title) { p.tools = $0[0] }
            Text("Los de trabajar salen bajo tus sesiones; los que cuidan el Mac, en su página.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: what is playing

    private var media: some View {
        SwiftUI.Section("Lo que suena") {
            Toggle("Mostrar la música o el video que está sonando", isOn: $p.media)
            Text("La carátula con la isla cerrada; al abrirla, su página con los controles. Vale para Spotify, YouTube en el navegador y otras apps. Se lee en tu Mac: no se guarda ni se envía. Un botón deja la canción o el video de YouTube bajo la isla, en tres tamaños.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: when and where

    private var places: some View {
        SwiftUI.Section("Cuándo y dónde") {
            Picker("Mostrar", selection: $p.always) { Text("Siempre").tag(true); Text("Solo cuando pase algo").tag(false) }
            Picker("Pantalla", selection: $p.screen) { Text("Todas").tag("all"); Text("Solo la que tiene notch").tag("notch"); Text("Solo la principal").tag("main") }
            Picker("Abrir", selection: $p.hover) { Text("Al pasar el puntero o con un clic").tag(true); Text("Solo con un clic").tag(false) }
            Toggle("Toque en el trackpad al abrirse y al pasar de página", isOn: $touch)
            Toggle("También en pantalla completa", isOn: $p.fullscreen)
        }
    }

    // MARK: the keyboard

    private var keyboard: some View {
        SwiftUI.Section("Teclado") { KeyboardSettings() }
    }
}

/// The quiet hours are in General, and they silence what a session asks too: said where it matters.
struct QuietHoursNote: View {
    var body: some View {
        let hours = Prefs.setting("QUIET_HOURS") ?? "", always = hours == "0-24"
        HStack {
            Text(Self.text(hours)).font(.caption).foregroundStyle(always ? .orange : .secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Horas de silencio…") { Router.shared.settingsTab = .general }
        }
    }

    static func text(_ hours: String) -> String {
        let h = hours.split(separator: "-").compactMap { Int($0) }
        guard h.count == 2 else { return L("Avisan a cualquier hora: no tienes horas de silencio.") }
        return hours == "0-24" ? L("Ahora no avisan nunca, aunque una sesión te pregunte algo: las horas de silencio están en «Siempre».")
            : L("De \(h[0]):00 a \(h[1]):00 no avisan, aunque una sesión te pregunte algo.")
    }
}
