import AppKit
import SwiftUI

/// Macman's side of dictation: starts the helper app, keeps its settings and shows its state.
/// The microphone, the key and the typing live in the helper (see app/Dictation/main.swift).
@MainActor
final class DictationStore: ObservableObject {
    static let shared = DictationStore()
    @Published private(set) var state: DictationState?     // nil: the helper is not running
    @Published private(set) var launchError: String?
    @Published var enabled = DictationStore.isOn(UserDefaults.standard) {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "dictationEnabled")
            if enabled { start() } else { stop() }
        }
    }
    private var link: LineSocket?
    private var connecting: Task<Void, Never>?
    private var restarts: [Date] = []
    private var projects: [String] = []
    private var delivering: CheckedContinuation<DictationDelivered, Never>?, deliveryEnd: Task<Void, Never>?

    /// On unless the user turned it off. Nothing listens until they grant the permissions.
    nonisolated static func isOn(_ d: UserDefaults) -> Bool { d.object(forKey: "dictationEnabled") as? Bool ?? true }

    var isActive: Bool { state?.phase == .recording || state?.phase == .transcribing }

    /// The copy that runs, brought up to date first (after an update of Macman, or if it was touched).
    private static func prepareHelper() async throws -> URL {
        let from = HelperInstall.shipped, to = HelperInstall.installed
        if await Task.detached(operation: { HelperInstall.upToDate(from, to) }).value { return to }
        // an old one still running would be brought back instead of the new one
        let old = NSRunningApplication.runningApplications(withBundleIdentifier: (Bundle.main.bundleIdentifier ?? "") + DictationPaths.helperSuffix)
        old.forEach { $0.terminate() }
        for _ in 0..<30 where old.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(100)) }
        try await Task.detached { try HelperInstall.copy(from, to) }.value
        return to
    }

    func start() {
        // on a new Mac the welcome comes first; it calls us at the end
        guard enabled, UserDefaults.standard.bool(forKey: "onboarded"), link == nil, connecting == nil else { return }
        launchError = nil
        writeConfig()
        connecting = Task {
            defer { connecting = nil }
            let c = NSWorkspace.OpenConfiguration()
            c.activates = false
            c.addsToRecentItems = false
            c.arguments = ["-AppleLanguages", "(\(L10n.language))"]      // it is another app: it does not know what the user picked here
            do {
                let helper = try await Self.prepareHelper()
                guard enabled, !Task.isCancelled else { return }      // turned off meanwhile
                _ = try await NSWorkspace.shared.openApplication(at: helper, configuration: c)
            } catch {
                launchError = L("No pude abrir el dictado: \(error.localizedDescription)")
                return
            }
            for _ in 0..<50 where enabled {
                if let l = LineSocket.connect(DictationPaths.socket) { attach(l); return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if enabled { launchError = L("El dictado no respondió. Apágalo y vuelve a encenderlo.") }
        }
    }

    private func attach(_ l: LineSocket) {
        link = l
        l.start(onLine: { [weak self] d in
            if let s = try? JSONDecoder().decode(DictationState.self, from: d) {
                self?.state = s
                if s.phase == .recording, s.forOrder { CodeProjects.shared.refresh() }
            }
            else if let o = try? JSONDecoder().decode(DictationOrder.self, from: d) { IslandController.shared.order(o.heard) }
            else if let r = try? JSONDecoder().decode(DictationDelivered.self, from: d) { self?.handOver(r) }
        }, onClose: { [weak self] in self?.closed(l) })
        offerSetup()
    }

    /// Dictation is on by default but macOS needs the user's permission: show the steps once, not at every launch.
    private func offerSetup() {
        let key = "dictationSetupShown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))      // the helper's first state comes before it has checked anything
            guard enabled, let s = state else { return }
            UserDefaults.standard.set(true, forKey: key)
            if s.phase == .setup { Router.shared.openSettings(.dictation) }
        }
    }

    /// macOS does nothing of its own with fn 🌐 (by default it opens the emoji picker or changes the input source).
    static var fnKeyIsFree: Bool {
        let domain = "com.apple.HIToolbox" as CFString
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? Int) == 0
    }

    private func closed(_ l: LineSocket) {
        guard link === l else { return }
        link = nil
        handOver(.init(delivered: false, why: L("El dictado se cerró.")))
        state = nil
        guard enabled else { return }
        // it crashed: start it again, but not in a loop
        restarts = restarts.filter { $0.timeIntervalSinceNow > -60 } + [Date()]
        if restarts.count <= 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { DictationStore.shared.start() } }
        } else {
            launchError = L("El dictado se cierra solo. Apágalo y vuelve a encenderlo.")
        }
    }

    func stop() {
        send(.quit)
        connecting?.cancel()
        link?.close()
        link = nil
        state = nil
    }

    func send(_ c: DictationCommand) { link?.send(["command": c]) }

    /// Only the helper may type in other apps.
    func deliver(_ d: DictationDelivery) async -> DictationDelivered {
        guard let link, state?.accessibility == true else { return .init(delivered: false, why: L("El dictado no está listo y es quien puede escribir.")) }
        guard delivering == nil else { return .init(delivered: false, why: L("Todavía estoy escribiendo lo anterior.")) }
        return await withCheckedContinuation { c in
            delivering = c
            link.send(d)
            let long = 8 + Double(d.text.count) / 100
            deliveryEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(long))
                if !Task.isCancelled { self?.handOver(.init(delivered: false, why: L("El dictado no contestó."))) }
            }
        }
    }

    private func handOver(_ r: DictationDelivered) {
        deliveryEnd?.cancel()
        delivering?.resume(returning: r)
        delivering = nil
    }

    // MARK: settings

    /// Once, on the first start of the version with two languages: until then dictation was in Spanish for
    /// everyone. Who already used it keeps it, even if the app now follows a Mac in English.
    static func keepLanguage(_ d: UserDefaults) {
        guard !d.bool(forKey: "dictationLanguageKept") else { return }
        d.set(true, forKey: "dictationLanguageKept")
        if d.bool(forKey: "dictationSetupShown"), d.string(forKey: "dictationLocale") == nil { d.set(DictationConfig().locale, forKey: "dictationLocale") }
    }

    var config: DictationConfig {
        get {
            var c = DictationConfig()
            let d = UserDefaults.standard
            c.key = d.string(forKey: "dictationKey").flatMap(DictationConfig.Key.init) ?? .fn
            c.orderKey = Self.orderKey(d.string(forKey: "orderKey"), typing: c.key)
            c.locale = d.string(forKey: "dictationLocale") ?? (L10n.isEnglish ? "en-US" : c.locale)
            c.replacements = d.dictionary(forKey: "dictationReplacements") as? [String: String] ?? Self.defaultReplacements
            // the user's words first, then their projects: the model takes a limited number of hints
            var seen = Set<String>()
            c.vocabulary = Array((Self.words(customWords) + projects + Self.defaultWords).filter { seen.insert($0.lowercased()).inserted }.prefix(100))
            return c
        }
        set {
            let d = UserDefaults.standard
            d.set(newValue.key.rawValue, forKey: "dictationKey")
            if newValue.orderKey != orderKeyShown { d.set(newValue.orderKey?.rawValue ?? "off", forKey: "orderKey") }
            d.set(newValue.locale, forKey: "dictationLocale")
            d.set(newValue.replacements, forKey: "dictationReplacements")
            objectWillChange.send()
            push()
        }
    }

    private var orderKeyShown: DictationConfig.Key? { config.orderKey }

    /// Right ⌥ unless the user chose another one. If that is the key for typing, the next free one.
    nonisolated static func orderKey(_ saved: String?, typing: DictationConfig.Key) -> DictationConfig.Key? {
        if saved == "off" { return nil }
        return ([saved.flatMap(DictationConfig.Key.init)] + [.rightOption, .rightCommand]).compactMap { $0 }.first { $0 != typing }
    }

    var customWords: String {
        get { UserDefaults.standard.string(forKey: "dictationWords") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "dictationWords"); objectWillChange.send(); push() }
    }

    private static func words(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Project names are words the user says all the time and no dictionary has.
    func learn(projects names: [String]) {
        let clean = Array(Set(names.map { ($0 as NSString).lastPathComponent }.filter { $0.count > 2 })).sorted()
        guard clean != projects else { return }
        projects = clean
        if enabled { push() }
    }

    private func writeConfig() {
        try? FileManager.default.createDirectory(atPath: DictationPaths.dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(config).write(to: URL(fileURLWithPath: DictationPaths.config), options: .atomic)
    }

    private func push() {
        writeConfig()
        if !isActive { send(.reload) }
    }

    static let defaultWords = ["Macman", "Claude Code", "Claude", "Codex", "GitHub", "pull request", "commit", "push", "merge", "rebase", "branch",
                               "worktree", "deploy", "staging", "frontend", "backend", "endpoint", "TypeScript", "JavaScript", "Swift", "SwiftUI",
                               "Python", "React", "Next.js", "Node", "pnpm", "Docker", "Postgres", "Supabase", "Vercel", "Tailwind", "GraphQL",
                               "API", "JSON", "webhook", "build", "test", "bug", "refactor", "prompt", "token", "launchd", "useEffect"]
    nonisolated static let defaultReplacements = ["cloud code": "Claude Code", "clod code": "Claude Code", "super base": "Supabase", "soup base": "Supabase",
                                      "git hub": "GitHub", "type script": "TypeScript", "java script": "JavaScript", "next js": "Next.js", "pul request": "pull request",
                                      // what the Spanish model writes for them (measured); never plain Spanish words like "su base"
                                      "next. j s": "Next.js", "next j s": "Next.js", "bercelli": "Vercel", "bercel": "Vercel", "versel": "Vercel",
                                      "supa base": "Supabase", "use effect": "useEffect"]
}

// MARK: - Settings

struct DictationSettings: View {
    @ObservedObject private var store = DictationStore.shared
    @State private var words = DictationStore.shared.customWords
    @State private var newFrom = ""
    @State private var newTo = ""
    @State private var fnFree = DictationStore.fnKeyIsFree

    private static let locales = [("es-MX", L("Español (México)")), ("es-US", L("Español (Estados Unidos)")), ("es-ES", L("Español (España)")),
                                  ("es-CL", L("Español (Chile)")), ("en-US", L("Inglés"))]
    private static let keys: [(DictationConfig.Key, String)] = [(.fn, L("fn 🌐")), (.rightCommand, L("⌘ derecha")), (.rightOption, L("⌥ derecha"))]

    var body: some View {
        SwiftUI.Section {
            Toggle("Dictar con la voz en cualquier app", isOn: $store.enabled)
            note(L("Mantén pulsada la tecla y habla; al soltarla, el texto se escribe donde está el cursor. Con dos toques queda escuchando hasta el siguiente toque. Al dictar nunca pulsa Intro por ti. El audio se transcribe en tu Mac: no se guarda ni sale de él."))
            if let e = store.launchError { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
        }
        if store.enabled {
            if let s = store.state { setup(s) }
            SwiftUI.Section("Órdenes a Macman") {
                Picker("Tecla para órdenes", selection: Binding(get: { store.config.orderKey }, set: { store.config.orderKey = $0 })) {
                    ForEach(Self.keys.filter { $0.0 != store.config.key }, id: \.0) { Text($0.1).tag(DictationConfig.Key?.some($0.0)) }
                    Text("Ninguna").tag(DictationConfig.Key?.none)
                }
                note(L("Mantenla pulsada y dilo: ") + IslandController.orderExamples + L(" La respuesta sale en la isla."))
                note(L("Las órdenes se entienden en tu Mac. Lo que no reconozca se envía como texto a tu asistente (Claude o ChatGPT), que solo puede consultar. Apagar, cerrar o borrar siempre te pide un clic."))
            }
            SwiftUI.Section("Opciones") {
                Picker("Tecla para escribir", selection: Binding(get: { store.config.key }, set: { store.config.key = $0 })) {
                    ForEach(Self.keys, id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker("Idioma", selection: Binding(get: { store.config.locale }, set: { store.config.locale = $0 })) {
                    ForEach(Self.locales, id: \.0) { Text($0.1).tag($0.0) }
                }
                TextField("Palabras que usas", text: $words, prompt: Text("Supabase, Warp, kubectl"), axis: .vertical)
                    .lineLimit(1...4)
                    .onSubmit { store.customWords = words }
                    .onDisappear { if words != store.customWords { store.customWords = words } }
                note(L("Ayudan a reconocer nombres propios y términos técnicos. Tus proyectos ya están incluidos."))
            }
            SwiftUI.Section("Correcciones") {
                ForEach(store.config.replacements.sorted { $0.key < $1.key }, id: \.key) { from, to in
                    HStack {
                        Text(from).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary).accessibilityLabel("se escribe")
                        Text(to)
                        Spacer()
                        Button { store.config.replacements[from] = nil } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Quitar \(from)")
                    }
                }
                HStack {
                    TextField("Si entiende", text: $newFrom)
                    TextField("Escribe", text: $newTo)
                    Button("Añadir") {
                        store.config.replacements[newFrom.trimmingCharacters(in: .whitespaces).lowercased()] = newTo.trimmingCharacters(in: .whitespaces)
                        newFrom = ""; newTo = ""
                    }
                    .disabled(newFrom.trimmingCharacters(in: .whitespaces).isEmpty || newTo.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    @ViewBuilder private func setup(_ s: DictationState) -> some View {
        SwiftUI.Section("Lo que necesita") {
            step(L("Micrófono"), done: s.microphone == .granted, button: s.microphone == .denied ? L("Abrir Ajustes…") : L("Permitir…")) { store.send(.requestMicrophone) }
            step(L("Accesibilidad, para leer la tecla y escribir el texto"), done: s.accessibility, button: L("Permitir…")) { store.send(.requestAccessibility) }
            if let p = s.modelProgress {
                HStack { Text("Descargando el idioma"); Spacer(); ProgressView(value: p).frame(width: 140) }
            } else {
                step(L("Idioma en este Mac (se descarga de Apple una vez)"), done: s.model, button: L("Descargar")) { store.send(.installModel) }
            }
            if store.config.key == .fn {
                step(L("Tecla 🌐 libre: en Teclado, «Al pulsar 🌐» → «No hacer nada»"), done: fnFree, button: L("Abrir Teclado…")) {
                    open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in fnFree = DictationStore.fnKeyIsFree }
            }
            switch s.phase {
            case .conflict:
                Label("Wispr Flow está abierto y también usa fn. Ciérralo, o elige otra tecla aquí abajo.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            case .ready: Label("Listo para dictar.", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
            default: EmptyView()
            }
            if let e = s.error { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
        }
    }

    private func step(_ title: String, done: Bool, button: String, _ run: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            if done { Label("Listo", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } else { Button(button, action: run) }
        }
    }

    private func note(_ t: String) -> some View {
        Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func open(_ url: String) { URL(string: url).map { _ = NSWorkspace.shared.open($0) } }
}
