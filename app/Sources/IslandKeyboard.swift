import AppKit
import Carbon.HIToolbox
import SwiftUI

// The island with the keyboard. Its window never takes the focus; opened with its shortcut, an invisible
// one does it for it. macOS lends the keyboard to a panel that does not activate its app: the app in
// front stays in front, and gets it back as soon as the panel goes away.

/// What a key does on the open island. nil: nothing. `leave`: it was meant for the app in front.
enum IslandKey: Equatable {
    case up, down, go, back, forward, close, press(Int), leave

    private static let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
    private static let keypad = [kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]

    static func read(_ code: Int, command: Bool = false, repeated: Bool = false) -> IslandKey? {
        if code == kVK_Escape { return .close }
        if command { return .leave }
        switch code {
        case kVK_UpArrow: return .up
        case kVK_DownArrow: return .down
        case kVK_LeftArrow: return .back
        case kVK_RightArrow: return .forward
        // held down, it would press again what comes next
        case kVK_Return, kVK_ANSI_KeypadEnter: return repeated ? nil : .go
        case kVK_Tab, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_Help, kVK_CapsLock, kVK_Function: return nil
        default: break
        }
        if let n = digits.firstIndex(of: code) ?? keypad.firstIndex(of: code) { return repeated ? nil : .press(n + 1) }
        return KeyCombo(key: code, modifiers: 0).isAllowed ? nil : .leave      // the F keys do nothing
    }
}

final class KeyCatcher: NSPanel {
    var press: (IslandKey) -> Void = { _ in }, lost: () -> Void = {}

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        alphaValue = 0
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setAccessibilityElement(false)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with e: NSEvent) { take(e) }
    /// Every combination with ⌘ comes here first: left alone, ⌘Q would quit Macman, not the app in front.
    override func performKeyEquivalent(with e: NSEvent) -> Bool { take(e); return true }
    override func resignKey() { super.resignKey(); lost() }

    private func take(_ e: NSEvent) {
        guard e.type == .keyDown else { return }
        if let k = IslandKey.read(Int(e.keyCode), command: !e.modifierFlags.isDisjoint(with: [.command, .control]), repeated: e.isARepeat) { press(k) }
    }
}

@MainActor
final class IslandKeys {
    static let shared = IslandKeys()
    private var catcher: KeyCatcher?
    private(set) var active = false
    fileprivate var lastJump: String?
    #if TESTING
    static var real = false              // the tests do not take the keyboard from the user
    #else
    static let real = true
    #endif

    func begin(on s: IslandSurface) {
        guard !active else { return }
        active = true
        let m = IslandController.shared.model
        (m.keyboard, m.selected) = (true, m.rows.first?.sessionId)
        guard Self.real else { return }
        let c = catcher ?? KeyCatcher()
        c.press = { IslandController.shared.key($0) }
        c.lost = { IslandController.shared.close() }        // the user went to another app
        catcher = c
        // on the same display: the one with the keyboard is the one whose menu bar is lit
        c.setFrameOrigin(CGPoint(x: s.geo.screen.midX, y: s.geo.screen.maxY - 1))
        c.orderFrontRegardless()
        c.makeKey()
    }

    /// Whatever closes the island gives the keyboard back.
    func end() {
        guard active else { return }
        active = false
        let m = IslandController.shared.model
        (m.keyboard, m.selected) = (false, nil)
        catcher?.lost = {}
        catcher?.orderOut(nil)
        IslandController.shared.surfaces.forEach { $0.reach(false) }
    }
}

extension IslandSurface {
    /// The user asked for it: over an app in full screen too, whatever the setting says.
    func reach(_ on: Bool) {
        let usual = Self.behavior(IslandController.shared.model.prefs)
        panel?.collectionBehavior = on ? usual.union(.fullScreenAuxiliary) : usual
        if on { panel?.orderFrontRegardless() }
    }
}

extension IslandController {
    private var openSurface: IslandSurface? { surfaces.first { $0.mode == .expanded } }

    /// The shortcut of the island: opens it where the user is, ready for the keyboard, or closes it.
    func toggleByKey() {
        if openSurface != nil { return close() }
        guard !DictationStore.shared.isActive, model.reply?.thinking != true else { return }
        dismissReply()
        if model.dictationNote != nil { clearNote() }
        guard openByVoice(.main), let s = openSurface else { return }
        s.reach(true)
        IslandKeys.shared.begin(on: s)
        guard IslandKeys.real else { return }
        Task { [weak self] in
            // nobody sees it: the keyboard must not stay here
            try? await Task.sleep(for: .milliseconds(700))
            if IslandKeys.shared.active, !s.seen { self?.close() }
        }
    }

    /// Of the sessions that wait, the one after the last visited: pressing again goes on to the next.
    static func next(_ waiting: [LiveSession], after last: String?) -> LiveSession? {
        guard let i = waiting.firstIndex(where: { $0.sessionId == last }) else { return waiting.first }
        return waiting[(i + 1) % waiting.count]
    }

    /// The shortcut that does the same as "Ir".
    func goToNextWaiting() {
        let waiting = model.sessions.filter(\.isWaiting).sorted { ($0.statusUpdatedAt ?? 0) < ($1.statusUpdatedAt ?? 0) }
        if let s = Self.next(waiting, after: IslandKeys.shared.lastJump) {
            IslandKeys.shared.lastJump = s.sessionId
            return visit(s)
        }
        close()                       // open, it would wait in the queue
        let busy = model.sessions.filter(\.isBusy).count
        show(IslandPeek(icon: "checkmark.circle.fill", color: .green, title: L("Ninguna sesión te espera"),
                        detail: busy > 0 ? (busy == 1 ? L("1 trabajando") : L("\(busy) trabajando")) : (model.sessions.isEmpty ? L("No hay sesiones de IA abiertas") : L("Ninguna está trabajando")),
                        button: L("Ver"), kind: .waits) { [weak self] in _ = self?.openByVoice(.sessions) }, seconds: 3)
    }

    // MARK: with the island open

    /// The rows on screen that the arrows go through.
    var keyRows: [LiveSession] { model.page == .main ? model.rows : (model.page == .sessions ? model.ordered : []) }

    func key(_ k: IslandKey) {
        switch k {
        case .close, .leave: close()
        case .back, .forward:
            if model.page.isTab { turn(k == .back ? -1 : 1) } else if k == .back { back() } else { return }
            if model.page == .main { select(model.rows.first { $0.sessionId == model.selected } ?? model.rows.first) }
        case .up, .down: move(k == .up ? -1 : 1)
        case .go:
            if model.page == .ask { return AskCenter.shared.goOn() }
            if model.page == .talk, let s = model.talkSession { return visit(s) }
            guard let s = keyRows.first(where: { $0.sessionId == model.selected }) else { return }
            if let a = AskCenter.shared.pending(s) { AskCenter.shared.open(a) } else { visit(s) }          // what its row says
        case .press(let n):
            switch model.page {
            case .main, .mac: let l = model.tools(on: model.page); if l.indices.contains(n - 1) { use(l[n - 1]) }
            case .ask: if let a = AskCenter.shared.page { AskCenter.shared.pick(n - 1, a) }
            case .awake: if KeepAwake.choices.indices.contains(n - 1) { stayAwake(KeepAwake.choices[n - 1].seconds) }
            default: break
            }
        }
    }

    private func move(_ step: Int) {
        let rows = keyRows
        guard let i = rows.firstIndex(where: { $0.sessionId == model.selected }) else { return select(step > 0 ? rows.first : rows.last) }
        if rows.indices.contains(i + step) { return select(rows[i + step]) }
        // past the last one of the short list: the page with all of them
        guard step > 0, model.page == .main, model.more > 0 else { return }
        let shown = Set(rows.map(\.sessionId))
        open(IslandPage.sessions)
        select(model.ordered.first { !shown.contains($0.sessionId) })
    }

    private func select(_ s: LiveSession?) {
        model.selected = s?.sessionId
        guard let s, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: s.label + ", " + sessionText(s, done: model.done[s.sessionId] != nil), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

private struct KeyHintKey: EnvironmentKey { static let defaultValue: Int? = nil }
extension EnvironmentValues {
    /// The number that presses this button while the island has the keyboard.
    var keyHint: Int? { get { self[KeyHintKey.self] } set { self[KeyHintKey.self] = newValue } }
}

struct KeyHint: View {
    @Environment(\.keyHint) private var n
    var body: some View {
        if let n { Text(verbatim: "\(n)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 6).padding(.vertical, 4).accessibilityHidden(true) }
    }
}
