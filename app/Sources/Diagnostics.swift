import AppKit
import SwiftUI
import UserNotifications

/// What a bug report needs, copied by hand: Macman sends nothing by itself. In English, because it is
/// for the project's issues. No names of projects, accounts or processes (only of the app that has the microphone
/// open, to tell why it is or is not a call); the home folder is "~".
enum Diagnostics {
    static func report() async -> String {
        let alerts = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return await Task.detached { build(alerts: alerts) }.value
    }

    private static func build(alerts: UNAuthorizationStatus) -> String {
        let info = Bundle.main.infoDictionary ?? [:], d = UserDefaults.standard
        let value = { (k: String) in info[k] as? String ?? "?" }
        let run = { (cmd: [String]) in Subprocess.run(cmd, timeout: 10).map { String(decoding: $0.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "" }
        let watchman = Subprocess.run(["/bin/launchctl", "print", "gui/\(getuid())/\(WatchmanInstaller.label)"], timeout: 10)
        let state = watchman.map { String(decoding: $0.out, as: UTF8.self) }?.split(separator: "\n")
            .first { $0.contains("state =") }.map { $0.trimmingCharacters(in: .whitespaces) } ?? "not installed"
        let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let lines = [
            "Macman \(value("CFBundleShortVersionString")) (\(value("CFBundleVersion"))), \(Bundle.main.bundleIdentifier ?? "?")",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "\(run(["/usr/sbin/sysctl", "-n", "hw.model"])), \(run(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"])), \(ProcessInfo.processInfo.physicalMemory >> 30) GB, \(free / 1_000_000_000) GB free",
            "language: \(L10n.language) (Mac: \(Locale.preferredLanguages.first ?? "?"))",
            "app at: \(Bundle.main.bundlePath)",
            "engine: \(Helper.shared.statusText)",
            "watchman: \(state)",
            "notifications: \([.authorized: "on", .denied: "off", .notDetermined: "not asked"][alerts] ?? "partial"), full disk access: \(DiskAccess.granted ? "on" : "off")",
            "island: \(d.bool(forKey: "islandEnabled") ? "on" : "off"), dictation: \(DictationStore.isOn(d) ? "on" : "off"), AI: \(d.string(forKey: "aiMode") ?? "auto")",
            SensorWatch.diagnosis(),
            "", "Watchman errors (last lines):", tail(NSHomeDirectory() + "/Library/Logs/mac-care.err"),
        ]
        return clean(lines.joined(separator: "\n"))
    }

    private static func tail(_ path: String) -> String {
        guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else { return "none" }
        return String(decoding: data.suffix(4000), as: UTF8.self).split(separator: "\n").suffix(15).joined(separator: "\n")
    }

    /// Without the home folder or the user's name.
    static func clean(_ text: String, home: String = NSHomeDirectory(), user: String = NSUserName()) -> String {
        let t = text.replacingOccurrences(of: home, with: "~")
        return user.count < 3 ? t : t.replacingOccurrences(of: user, with: "<user>")
    }
}

struct CopyDiagnosticsRow: View {
    @State private var copied = false
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Diagnóstico para reportar un fallo")
                Text("Versión, permisos y errores del vigilante. Se copia; Macman no envía nada.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(copied ? "Copiado" : "Copiar diagnóstico") {
                Task { copyText(await Diagnostics.report()); copied = true }
            }
        }
    }
}
