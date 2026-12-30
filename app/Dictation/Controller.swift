import AppKit
import AVFoundation
import Speech

/// Talk key → microphone → on-device transcription → text typed in the app that was in front, or,
/// with the other key, an order handed to Macman.
@MainActor
final class DictationController {
    static let maxSeconds = 300.0, maxOrder = 60.0   // hands-free forgotten open: stop and type
    var changed: (DictationState) -> Void = { _ in }
    var ordered: (DictationOrder) -> Void = { _ in }
    private(set) var state = DictationState() { didSet { if state != oldValue { changed(state) } } }

    private var config = DictationConfig()
    private var monitor = KeyMonitor(DictationConfig())
    private var next: Task<DictationEngine, Error>?  // built ahead: on the key press only the audio start is left
    private var current: (mic: MicCapture, engine: DictationEngine, ready: Task<Void, Error>, app: pid_t, since: Date)?
    private var work: Task<Void, Never>?             // begin and end never overlap
    private var wanted = false, purpose = TalkKeys.Purpose.type, handsFree = false
    private var tail = SpeechTail(), tailing = false, dropped = false
    private var limit: Task<Void, Never>?
    private var poll: Timer?

    // MARK: set-up

    func load() {
        if let d = FileManager.default.contents(atPath: DictationPaths.config),
           let c = try? JSONDecoder().decode(DictationConfig.self, from: d) { config = c }
        monitor.stop()
        monitor = KeyMonitor(config)
        monitor.onAction = { [weak self] purpose, action in
            // another app has the typing key: only the one for orders is ours
            if purpose == .type, action == .begin, self?.state.phase == .conflict { return }
            self?.handle(purpose, action)
        }
        next = nil
        Task { await refresh() }
        let ws = NSWorkspace.shared.notificationCenter
        ws.removeObserver(self)
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didWakeNotification] {
            ws.addObserver(self, selector: #selector(environmentChanged), name: n, object: nil)
        }
    }

    @objc private func environmentChanged(_ n: Notification) {
        if n.name == NSWorkspace.didWakeNotification { monitor.ensureEnabled(); return }
        let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == Self.wispr { Task { await refresh() } }
    }

    private static let wispr = "com.electron.wispr-flow"
    /// Wispr Flow listens to fn too: with both on, both would record.
    private var conflict: Bool {
        config.key == .fn && !NSRunningApplication.runningApplications(withBundleIdentifier: Self.wispr).isEmpty
    }

    private var locale: Locale { Locale(identifier: config.locale) }

    /// Re-reads permissions, model and conflicts, and starts or stops listening accordingly.
    func refresh() async {
        var s = state
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: s.microphone = .granted
        case .notDetermined: s.microphone = .undetermined
        default: s.microphone = .denied
        }
        s.accessibility = AXIsProcessTrusted()
        if #available(macOS 26, *) {
            s.model = await AnalyzerEngine.isInstalled(locale)
        } else {
            s.model = SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
            if SFSpeechRecognizer.authorizationStatus() != .authorized, s.microphone == .granted { s.microphone = .undetermined }
        }
        let ready = s.microphone == .granted && s.accessibility && s.model
        if state.phase != .recording && state.phase != .transcribing {
            if !ready { s.phase = .setup } else if conflict { s.phase = .conflict } else { s.phase = .ready }
            if s.phase == .ready || (s.phase == .conflict && monitor.keys.order != nil) {
                if !monitor.start() {
                    CGRequestListenEventAccess()   // some systems want Input Monitoring as well
                    s.phase = .setup
                    s.error = L("macOS no deja leer la tecla: activa «Macman Dictado» en Monitorización de entrada.")
                }
                if next == nil { prepare() }
            } else {
                monitor.stop()
            }
        }
        s.modelProgress = state.modelProgress
        state = s
        // permissions are granted in System Settings, which tells nobody: look again while something is missing
        if ready { poll?.invalidate(); poll = nil } else if poll == nil {
            poll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.refresh() }
            }
        }
    }

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
            openSettings("Privacy_Microphone")
        } else {
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                if #unavailable(macOS 26) { _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } } }
                await refresh()
            }
        }
    }

    func requestAccessibility() {
        // shows the system's dialog the first time; afterwards only the settings pane helps
        let asked = UserDefaults.standard.bool(forKey: "askedAccessibility")
        UserDefaults.standard.set(true, forKey: "askedAccessibility")
        if asked { openSettings("Privacy_Accessibility") } else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    private func openSettings(_ pane: String) {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane).map { _ = NSWorkspace.shared.open($0) }
    }

    /// Only from the button in Settings: the one step that uses the network.
    func installModel() {
        guard state.modelProgress == nil else { return }
        guard #available(macOS 26, *) else {
            state.error = L("En este macOS el idioma se descarga en Ajustes → Teclado → Dictado.")
            return
        }
        state.modelProgress = 0
        state.error = nil
        let locale = self.locale
        Task {
            // polled: the Progress object changes on its own threads
            let box = ProgressBox()
            let watch = Task {
                while !Task.isCancelled {
                    if let f = box.fraction { state.modelProgress = f }
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
            do {
                try await AnalyzerEngine.installModel(locale) { box.set($0) }
            } catch { state.error = L("No se pudo descargar el idioma: \(error.localizedDescription)") }
            watch.cancel()
            state.modelProgress = nil
            await refresh()
        }
    }

    private func prepare() {
        let locale = self.locale, vocabulary = config.vocabulary
        next = Task {
            if #available(macOS 26, *) { return try await AnalyzerEngine(locale: locale, vocabulary: vocabulary) }
            return try RecognizerEngine(locale: locale, vocabulary: vocabulary)
        }
    }

    // MARK: dictating

    /// From the island's buttons: hands-free until the button or the key ends it; an order, also when
    /// the voice stops.
    func toggle(_ p: TalkKeys.Purpose = .type) {
        if tailing { tailing = false; return }      // pressed again: enough
        if wanted || state.phase == .recording { monitor.keys.reset(); handle(purpose, .finish) } else {
            guard state.phase == .ready || state.phase == .conflict else { return }
            if p == .order { monitor.keys.order?.latch() } else { monitor.keys.type.latch() }
            handle(p, .begin, handsFree: true)
        }
    }

    func cancel() { if tailing { dropped = true; tailing = false }; monitor.keys.reset(); handle(purpose, .cancel) }

    private func handle(_ p: TalkKeys.Purpose, _ action: TalkKey.Action, handsFree: Bool = false) {
        switch action {
        case .none: break
        case .begin:
            guard !wanted else { return }
            wanted = true
            purpose = p
            self.handsFree = handsFree
            tailing = false               // the next one starts: the last one is over
            chain { await $0.begin(order: p == .order) }
        case .finish, .cancel:
            guard wanted, p == purpose else { return }      // the other key: this recording is not its own
            wanted = false
            chain { await $0.end(use: action == .finish, order: p == .order) }
        }
    }

    private func chain(_ step: @escaping @MainActor (DictationController) async -> Void) {
        let before = work
        work = Task { await before?.value; await step(self) }
    }

    private func begin(order: Bool) async {
        // fn+arrow comes right after fn: waiting a moment keeps the microphone (and its orange dot) off
        // (longer for ⌥ or ⌘: they are held for shortcuts and symbols all day)
        try? await Task.sleep(for: .milliseconds(order ? 200 : 90))
        guard wanted, current == nil, let app = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        do {
            if next == nil { prepare() }
            let engine = try await next!.value
            guard wanted else { return }             // released meanwhile: the engine stays for the next time
            next = nil
            let mic = MicCapture()
            mic.onLevel = { [weak self] l in Task { @MainActor in
                self?.state.level = l
                self?.tail.hear(l, at: ProcessInfo.processInfo.systemUptime)
            } }
            tail = SpeechTail()
            try mic.start(to: engine.format) { engine.feed($0) }     // before the model: nothing said is lost
            let ready = Task { try await engine.start { text in Task { @MainActor in
                if self.state.phase == .recording { self.state.partial = text }
            } } }
            current = (mic, engine, ready, app, Date())
            var s = state
            s.phase = .recording; s.forOrder = order; s.handsFree = handsFree; s.partial = ""; s.level = 0; s.error = nil; s.undelivered = nil
            state = s
            limit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(order ? Self.maxOrder : Self.maxSeconds))
                if !Task.isCancelled { self?.monitor.keys.reset(); self?.handle(order ? .order : .type, .finish) }
            }
            if order, handsFree { stopWithTheVoice() }
        } catch {
            next = nil
            wanted = false
            monitor.keys.reset()
            fail(error)
        }
    }

    /// A pause to think is shorter than this; and if nobody says anything, forget it.
    private func stopWithTheVoice() {
        let start = ProcessInfo.processInfo.systemUptime
        Task { [weak self] in
            while let self, self.wanted, self.handsFree, self.current != nil {
                let now = ProcessInfo.processInfo.systemUptime
                let words = !self.state.partial.isEmpty      // a click or a door is not somebody talking
                if words ? self.tail.isDone(now: now, quiet: 1.6) : now - start > 8 {
                    self.monitor.keys.reset()
                    return self.handle(.order, words ? .finish : .cancel)
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func end(use: Bool, order: Bool) async {
        limit?.cancel()
        guard let c = current else { return }
        current = nil
        var use = use
        if use, !wanted {                            // the rest of the last words
            tailing = true; dropped = false
            let released = ProcessInfo.processInfo.systemUptime
            // an order may have a pause in it; when typing, the text should come soon
            while tailing, !tail.isOver(released: released, now: ProcessInfo.processInfo.systemUptime, quiet: order ? 0.9 : 0.6) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            tailing = false
            if dropped { use = false }
        }
        c.mic.stop()
        state.level = 0
        state.phase = use ? .transcribing : .ready
        defer {
            state.partial = ""
            state.phase = .ready
            if next == nil { prepare() }
            Task { await refresh() }
        }
        do {
            guard use else {
                try? await c.ready.value
                return await c.engine.cancel()
            }
            try await c.ready.value
            let text = Replacements.apply(config.replacements, to: TextInserter.sanitize(try await c.engine.finish()))
            if order {
                // silence after a short press is somebody who changed their mind
                if !text.isEmpty || Date().timeIntervalSince(c.since) > 1 { ordered(DictationOrder(heard: text)) }
                return
            }
            guard !text.isEmpty else { return }
            // a space after it, so the next dictation does not stick to this one
            if case .blocked(let why) = await TextInserter.insert(text + " ", expected: c.app) {
                state.error = why
                state.undelivered = text
            }
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        switch error {
        case DictationError.noMicrophone: state.error = L("No encuentro un micrófono.")
        case DictationError.modelNotInstalled: state.error = L("Falta descargar el idioma en Ajustes.")
        case DictationError.unsupportedLocale: state.error = L("Este Mac no puede transcribir ese idioma.")
        case DictationError.onDeviceUnavailable: state.error = L("Este macOS no transcribe ese idioma sin enviarlo a Apple.")
        default: state.error = L("No pude transcribir: \(error.localizedDescription)")
        }
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: Progress?
    func set(_ p: Progress) { lock.withLock { progress = p } }
    var fraction: Double? { lock.withLock { progress?.fractionCompleted } }
}

/// The user's own corrections ("soup base" → "Supabase"): whole words, any case, longest first.
enum Replacements {
    static func apply(_ rules: [String: String], to text: String) -> String {
        var out = text
        for (from, to) in rules.sorted(by: { ($0.key.count, $0.key) > ($1.key.count, $1.key) }) where !from.isEmpty {
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: from) + "(?![\\p{L}\\p{N}])"
            out = out.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: to),
                                           options: [.regularExpression, .caseInsensitive])
        }
        return out
    }
}
