import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum TextInserter {
    enum Outcome: Equatable { case typed, pasted, blocked(String) }

    /// One line, no control characters: neither Return nor Escape can reach a terminal.
    static func sanitize(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
        })).split(separator: " ").joined(separator: " ")
    }

    /// Pieces of at most 20 UTF-16 units that never split an emoji or an accent.
    static func chunks(_ text: String, max: Int = 20) -> [[UniChar]] {
        var out: [[UniChar]] = [], piece: [UniChar] = []
        for ch in text {
            let u = Array(String(ch).utf16)
            if !piece.isEmpty, piece.count + u.count > max { out.append(piece); piece = [] }
            piece += u
        }
        if !piece.isEmpty { out.append(piece) }
        return out
    }

    /// On every key event made here: our own key monitor sees them too, and they are nobody's typing.
    static let mark: Int64 = 0x6D61_636D

    static func events(_ piece: [UniChar]) -> [CGEvent] {
        let source = CGEventSource(stateID: .privateState)
        return [true, false].compactMap { down in
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return nil }
            e.flags = []      // fn may still be down
            e.setIntegerValueField(.eventSourceUserData, value: mark)
            e.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
            return e
        }
    }

    /// `expected` is the app that was in front when dictation started.
    @MainActor static func insert(_ raw: String, expected: pid_t, paste: Bool = false) async -> Outcome {
        let text = sanitize(raw) + (raw.hasSuffix(" ") ? " " : "")
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return .blocked(L("No se entendió nada.")) }
        guard CGPreflightPostEventAccess() else { return .blocked(L("Falta el permiso de Accesibilidad.")) }
        guard !IsSecureEventInputEnabled() else { return .blocked(L("Hay un campo de contraseña activo: no escribo ahí.")) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == expected else { return .blocked(L("Cambiaste de app mientras dictabas.")) }
        if paste, await self.paste(text) { return .pasted }
        for piece in chunks(text) {
            events(piece).forEach { $0.post(tap: .cgSessionEventTap) }
            try? await Task.sleep(for: .milliseconds(4))
        }
        return .typed
    }

    /// The tab in front is the session's: terminals show its name in the window's title, after a sign
    /// of what it is doing, and may cut a long one.
    static func isTab(_ window: String, _ name: String) -> Bool {
        func plain(_ s: String) -> String { s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") }
        let w = plain(window), n = plain(name)
        guard n.count >= 4 else { return false }
        return w == n || w.hasPrefix(n + " ") || w.hasSuffix(" " + n) || w.contains(" " + n + " ") || (window.hasSuffix("…") && w.count >= 12 && n.hasPrefix(w))
    }

    private static func windowTitle(_ app: pid_t) -> String {
        var w: CFTypeRef?, t: CFTypeRef?
        let e = AXUIElementCreateApplication(app)
        AXUIElementSetMessagingTimeout(e, 1)
        guard AXUIElementCopyAttributeValue(e, kAXFocusedWindowAttribute as CFString, &w) == .success, let w, CFGetTypeID(w) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success else { return "" }
        return t as? String ?? ""
    }

    /// Types a task in a session, and presses Return if asked to. It is looked at before and after
    /// typing: anywhere else, those keys would do something.
    @MainActor static func deliver(_ d: DictationDelivery) async -> DictationDelivered {
        guard !d.title.isEmpty, !d.text.isEmpty, d.text.count <= 4000 else { return .init(delivered: false, why: L("No hay nada que enviar.")) }
        func there() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == d.app && isTab(windowTitle(d.app), d.title) }
        let end = Date().addingTimeInterval(3)
        while !there() {
            guard Date() < end else { return .init(delivered: false, why: L("No pude comprobar que su pestaña esté delante.")) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if case .blocked(let why) = await insert(d.text, expected: d.app) { return .init(delivered: false, why: why) }
        guard d.submit else { return .init(delivered: true) }
        try? await Task.sleep(for: .milliseconds(350))      // Return in the same burst is taken for part of a paste
        guard there() else { return .init(delivered: false, why: L("Cambiaste de pestaña: quedó escrito, sin enviar.")) }
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: down)
            e?.flags = []
            e?.setIntegerValueField(.eventSourceUserData, value: mark)
            e?.post(tap: .cgSessionEventTap)
        }
        return .init(delivered: true)
    }

    static func write(_ text: String, to board: NSPasteboard) -> Int {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // clipboard managers that follow nspasteboard.org skip these
        for t in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"] { item.setData(Data(), forType: .init(t)) }
        board.clearContents()
        board.writeObjects([item])
        return board.changeCount
    }

    static func snapshot(_ board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { old in
            let copy = NSPasteboardItem()
            for t in old.types { if let d = old.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
    }

    /// Optional, per app. Reading the clipboard to restore it is what macOS 15.4+ may ask about, so
    /// it is only used where that cannot raise a dialog.
    @MainActor private static func paste(_ text: String) async -> Bool {
        let board = NSPasteboard.general
        if #available(macOS 15.4, *), board.accessBehavior != .alwaysAllow { return false }
        let saved = snapshot(board)
        let mine = write(text, to: board)
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            e?.flags = .maskCommand
            e?.setIntegerValueField(.eventSourceUserData, value: mark)
            e?.post(tap: .cgSessionEventTap)
        }
        try? await Task.sleep(for: .milliseconds(400))
        if board.changeCount == mine { board.clearContents(); board.writeObjects(saved) }   // the user copied nothing meanwhile
        return true
    }
}
