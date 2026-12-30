import AppKit
import Carbon

/// Sleep, restart and shut down, from the island. Always asked for by the user, never by the watchman.
enum PowerAction: String, CaseIterable, Identifiable {
    case sleep, restart, shutDown
    var id: String { rawValue }
    var title: String { [L("Reposo"), L("Reiniciar"), L("Apagar")][index] }
    var icon: String { ["moon.fill", "arrow.clockwise", "power"][index] }
    var help: String { [L("Poner el Mac en reposo ahora"), L("Reiniciar el Mac"), L("Apagar el Mac")][index] }
    /// It closes everything that is open: a second click confirms it.
    var needsConfirmation: Bool { self != .sleep }
    private var index: Int { Self.allCases.firstIndex(of: self)! }

    /// What the user should know before pressing.
    static func warning(busy: Int) -> String {
        guard busy > 0 else { return L("Al apagar o reiniciar, cada app te pregunta si tienes algo sin guardar.") }
        return busy == 1 ? L("Una sesión de IA está trabajando: se interrumpirá.") : L("\(busy) sesiones de IA están trabajando: se interrumpirán.")
    }

    /// The same on its page, where sleeping, which interrupts nothing, is an option too.
    static func note(busy: Int) -> String {
        busy == 0 ? warning(busy: 0) : (busy == 1 ? L("Al apagar o reiniciar se interrumpe 1 sesión de IA que está trabajando.") : L("Al apagar o reiniciar se interrumpen \(busy) sesiones de IA que están trabajando."))
    }

    /// Off the main thread: the first time, macOS asks for permission and waits. Returns what went wrong.
    func run() -> String? {
        if self == .sleep {
            return Subprocess.run(["/usr/bin/pmset", "sleepnow"], timeout: 20)?.status == 0 ? nil : L("macOS no pudo entrar en reposo.")
        }
        // The orderly way, as in the  menu: apps get to ask about unsaved work and can stop it.
        let e = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(self == .restart ? kAERestart : kAEShutDown),
                                       targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow"),
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        do { _ = try e.sendEvent(options: [.waitForReply], timeout: 60); return nil } catch let error as NSError {
            switch error.code {
            case Int(errAEEventNotPermitted): return L("Falta permiso: Privacidad y seguridad → Automatización → Macman.")
            case Int(errAETimeout): return nil       // it is waiting for some app to close
            default: return L("macOS no lo permitió (\(error.code)).")
            }
        }
    }
}
