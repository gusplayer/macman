import ServiceManagement
import SwiftUI
import UserNotifications

// First launch (4 short steps) and Preferences (⌘,). Choices that the watchman needs are written
// to ~/Library/Application Support/mac-care/settings.sh, which lib.sh sources after config.sh.

enum Prefs {
    static let settingsFile = NSHomeDirectory() + "/Library/Application Support/mac-care/settings.sh"

    /// The value of KEY=value in settings.sh (quotes and `export` tolerated), nil if absent.
    static func setting(_ key: String) -> String? {
        let text = (try? String(contentsOfFile: settingsFile, encoding: .utf8)) ?? ""
        for line in text.split(whereSeparator: \.isNewline).reversed() {   // bash: the last one wins
            var l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("export ") { l = String(l.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard l.hasPrefix(key + "=") else { continue }
            return String(l.dropFirst(key.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
        return nil
    }

    /// Sets KEY=value, keeping every other line (other keys, comments) as it was.
    static func setSetting(_ key: String, _ value: String) {
        let text = (try? String(contentsOfFile: settingsFile, encoding: .utf8)) ?? "# written by the Macman app\n"
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let isKey = { (l: String) -> Bool in
            var t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("export ") { t = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            return t.hasPrefix(key + "=")
        }
        if let i = lines.firstIndex(where: isKey) {
            lines[i] = "\(key)=\(value)"
            lines = lines.enumerated().filter { $0.offset == i || !isKey($0.element) }.map(\.element)   // drop duplicates
        } else {
            lines.append("\(key)=\(value)")
        }
        try? FileManager.default.createDirectory(atPath: (settingsFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(toFile: settingsFile, atomically: true, encoding: .utf8)
    }

    /// The watchman and the CLI speak the app's language: MC_LANG is what the user picked, empty if it follows the system.
    static func syncLanguage() {
        let chosen = L10n.choice ?? ""
        if (setting("MC_LANG") ?? "") != chosen { setSetting("MC_LANG", "\"\(chosen)\"") }
    }

    /// Weekly Smart Care also cleans (otherwise it only reports). Off unless the user turned it on.
    static var careAutoClean: Bool {
        get { setting("CARE_AUTO_CLEAN") == "1" }
        set { setSetting("CARE_AUTO_CLEAN", newValue ? "1" : "0") }
    }

    /// The watchman reads plan limits with a tiny Haiku request per Claude account every 30 min;
    /// only while the user says they use AI agents.
    static func applyAIMode(_ mode: String) {
        setSetting("LIMIT_PROBES", mode == "off" ? "0" : "1")
    }

    /// Settings written by an older version lack LIMIT_PROBES: derive it from the saved choice.
    static func syncAIModeIfMissing() {
        guard UserDefaults.standard.bool(forKey: "onboarded"), setting("LIMIT_PROBES") == nil else { return }
        applyAIMode(UserDefaults.standard.string(forKey: "aiMode") ?? "auto")
    }

    static var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            UserDefaults.standard.set(newValue, forKey: "openAtLogin")
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
        }
    }

    static func requestNotifications(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            DispatchQueue.main.async { done(ok) }
        }
    }
}

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("onboarded") private var onboarded = false
    @AppStorage("aiMode") private var aiMode = "auto"     // auto | on | off
    @State private var step = 0
    @State private var notificationsOK: Bool?
    @State private var autoClean = Prefs.careAutoClean
    @State private var atLogin = Prefs.openAtLogin
    @State private var dictation = DictationStore.shared.enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 6) {
                ForEach(0..<4) { i in Capsule().fill(i <= step ? Color.accentColor : .secondary.opacity(0.25)).frame(height: 4) }
            }
            Group {
                switch step {
                case 0: welcome
                case 1: profile
                case 2: alerts
                default: preferences
                }
            }
            .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            HStack {
                if step > 0 { Button("Atrás") { withAnimation(.snappy) { step -= 1 } } }
                Spacer()
                Button(step == 3 ? "Empezar" : "Continuar") {
                    if step == 3 {
                        Prefs.careAutoClean = autoClean
                        Prefs.applyAIMode(aiMode)
                        Prefs.openAtLogin = atLogin
                        onboarded = true
                        if DictationStore.shared.enabled != dictation { DictationStore.shared.enabled = dictation } else { DictationStore.shared.start() }
                        WatchmanInstaller.ensure(root: Paths.root)
                        dismiss()
                    } else {
                        withAnimation(.snappy) { step += 1 }
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .buttonBorderShape(.capsule)
        .frame(width: 560)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "gauge.with.dots.needle.67percent").font(.system(size: 44)).foregroundStyle(Color.accentColor)
            Text("Bienvenido a Macman").font(.largeTitle.weight(.semibold))
            bullet("bell.badge", "Vigila memoria, disco y procesador, y te avisa **antes** de que el Mac se congele.")
            bullet("internaldrive", "Libera espacio sin tocar tus archivos: lo dudoso va a una cuarentena de 7 días.")
            bullet("bubble.left.and.text.bubble.right", "Un asistente siempre a mano (⌘K) que responde con datos reales de tu Mac.")
            bullet("lock.shield", "Todo se queda en tu Mac. No enviamos nada a ningún servidor de Macman.")
        }
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("¿Usas asistentes de programación?").font(.title2.weight(.semibold))
            Text("Por ejemplo Claude Code o Codex. Si los usas, Macman te muestra cuánta memoria y cuánto de tu plan gasta cada sesión.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("", selection: $aiMode) {
                Text("Sí, muéstrame mis sesiones y cuentas").tag("on")
                Text("No, ocúltalo").tag("off")
                Text("Detéctalo solo").tag("auto")
            }
            .pickerStyle(.radioGroup)
            Text(aiMode == "off"
                 ? "No se consultará nada de tus cuentas de IA."
                 : "Para mostrarte cuánto te queda del plan, cada 30 minutos Macman hace una consulta mínima (modelo Haiku) con cada cuenta de Claude. Si eliges «No», no lo hace.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: aiMode) { _, v in Prefs.applyAIMode(v) }
    }

    private var alerts: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Avisos a tiempo").font(.title2.weight(.semibold))
            Text("Por ejemplo: «Queda poco disco: libera espacio antes de que el Mac se congele» o «6 sesiones dormidas ocupan 3 GB», con un botón para resolverlo. Avisa poco y solo cuando importa.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Permitir avisos") { Prefs.requestNotifications { notificationsOK = $0 } }
                if let ok = notificationsOK {
                    Label(ok ? "Listo" : "Puedes activarlos luego en Ajustes del Sistema → Notificaciones",
                          systemImage: ok ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(ok ? .green : .secondary).font(.callout)
                }
            }
        }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Casi listo").font(.title2.weight(.semibold))
            Toggle("Abrir Macman al iniciar sesión (vive en la barra de menú)", isOn: $atLogin)
            Toggle("Dictar con la voz manteniendo fn 🌐 (al terminar te pide los permisos)", isOn: $dictation)
            Toggle("Revisión semanal con limpieza automática (Smart Care)", isOn: $autoClean)
            Text(autoClean
                 ? "Una vez por semana borra cachés y aparta instaladores en la cuarentena (7 días para restaurarlos), y te deja un informe."
                 : "Una vez por semana te deja un informe de lo que se puede liberar, sin borrar nada. Puedes activar la limpieza cuando quieras en Ajustes.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if aiMode != "off" {
                Text("Tus cuentas de Claude y ChatGPT se gestionan en «Cuentas y límites»: allí puedes iniciar sesión (se abre el navegador; Macman no ve tu contraseña).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func bullet(_ icon: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon).foregroundStyle(Color.accentColor) }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", protection = "Protección", island = "Isla", dictation = "Dictado"
    var id: String { rawValue }
}

/// A section of the main window, like the others (⌘, opens it).
struct SettingsView: View {
    @ObservedObject private var router = Router.shared
    var body: some View {
        VStack(spacing: 0) {
            Picker("Ajustes", selection: $router.settingsTab) { ForEach(SettingsTab.allCases) { Text(L10n.text($0.rawValue)).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420).padding(.top, 16)
            switch router.settingsTab {
            case .general: GeneralSettings()
            case .protection: Form { GuardSettings() }.formStyle(.grouped)
            case .island: Form { IslandSettings() }.formStyle(.grouped)
            case .dictation: Form { DictationSettings() }.formStyle(.grouped)
            }
        }
        .scrollContentBackground(.hidden)      // the window's own background, like the other sections
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Without notifications a critical alert reaches nobody: say it where the user looks.
struct NotificationsOffCard: View {
    @ObservedObject private var center = AlertCenter.shared
    var body: some View {
        if center.denied {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "bell.slash.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text("Las notificaciones de Macman están apagadas: no verás un aviso si el Mac está por bloquearse.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Space.s)
                Button("Activar…") { URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension").map { _ = NSWorkspace.shared.open($0) } }
            }
            .padding(DS.Space.m)
            .surface(DS.Radius.row, tint: .orange)
        }
    }
}

/// One-time invitation on the home screen; gone once answered.
struct IslandInvite: View {
    @AppStorage("islandEnabled") private var enabled = false
    @AppStorage("islandInviteDismissed") private var dismissed = false
    var body: some View {
        if !enabled && !dismissed {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "rectangle.topthird.inset.filled").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Nuevo: una isla arriba de la pantalla con tus datos, las sesiones de Claude que te esperan y herramientas.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Space.s)
                Button("No, gracias") { dismissed = true }.buttonStyle(.link)
                Button("Activar") { enabled = true; dismissed = true }
            }
            .padding(DS.Space.m)
            .surface(DS.Radius.row)
        }
    }
}

struct GeneralSettings: View {
    @AppStorage("aiMode") private var aiMode = "auto"
    @State private var autoClean = Prefs.careAutoClean
    @State private var atLogin: Bool?            // nil until macOS answers: asking takes ~30 ms, too long for every redraw
    @State private var activity = Prefs.setting("ACTIVITY") != "0"
    @State private var quietHours = Prefs.setting("QUIET_HOURS") ?? ""
    @State private var language = L10n.choice ?? ""
    @State private var confirmUninstall = false
    @State private var uninstalling = false
    @State private var uninstallError: String?
    @AppStorage(LogoCache.key) private var logos = true

    var body: some View {
        Form {
            Picker("Idioma", selection: $language) {
                Text("Automático (el del Mac)").tag(""); Text(verbatim: "Español").tag("es"); Text(verbatim: "English").tag("en")
            }
            .onChange(of: language) { _, v in L10n.choice = v.isEmpty ? nil : v; Prefs.syncLanguage() }
            if (language.isEmpty ? L10n.pending : language) != L10n.language {
                HStack {
                    Text("Macman cambia de idioma al abrirse de nuevo.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reabrir ahora") { Relaunch.run(Bundle.main.bundleURL) }
                }
            }
            Toggle("Abrir al iniciar sesión", isOn: Binding(get: { atLogin ?? true }, set: { atLogin = $0; Prefs.openAtLogin = $0 }))
                .disabled(atLogin == nil)
                .task { atLogin = await Task.detached { Prefs.openAtLogin }.value }
            Toggle("Smart Care semanal con limpieza automática", isOn: $autoClean).onChange(of: autoClean) { _, v in Prefs.careAutoClean = v }
            Picker("Sesiones y cuentas de IA", selection: $aiMode) {
                Text("Detectar solo").tag("auto"); Text("Mostrar").tag("on"); Text("Ocultar (no uso agentes)").tag("off")
            }
            .onChange(of: aiMode) { _, v in Prefs.applyAIMode(v) }
            Toggle("Descargar los logos de las empresas de tus cuentas", isOn: $logos)
            Toggle("Medir tu tiempo en el Mac", isOn: $activity).onChange(of: activity) { _, v in Prefs.setSetting("ACTIVITY", v ? "1" : "0") }
            Text("Guarda a qué horas usaste el teclado o el ratón, nunca qué escribiste ni en qué app. No sale de tu Mac.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Acceso total al disco")
                Spacer()
                if DiskAccess.granted {
                    Label("Activado", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Activar…") { DiskAccess.openSettings() }
                }
            }
            Picker("Horas de silencio", selection: $quietHours) {
                Text("Ninguna").tag(""); Text("22:00 – 8:00").tag("22-8"); Text("23:00 – 7:00").tag("23-7")
                Text("Siempre (solo lo crítico)").tag("0-24")
            }
            .onChange(of: quietHours) { _, v in Prefs.setSetting("QUIET_HOURS", "\"\(v)\"") }
            Text("En esas horas solo aparece lo que puede bloquear el Mac. Los demás avisos del Mac quedan en Avisos, y tus sesiones de IA no avisan aunque te pregunten algo: solo se ve en la isla.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Permitir avisos…") { Prefs.requestNotifications { _ in } }
            if Updates.shared.canCheck {
                Toggle("Buscar actualizaciones automáticamente", isOn: Binding(get: { Updates.shared.automatic },
                                                                               set: { Updates.shared.automatic = $0 }))
                Button("Buscar actualizaciones ahora") { Updates.shared.check() }
            } else {
                Text("Actualizaciones: se activan con la primera versión publicada.").font(.caption).foregroundStyle(.secondary)
            }
            CopyDiagnosticsRow()
            Button("Ver la bienvenida otra vez") { UserDefaults.standard.set(false, forKey: "onboarded") }
            HStack {
                Button(uninstalling ? "Desinstalando…" : "Desinstalar Macman…", role: .destructive) { confirmUninstall = true }
                    .disabled(uninstalling)
                if let uninstallError { Text(uninstallError).font(.caption).foregroundStyle(.orange) }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("¿Desinstalar Macman?", isPresented: $confirmUninstall) {
            Button("Desinstalar", role: .destructive) { Task { await uninstall() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se quitan el vigilante en segundo plano, sus datos e historial, la cuarentena (lo que haya ahí se borra), los registros, tus preferencias y la conexión con Claude Code. La app va a la Papelera. Tus archivos no se tocan.")
        }
    }

    /// `mac-care uninstall-self --yes` removes the LaunchAgent, the MCP registration, the skill
    /// links, ~/Library/Application Support/mac-care and the logs; then the app removes its own
    /// preferences, moves itself to the Trash and quits.
    private func uninstall() async {
        uninstalling = true
        uninstallError = nil
        DictationStore.shared.enabled = false
        Helper.shared.shutdown()   // it writes caches into the folder being removed
        let root = Paths.root
        let ok = await Task.detached { () -> Bool in
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = Paths.childPATH
            return Subprocess.run(["/bin/bash", root + "/bin/mac-care", "uninstall-self", "--yes"], env: env, timeout: 120)?.status == 0
        }.value
        guard ok else {
            uninstalling = false
            uninstallError = L("No se pudo desinstalar el vigilante. Inténtalo de nuevo.")
            return
        }
        Prefs.openAtLogin = false
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
            UserDefaults.standard.removePersistentDomain(forName: id + DictationPaths.helperSuffix)
            UserDefaults.standard.synchronize()
        }
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
