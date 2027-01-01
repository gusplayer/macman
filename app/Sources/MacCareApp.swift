import AppKit
import ServiceManagement
import SwiftUI

/// Always alive (it is the menu bar icon), so it can open the window when a notification asks to.
struct MenuBarLabel: View {
    @ObservedObject private var status = MenuStatus.shared
    @ObservedObject private var router = Router.shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: status.level?.menuSymbol ?? "gauge.with.dots.needle.33percent")
            .accessibilityLabel("Macman" + (status.level.map { ": " + $0.spoken } ?? ""))
            .onChange(of: router.openRequest) { _, _ in
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Closing the window keeps Macman running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // The screens exist from here on.
    func applicationDidFinishLaunching(_ n: Notification) {
        _ = MainWindow.shared
        IslandController.shared.unseen = { AlertCenter.shared.tell($0) }
        IslandController.shared.start(store: Store.shared)
        DictationStore.shared.start()
        AskSetup.shared.start()
    }

    func applicationWillTerminate(_ n: Notification) { DictationStore.shared.send(.quit); CallWatch.shared.stop(); AskServer.shared.stop() }
}

#if !TESTING   // tests/app compiles these sources with its own entry point
@main
#endif
struct MacCareApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    // not observed here: a scene that observes Store is rebuilt on every refresh
    private let store = Store.shared
    @StateObject private var chat: ChatStore
    @StateObject private var accounts = AccountsStore()
    @StateObject private var care = CareStore()

    init() {
        // After a crash or a forced reboot macOS asks "reopen the windows?" and the launch waits for the
        // answer: no icon, no alerts, on the very Mac that just froze. There is no state worth restoring.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        signal(SIGPIPE, SIG_IGN)   // writing to a dead helper must fail, not kill the app
        setenv("MC_LANG", L10n.language, 1)   // every script it runs answers in the language of the window
        Prefs.syncLanguage()                  // and the watchman, which runs on its own, reads the user's choice
        DictationStore.keepLanguage(.standard)
        let s = Store.shared
        _chat = StateObject(wrappedValue: ChatStore(root: s.root))
        AlertCenter.shared.start(root: s.root)
        GuardStore.shared.start()
        Prefs.syncAIModeIfMissing()
        WatchmanInstaller.ensure(root: s.root)
        _ = Updates.shared   // starts Sparkle's daily check (when a feed is configured)
    }

    var body: some Scene {
        Window("Macman", id: "main") {
            MainWindowContent().environmentObject(store).environmentObject(chat).environmentObject(accounts).environmentObject(care)
        }
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Buscar actualizaciones…") { Updates.shared.check() }.disabled(!Updates.shared.canCheck)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Ajustes…") { Router.shared.openSettings() }.keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Ir a") {
                ForEach(Array(Section.allCases.enumerated()), id: \.offset) { i, s in
                    Button(s.title) { Router.shared.open(s) }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                }
                Divider()
                Button("Asistente") { Router.shared.showChat.toggle() }.keyboardShortcut("k", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarView().environmentObject(store)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}


/// The window's content, only while the window is open.
struct MainWindowContent: View {
    @ObservedObject private var window = MainWindow.shared
    var body: some View {
        if window.isOpen { ContentView() } else { Color.clear.frame(minWidth: 900, minHeight: 620) }
    }
}

/// The watchman (bin/monitor.sh under launchd) is what sends alerts. On a Mac where nobody ran
/// install.sh, the app installs it from its own bundled engine once the onboarding is done, and
/// reinstalls it when it points at another copy of the engine or the app was updated (so it
/// restarts with the new code). An app running from a disk image or a translocated folder would
/// leave the watchman pointing at a path that disappears: it offers to move itself first.
enum WatchmanInstaller {
    static let label = "io.github.gusplayer.mac-care.watch"
    private static let versionKey = "watchmanBundleVersion"
    private static let askedMoveKey = "askedMoveToApplications"

    static var runsFromTemporaryPlace: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    static func ensure(root: String) {
        if runsFromTemporaryPlace {
            if !UserDefaults.standard.bool(forKey: askedMoveKey) {
                UserDefaults.standard.set(true, forKey: askedMoveKey)
                DispatchQueue.main.async { offerMove() }
            }
            return
        }
        guard UserDefaults.standard.bool(forKey: "onboarded") else { return }   // the onboarding calls us at the end
        // the menu bar icon is what publishes alerts: start at login unless the user turned it off
        if !UserDefaults.standard.bool(forKey: "loginItemDefaulted") {
            UserDefaults.standard.set(true, forKey: "loginItemDefaulted")
            if SMAppService.mainApp.status != .enabled { Prefs.openAtLogin = true }
        }
        // a renamed or moved app loses its login item; one the user turned off stays off
        let path = Bundle.main.bundlePath
        if UserDefaults.standard.string(forKey: "loginItemPath") != path {
            let wanted = UserDefaults.standard.object(forKey: "openAtLogin") as? Bool ?? true
            if wanted, [.notRegistered, .notFound].contains(SMAppService.mainApp.status) { Prefs.openAtLogin = true }
            UserDefaults.standard.set(path, forKey: "loginItemPath")
        }
        // the panel, if the user has it on, follows the app; an update restarts it by itself (panel.py)
        if runs(PanelSetup.label, from: root) == false { order(["panel", "reload"], root) }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        guard runs(label, from: root) != true || UserDefaults.standard.string(forKey: versionKey) != version else { return }
        // watch-install regenerates the plist for this root and reloads the agent
        order(["watch-install"], root) { UserDefaults.standard.set(version, forKey: versionKey) }
    }

    /// Does that LaunchAgent run this copy of the engine? nil: there is none.
    static func runs(_ label: String, from root: String, home: String = NSHomeDirectory()) -> Bool? {
        guard let data = FileManager.default.contents(atPath: home + "/Library/LaunchAgents/\(label).plist") else { return nil }
        let args = (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])?["ProgramArguments"] as? [String] ?? []
        let prefix = (root as NSString).standardizingPath + "/"
        return args.contains { ($0 as NSString).standardizingPath.hasPrefix(prefix) }
    }

    private static func order(_ args: [String], _ root: String, done: @escaping () -> Void = {}) {
        DispatchQueue.global(qos: .utility).async {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = Paths.childPATH
            if Subprocess.run(["/bin/bash", root + "/bin/mac-care"] + args, env: env, timeout: 60)?.status == 0 { done() }
        }
    }

    /// One-time offer to copy the app to /Applications (or ~/Applications) and reopen it there.
    @MainActor private static func offerMove() {
        let alert = NSAlert()
        alert.messageText = L("Mueve Macman a Aplicaciones")
        alert.informativeText = L("Macman se está ejecutando desde una imagen de disco o una carpeta temporal. Para que el vigilante funcione siempre, debe estar en la carpeta Aplicaciones.")
        alert.addButton(withTitle: L("Mover a Aplicaciones"))
        alert.addButton(withTitle: L("Ahora no"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let dest = moveToApplications() {
            Relaunch.run(dest)
        } else {
            let fail = NSAlert()
            fail.messageText = L("No pude mover Macman")
            fail.informativeText = L("Arrástrala tú a la carpeta Aplicaciones desde el Finder y ábrela desde ahí.")
            fail.runModal()
        }
    }

    /// Copies the bundle (a translocated or disk-image copy cannot be moved) and returns the new
    /// path. An older copy at the destination goes to the Trash first.
    private static func moveToApplications() -> URL? {
        let fm = FileManager.default
        let src = Bundle.main.bundleURL
        let name = src.lastPathComponent
        let userApps = URL(fileURLWithPath: NSHomeDirectory() + "/Applications")
        for dir in [URL(fileURLWithPath: "/Applications"), userApps] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard fm.isWritableFile(atPath: dir.path) else { continue }
            let dest = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) {
                guard (try? fm.trashItem(at: dest, resultingItemURL: nil)) != nil else { continue }
            }
            guard (try? fm.copyItem(at: src, to: dest)) != nil else { continue }
            // the copy keeps the quarantine flag and would be translocated again; the user
            // already approved this app by opening it
            _ = Subprocess.run(["/usr/bin/xattr", "-dr", "com.apple.quarantine", dest.path], timeout: 30)
            return dest
        }
        return nil
    }
}

/// Quits and opens the app again: from its new place, or in another language.
enum Relaunch {
    @MainActor static func run(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // wait until this instance is gone, then open the moved copy
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"", "sh",
                       String(ProcessInfo.processInfo.processIdentifier), app.path]
        try? p.run()
        NSApp.terminate(nil)
    }
}
