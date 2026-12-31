import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

// Shortcuts that work from any app: Carbon's RegisterEventHotKey, which needs no permission and only
// tells about these combinations, never about what else is typed.

/// A key with its modifiers. It is the place of the key on the keyboard; the letter to show depends on the layout.
struct KeyCombo: Equatable {
    let key: Int
    let modifiers: Int                   // Carbon's: cmdKey, optionKey…

    private static let signs: [(carbon: Int, flag: NSEvent.ModifierFlags, word: String, sign: String)] =
        [(controlKey, .control, "control", "⌃"), (optionKey, .option, "option", "⌥"), (shiftKey, .shift, "shift", "⇧"), (cmdKey, .command, "command", "⌘")]
    private static let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
    private static let named: [Int: String] = [kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                                               kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"]

    init(key: Int, modifiers: Int) { self.key = key; self.modifiers = modifiers }

    init(_ e: NSEvent) {
        self.init(key: Int(e.keyCode), modifiers: Self.signs.reduce(0) { $0 | (e.modifierFlags.contains($1.flag) ? $1.carbon : 0) })
    }

    /// As it is kept in the settings: "control+option+command+34".
    var stored: String { (Self.signs.filter { modifiers & $0.carbon != 0 }.map(\.word) + ["\(key)"]).joined(separator: "+") }

    init?(stored: String) {
        let parts = stored.split(separator: "+").map(String.init)
        guard let last = parts.last, let key = Int(last), (0..<128).contains(key) else { return nil }
        var mods = 0
        for p in parts.dropLast() {
            guard let s = Self.signs.first(where: { $0.word == p }) else { return nil }
            mods |= s.carbon
        }
        self.init(key: key, modifiers: mods)
    }

    /// "⌃⌥⌘I".
    var text: String { Self.signs.filter { modifiers & $0.carbon != 0 }.map(\.sign).joined() + keyName }

    var keyName: String {
        if let i = Self.functions.firstIndex(of: key) { return "F\(i + 1)" }
        return key == kVK_Space ? L("Espaciadora") : Self.named[key] ?? Self.letter(key) ?? "?"
    }

    /// For VoiceOver, which does not read the signs.
    var spoken: String { (Self.signs.filter { modifiers & $0.carbon != 0 }.map { $0.word.capitalized } + [keyName]).joined(separator: " ") }

    /// What that key writes with the layout of now.
    static func letter(_ key: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, count = 0, out = [UniChar](repeating: 0, count: 4)
        let ok = data.withUnsafeBytes { b in
            UCKeyTranslate(b.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(key), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &count, &out)
        }
        let s = String(utf16CodeUnits: out, count: count).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return ok == noErr && !s.isEmpty ? s.uppercased() : nil
    }

    /// Taken everywhere, it must not be one that writes or that every app uses: ⌘C, ⌃C, ⌥2…
    var isAllowed: Bool {
        let n = [controlKey, optionKey, cmdKey].filter { modifiers & $0 != 0 }.count
        return Self.functions.contains(key) || (key == kVK_Space ? n >= 1 : n >= 2)
    }

    /// macOS's own shortcut for that key, if it is on. Whether another app has it cannot be known.
    var isMacOS: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        // function keys and arrows carry fn by themselves; for a letter, with fn is another shortcut
        let fn = Self.functions.contains(key) || Self.named[key] != nil ? Int(kEventKeyModifierFnMask) : 0
        return all.contains { $0[kHISymbolicHotKeyEnabled] as? Bool == true && $0[kHISymbolicHotKeyCode] as? Int == key && ($0[kHISymbolicHotKeyModifiers] as? Int ?? 0) & ~fn == modifiers }
    }
}

@MainActor @Observable
final class HotKeys {
    static let shared = HotKeys()

    enum Action: Int, CaseIterable, Identifiable {
        case island = 1, next
        var id: Int { rawValue }
        var title: String { self == .island ? L("Abrir o cerrar la isla") : L("Ir a la sesión que te espera") }
        var key: String { self == .island ? "islandKeyOpen" : "islandKeyNext" }
        /// The one offered, off until the user turns it on. I for the island and J beside it. With ⌃⌥⌘, neither macOS nor browsers, Warp, VS Code or Cursor use them.
        var standard: KeyCombo { KeyCombo(key: self == .island ? kVK_ANSI_I : kVK_ANSI_J, modifiers: controlKey | optionKey | cmdKey) }
    }

    /// Why a shortcut does not work, in words.
    private(set) var problems: [Action: String] = [:]
    private(set) var combos: [Action: KeyCombo] = [:]
    /// Waiting for the user to press the new one.
    private(set) var recording: Action?
    @ObservationIgnored var pressed: (Action) -> Void = { $0 == .island ? IslandController.shared.toggleByKey() : IslandController.shared.goToNextWaiting() }
    @ObservationIgnored private let d: UserDefaults
    @ObservationIgnored private var refs: [EventHotKeyRef] = []
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var on = false
    private static let signature: OSType = 0x4D61_636D      // 'Macm'
    #if TESTING
    static var real = false                                 // the tests do not take the user's keys
    #else
    static let real = true
    #endif

    init(_ d: UserDefaults = .standard) { self.d = d; read() }

    /// None until the user turns one on: a key taken in every app is not something to come across.
    private func read() {
        combos = [:]
        for a in Action.allCases { combos[a] = d.string(forKey: a.key).flatMap(KeyCombo.init(stored:)) }
    }

    func set(_ c: KeyCombo?, for a: Action) {
        if let c { d.set(c.stored, forKey: a.key) } else { d.removeObject(forKey: a.key) }
        read()
        apply(on)
    }

    /// One click: the one offered, unless the other shortcut has it.
    func turnOn(_ a: Action) {
        if let t = taken(a.standard, for: a) { problems[a] = t } else { set(a.standard, for: a) }
    }

    private func taken(_ c: KeyCombo, for a: Action) -> String? {
        Action.allCases.first { $0 != a && combos[$0] == c }.map { L("\(c.text) ya es el atajo de «\($0.title)».") }
    }

    /// For the button that does the same, only while the shortcut works.
    func hint(_ a: Action) -> String? {
        guard problems[a] == nil, let c = combos[a] else { return nil }
        return L("Desde cualquier app: \(c.text)")
    }

    /// How many are registered now.
    var active: Int { refs.count }

    /// Only while there is an island: without it these keys belong to the app in front.
    func apply(_ on: Bool) {
        self.on = on
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        problems = [:]
        guard on, recording == nil, Self.real else { return removeHandler() }
        for a in Action.allCases {
            guard let c = combos[a] else { continue }
            if c.isMacOS { problems[a] = L("macOS ya usa \(c.text) para otra cosa. Elige otro."); continue }
            guard installHandler() else { problems[a] = L("macOS no dejó activar este atajo."); continue }
            var ref: EventHotKeyRef?
            let e = RegisterEventHotKey(UInt32(c.key), UInt32(c.modifiers), EventHotKeyID(signature: Self.signature, id: UInt32(a.rawValue)), GetEventDispatcherTarget(), 0, &ref)
            if e == noErr, let ref { refs.append(ref) }
            else { problems[a] = e == OSStatus(eventHotKeyExistsErr) ? L("\(c.text) ya está en uso. Elige otro.") : L("macOS no dejó activar este atajo.") }
        }
        if refs.isEmpty { removeHandler() }
    }

    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            var id = EventHotKeyID()
            guard let event, let me, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == HotKeys.signature, let a = Action(rawValue: Int(id.id)) else { return OSStatus(eventNotHandledErr) }
            // Carbon calls on the main thread
            MainActor.assumeIsolated { Unmanaged<HotKeys>.fromOpaque(me).takeUnretainedValue().pressed(a) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }

    private func removeHandler() {
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    // MARK: choosing another one

    func record(_ a: Action) {
        stopRecording()
        recording = a
        apply(on)                        // off meanwhile: pressing the current one must not run it
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated { HotKeys.shared.recorded(KeyCombo(e)) }
            return nil
        }
    }

    /// Esc leaves it as it was and ⌫ removes it. One that would get in the way is not taken, and says why.
    func recorded(_ c: KeyCombo) {
        guard let a = recording else { return }
        if c.modifiers == 0, c.key == kVK_Escape { return stopRecording() }
        if c.modifiers == 0, c.key == kVK_Delete { stopRecording(); return set(nil, for: a) }
        guard c.isAllowed else { problems[a] = L("Usa al menos dos de ⌃ ⌥ ⌘ con otra tecla, o una tecla F."); return }
        if let t = taken(c, for: a) { problems[a] = t; return }
        stopRecording()
        set(c, for: a)
    }

    func stopRecording() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        (monitor, recording) = (nil, nil)
        apply(on)
    }
}

// MARK: - Settings

struct KeyboardSettings: View {
    private var keys: HotKeys { .shared }
    var body: some View {
        ForEach(HotKeys.Action.allCases) { row($0) }
        Text("Activados, funcionan desde cualquier app y con todos los perfiles. Con la isla abierta así: ↑ y ↓ eligen una sesión, Intro va a ella, los números pulsan los botones, ← vuelve y Esc la cierra. Si otra app usa la misma combinación, macOS no lo dice y responden las dos.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .onDisappear { keys.stopRecording() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in keys.stopRecording() }
    }

    private func row(_ a: HotKeys.Action) -> some View {
        let c = keys.combos[a], now = keys.recording == a
        return HStack(spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(a.title)
                if let p = keys.problems[a] { Label(p, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                else if now { Text("Esc lo deja como estaba; ⌫ lo quita.").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: DS.Space.s)
            if !now, c == nil {
                Button { keys.turnOn(a) } label: { Text("Activar") + Text(verbatim: " " + a.standard.text).fontDesign(.monospaced) }
                    .accessibilityLabel("Activar \(a.standard.spoken): \(a.title)")
                Button("Elegir otro…") { keys.record(a) }.accessibilityLabel("Elegir otro atajo: \(a.title)")
            } else {
                if !now, c != a.standard { Button("Restablecer") { keys.turnOn(a) }.buttonStyle(.link).help("Volver a \(a.standard.text)") }
                Button { if now { keys.stopRecording() } else { keys.record(a) } } label: {
                    // monospaced: in the usual letter an I looks like a bar
                    Text(now ? L("Pulsa el atajo…") : c?.text ?? "").fontDesign(now ? .default : .monospaced).frame(minWidth: 96)
                }
                .help("Cambiar el atajo")
                .accessibilityLabel(a.title + ": " + (now ? L("Pulsa el atajo…") : c?.spoken ?? ""))
                if !now {
                    Button { keys.set(nil, for: a) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("Quitar el atajo").accessibilityLabel("Quitar el atajo: \(a.title)")
                }
            }
        }
    }
}

extension View {
    /// Says the shortcut of what this button does, if there is one: who has none has nothing to read.
    @ViewBuilder func shortcutHint(_ a: HotKeys.Action) -> some View { if let t = HotKeys.shared.hint(a) { help(t) } else { self } }
}
