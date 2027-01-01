import AppKit
import Foundation
import SwiftUI

// MARK: - Data (mirrors bin/snapshot.py)

struct Health: Decodable {
    struct Mem: Decodable { let pressure: String; let available_pct: Int; let ram_gb: Int; let compressor_mb: Int
        let used_mb: Int?; let available_mb: Int? }
    struct Swap: Decodable { let total: Double; let used: Double }
    struct Disk: Decodable { let free: Double; let total: Double }
    struct CPU: Decodable { let load: [String]; let cores: Int; let used_pct: Double? }
    /// Decided by the engine with the user's thresholds, so the app and the watchman agree.
    struct Levels: Decodable { let memory: String?; let disk: String?; let swap: String?; let cpu: String? }
    struct Thresholds: Decodable { let disk_warn_gb: Double?; let disk_crit_gb: Double? }
    let memory: Mem
    let swap_mb: Swap?
    let disk_gb: Disk
    let cpu: CPU
    let uptime_hours: Double
    let battery: String?
    let levels: Levels?
    let thresholds: Thresholds?

    var load: Double { Double(cpu.load.first ?? "0") ?? 0 }
}

struct AppUsage: Decodable, Identifiable {
    let app: String; let memory_mb: Int; let cpu_pct: Int; let processes: Int
    let bundle: String?
    var id: String { app }
}

struct UsageWindow: Decodable { let tokens: Int; let usd: Double; let messages: Int }

struct ChildProc: Decodable, Identifiable { let pid: Int; let name: String; let mem_mb: Int; let cpu: Double; let start: String?; var id: Int { pid } }

struct Session: Decodable, Identifiable {
    let pid: Int; let session: String; let account: String; let project: String; let status: String
    let age_s: Int; let idle_s: Int; let mem_mb: Int; let cpu: Double
    let children: Int; let children_mem_mb: Int; let children_cpu: Double
    let tokens: Int; let usd: Double; let context_tokens: Int
    let provider: String?
    let pids: [Int]?
    let transcript: String?
    let model: String?
    let cwd: String?
    let children_detail: [ChildProc]?
    let interactive: Bool?
    let needs_input: Bool?       // Claude Code itself says it is waiting for the user
    let waiting_for: String?
    var id: Int { pid }
    var isCodex: Bool { provider == "codex" }
    var totalMemMB: Int { mem_mb + children_mem_mb }
    var isWorking: Bool { status == "trabajando" }
    var isIdle: Bool { needs_input != true && status.hasPrefix("inactiva") }
    /// Asleep long enough to offer closing it.
    var isCloseable: Bool { !isCodex && isIdle && idle_s >= 3 * 3600 }
}

struct Orphan: Decodable, Identifiable {
    let session: String; let project: String; let pids: [Int]; let mem_mb: Int; let cpu: Double
    let names: [String]; let oldest: String
    let starts: [String: String]?
    var id: String { session }
}

struct LimitWindow: Decodable {
    let used_pct: Int; let resets_at: Double?
    var eta: Double? = nil    // when it would reach 100 % at the current pace
    /// A window that already reset has nothing used, whatever the last reading said.
    var usedNow: Int { (resets_at ?? .infinity) < Date().timeIntervalSince1970 ? 0 : used_pct }
}

struct AccountLimit: Decodable {
    let provider: String?
    let loggedIn: Bool?
    let email: String?
    let orgName: String?
    let subscriptionType: String?
    let status: String?
    let windows: [String: LimitWindow]?
    let same_as: String?      // another folder with the same login: one account
}

struct Limits: Decodable {
    let checked: Double?; let accounts: [String: AccountLimit]?

    /// The account with most room left in both windows: the one to use for the next task.
    var best: (key: String, used: Int, five: Int, week: Int)? {
        (accounts ?? [:]).compactMap { k, a -> (key: String, used: Int, five: Int, week: Int)? in
            guard let w = a.windows, !w.isEmpty else { return nil }
            let five = w["five_hour"]?.usedNow ?? 0, week = w["seven_day"]?.usedNow ?? 0
            return (k, max(five, week), five, week)
        }.min { ($0.used, $0.key) < ($1.used, $1.key) }
    }
    /// Old readings are labelled: they come from the watchman, which waits while memory is tight.
    var ageText: String? {
        guard let checked, Date().timeIntervalSince1970 - checked > 45 * 60 else { return nil }
        return L("dato de \(relative(checked))")
    }
}

struct Agents: Decodable {
    let sessions: [Session]
    let orphans: [Orphan]
    let claude: [String: UsageWindow]
    let accounts: [String: [String: UsageWindow]]
    let limits: Limits?
}

struct DaySpend: Decodable, Identifiable { let day: String; let usd: Double; var id: String { day } }
struct ProjectSpend: Decodable, Identifiable {
    let project: String; let usd: Double; let accounts: [String]?
    var id: String { project }
}
struct DayAccountSpend: Decodable, Identifiable {
    let day: String; let account: String; let usd: Double
    var id: String { day + account }
}
struct HistPoint: Decodable, Identifiable, Equatable {
    let ts: String; let avail: Int; let pressure: Int
    let date: Date          // read once: the chart asks for it several times per point
    var id: String { ts }
    private enum Key: String, CodingKey { case ts, avail, pressure }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        ts = try c.decode(String.self, forKey: .ts)
        avail = try c.decode(Int.self, forKey: .avail)
        pressure = try c.decode(Int.self, forKey: .pressure)
        date = HistPoint.parser.date(from: ts) ?? .distantPast
    }
    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}

struct HealthSnapshot: Decodable { let health: Health }
struct FastSnapshot: Decodable { let health: Health; let apps: [AppUsage] }

struct FullSnapshot: Decodable {
    let health: Health
    let apps: [AppUsage]
    let agents: Agents
    let spend_by_day: [DaySpend]
    let spend_day_account: [DayAccountSpend]
    let spend_by_project: [ProjectSpend]
    let advice: [AdviceItem]
    let history: [HistPoint]
    let alerts: [String]
    let active: ActiveTime?
}


/// One recommendation from bin/advice.py: plain text plus the action that solves it.
struct AdviceItem: Decodable, Identifiable {
    struct Args: Decodable { let categories: [String]?; let pids: [Int]?; let section: String?; let `where`: String?; let starts: [String: String]? }
    let id: String; let severity: String; let title: String; let text: String
    let impact: String?; let action: String?; let args: Args?
}

// MARK: - Overall status in plain language

enum Level: Int, Comparable {
    case ok, busy, danger
    init?(engine s: String?) {
        guard let i = ["ok", "busy", "danger"].firstIndex(of: s ?? "") else { return nil }
        self.init(rawValue: i)
    }
    static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    var color: Color { [Color.green, Color.orange, Color.red][rawValue] }
    var symbol: String { ["checkmark.circle.fill", "exclamationmark.triangle.fill", "xmark.octagon.fill"][rawValue] }
    var menuSymbol: String { ["checkmark.circle", "exclamationmark.triangle", "xmark.octagon"][rawValue] }
    /// What VoiceOver says for a status shown as a color.
    var spoken: String { [L("bien"), L("exigido"), L("en riesgo")][rawValue] }
    /// Small status mark: a dot when all is well, a shape (not only a color) when it is not.
    var dotSymbol: String { ["circle.fill", "exclamationmark.triangle.fill", "xmark.octagon.fill"][rawValue] }
}

/// The status mark used in tiles and meters: shape + color, with a spoken value.
struct LevelDot: View {
    let level: Level
    var size: CGFloat = 9
    var body: some View {
        Image(systemName: level.dotSymbol)
            .font(.system(size: level == .ok ? size : size * 1.25, weight: .semibold))
            .foregroundStyle(level.color)
            .accessibilityLabel("Estado: \(level.spoken)")
    }
}

/// One definition of each level for the whole app: the engine's when it sends it, else the same rule.
extension Health {
    var memoryLevel: Level {
        Level(engine: levels?.memory) ?? (memory.pressure == "critical" ? .danger : (memory.pressure == "warning" ? .busy : .ok))
    }
    var diskLevel: Level {
        Level(engine: levels?.disk) ?? (disk_gb.free < (thresholds?.disk_crit_gb ?? 10) ? .danger : (disk_gb.free < (thresholds?.disk_warn_gb ?? 25) ? .busy : .ok))
    }
    /// macOS grows the swap file as needed, so used/total is always high: compare it with the RAM.
    var swapLevel: Level { Level(engine: levels?.swap) ?? ((swap_mb?.used ?? 0) > Double(memory.ram_gb) * 512 ? .busy : .ok) }
    var cpuLevel: Level { Level(engine: levels?.cpu) ?? (load / Double(max(cpu.cores, 1)) > 1.3 ? .busy : .ok) }

    var memoryUsedGB: Double? { memory.used_mb.map { Double($0) / 1024 } }
    var memoryUsedText: String {
        memoryUsedGB.map { String(format: L("%.1f de %d GB"), $0, memory.ram_gb) } ?? "\(100 - memory.available_pct)%"
    }
    var memoryFraction: Double { memoryUsedGB.map { $0 / Double(max(memory.ram_gb, 1)) } ?? Double(100 - memory.available_pct) / 100 }
}

struct Status {
    let level: Level
    let title: String
    let reasons: [String]

    init(_ h: Health) {
        var reasons: [String] = []
        let free = fmtDisk(h.disk_gb.free)
        // with a single problem the title says it, and the reason does not repeat it
        let alone = [h.diskLevel, h.memoryLevel, h.cpuLevel, h.swapLevel].filter { $0 > .ok }.count == 1
        // the most dangerous first: a full disk is what freezes the Mac (the swap cannot grow)
        switch h.diskLevel {
        case .danger: reasons.append(L("Quedan \(free) de disco. Si se acaba, el Mac se congela: libera espacio ya."))
        case .busy: reasons.append(alone ? L("Quedan \(free). Por debajo de \(fmtDisk(h.thresholds?.disk_crit_gb ?? 10)) el Mac puede congelarse.") : L("El disco se está llenando: quedan \(free)."))
        case .ok: break
        }
        switch h.memoryLevel {
        case .danger: reasons.append(L("La memoria está al límite: cierra apps o sesiones que no uses."))
        case .busy: reasons.append(alone ? L("Hay \(h.memoryUsedText) en uso.") : L("La memoria está exigida (\(h.memoryUsedText) en uso)."))
        case .ok: break
        }
        if h.cpuLevel > .ok { reasons.append(L("El procesador tiene más trabajo del que puede hacer a la vez.")) }
        if h.swapLevel > .ok, let s = h.swap_mb {
            reasons.append(L("Usa \(fmtMem(Int(s.used))) de disco como memoria extra: va más lento."))
        }
        level = max(h.diskLevel, h.memoryLevel, max(h.cpuLevel, h.swapLevel))
        if h.uptime_hours > 72 { reasons.append(L("Lleva \(Int(h.uptime_hours / 24)) días sin reiniciar; reiniciar lo refresca.")) }
        title = level == .danger ? (h.diskLevel == .danger ? L("Casi no queda disco") : L("La memoria está al límite"))
            : level == .ok ? L("Todo en orden")
            : !alone ? L("Tu Mac está exigido")
            : h.diskLevel > .ok ? L("El disco se está llenando") : h.memoryLevel > .ok ? L("La memoria está exigida") : h.cpuLevel > .ok ? L("El procesador está saturado") : L("Tu Mac va más lento")
        self.reasons = reasons
    }
}

/// The main window, found by its id: its title is the name of the open section.
@MainActor
final class MainWindow: ObservableObject {
    static let shared = MainWindow()
    /// Open (even behind others). While it is closed its content is not mounted: SwiftUI would lay
    /// out the whole screen on every refresh for nobody.
    @Published private(set) var isOpen = true

    /// Somebody may be reading it: in front, and not covered, minimized or on another desktop.
    static var isWatched: Bool { NSApp.isActive && isVisible }

    static func isMain(_ w: NSWindow?) -> Bool { w?.identifier?.rawValue.hasPrefix("main") == true }
    static var window: NSWindow? { NSApp.windows.first { isMain($0) } }
    static var isVisible: Bool { window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }

    /// In front of everything, on the display in use. The island's clicks do not make Macman the active
    /// app, and macOS leaves the windows of an app that is not active behind the others: ordering it
    /// front works all the same. A closed window is opened by MenuBarLabel, a moment later.
    static func raise() {
        front()
        #if !TESTING
        NSApp.activate(ignoringOtherApps: true)
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            front()
            guard !NSApp.isActive || window?.isVisible != true else { return }
            // the way any other app would be opened: this one macOS does not ignore
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c)
            front()
        }
        #endif
    }

    static func front(_ pointer: CGPoint = NSEvent.mouseLocation) {
        guard let w = window, w.isVisible || w.isMiniaturized, !(NSApp.isActive && w.isKeyWindow) else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        if !w.styleMask.contains(.fullScreen), let s = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }), let at = w.screen, at != s {
            w.setFrame(moved(w.frame, to: s.visibleFrame), display: true)
        }
        w.collectionBehavior.insert(.moveToActiveSpace)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }

    /// Centred there, and smaller if it does not fit.
    static func moved(_ f: CGRect, to v: CGRect) -> CGRect {
        let s = CGSize(width: min(f.width, v.width), height: min(f.height, v.height))
        return CGRect(x: (v.midX - s.width / 2).rounded(), y: (v.midY - s.height / 2).rounded(), width: s.width, height: s.height)
    }

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { n in
            MainActor.assumeIsolated { if Self.isMain(n.object as? NSWindow) { MainWindow.shared.isOpen = false } }
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { n in
                MainActor.assumeIsolated {
                    guard let w = n.object as? NSWindow, Self.isMain(w), w.isVisible, !MainWindow.shared.isOpen else { return }
                    MainWindow.shared.isOpen = true
                }
            }
        }
    }
}

/// The menu bar icon's level, on its own: the icon must not redraw with every refresh of Store.
@MainActor
final class MenuStatus: ObservableObject {
    static let shared = MenuStatus()
    @Published private(set) var level: Level?
    func set(_ l: Level?) { if l != level { level = l } }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    @Published var health: Health? { didSet { healthChanged() } }
    @Published var apps: [AppUsage] = []
    @Published var full: FullSnapshot?
    @Published var lastError: String?       // a reading failed: the next good one clears it
    @Published var notice: Notice?          // the outcome of something the user asked for
    @Published var busyAction = false

    private var fastRunning = false
    private var fullRunning = false
    private var timers: [Timer] = []

    let root: String = Paths.root

    var status: Status? { health.map(Status.init) }

    private var tick = 0

    struct Notice: Equatable { let text: String; let ok: Bool }

    private func healthChanged() {
        MenuStatus.shared.set(status?.level)
        if let t = health?.thresholds {
            LiveStats.shared.diskWarnGiB = t.disk_warn_gb ?? 25
            LiveStats.shared.diskCritGiB = t.disk_crit_gb ?? 10
        }
    }

    /// Polling follows attention: while the window is in front, health and apps every 5 s and the
    /// full snapshot every 60 s; in the background only health every 30 s, and full every 5 min.
    init() {
        refreshFast()
        refreshFull()
        let t = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.tick += 1
                let active = MainWindow.isWatched
                if active { self.refreshFast() } else if self.tick % 6 == 0 { self.refreshHealth() }
                if (active && self.tick % 12 == 0) || self.tick % 60 == 0 { self.refreshFull(watched: active) }
            }
        }
        t.tolerance = 1      // macOS wakes the processor once for several timers
        timers.append(t)
    }

    /// Commands that change something. They never run twice: if the helper fails or times out
    /// mid-request there is no fallback, because the first attempt may have done the work.
    nonisolated static let mutatingCommands: Set<String> = [
        "stop", "worktree-remove", "care-run", "session", "close-idle", "clean-run", "quarantine-restore", "quarantine-purge"]
    /// Slow on a cold cache (first run measures the disk, Docker, projects…).
    nonisolated static let slowCommands: Set<String> = [
        "care-run", "space-refresh", "clean-run", "limits-refresh", "full", "space", "explore"]

    nonisolated static func timeout(_ args: [String]) -> Double { slowCommands.contains(args.first ?? "") ? 900 : 120 }

    /// Runs a snapshot.py command. Uses the long-lived helper (no Python start-up per call). An
    /// error from the helper comes back as `{"error": "…"}` (see `errorMessage`). Read-only
    /// commands fall back to a one-off process when the helper cannot be reached.
    nonisolated static func run(_ root: String, _ args: [String]) -> Data? {
        let mutating = mutatingCommands.contains(args.first ?? "")
        switch Helper.shared.request(root: root, args: args, timeout: timeout(args), mutating: mutating) {
        case .result(let d): return d
        case .error(let msg): return try? JSONSerialization.data(withJSONObject: ["error": msg])
        case .timedOut: return nil   // it may still be working, or be stuck the same way: never re-run
        case .unavailable, .died: return mutating ? nil : runOnce(root, args)
        }
    }

    nonisolated static func runOnce(_ root: String, _ args: [String]) -> Data? {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Paths.childPATH
        // own process group: a hung docker/psql below Python is killed with it on timeout
        guard let r = Subprocess.run([Paths.python, "-I", "-B", root + "/bin/snapshot.py"] + args, env: env, timeout: timeout(args)),
              r.status == 0 else { return nil }
        return r.out
    }

    /// The failure in a reply, if any: no reply at all, a helper error (`{"error": …}`) or an
    /// action that refused (`{"ok": false, "error": …}`).
    nonisolated static func errorMessage(_ data: Data?) -> String? {
        guard let data else { return L("No pude ejecutar mac-care.") }
        guard data.count < 8192, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let e = obj["error"] as? String, obj["ok"] as? Bool != true { return e }
        if obj["ok"] as? Bool == false { return L("La acción no se pudo completar.") }
        return nil
    }

    private func fetch<T: Decodable>(_ type: T.Type, _ args: [String]) async -> T? {
        let root = self.root
        let data = await Task.detached { Store.run(root, args) }.value
        guard let data else { lastError = L("No pude ejecutar mac-care en \(root)"); return nil }
        if let msg = Store.errorMessage(data) { lastError = msg; return nil }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            lastError = L("Respuesta inesperada de mac-care: \(error.localizedDescription)")
            return nil
        }
    }

    func refreshFast() {
        guard !fastRunning else { return }
        fastRunning = true
        Task {
            if let s = await fetch(FastSnapshot.self, ["fast"]) {
                health = s.health
                apps = s.apps
                lastError = nil
            }
            fastRunning = false
        }
    }

    /// Only the numbers behind the menu bar icon: listing apps costs ~100 ms of CPU.
    func refreshHealth() {
        guard !fastRunning else { return }
        fastRunning = true
        Task {
            if let s = await fetch(HealthSnapshot.self, ["health"]) {
                health = s.health
                lastError = nil
            }
            fastRunning = false
        }
    }

    /// Fresh app list now, for a decision about to be shown.
    func appsNow() async -> [AppUsage] {
        if let s = await fetch(FastSnapshot.self, ["fast"]) { health = s.health; apps = s.apps }
        return apps
    }

    func refreshFull(watched: Bool = true) { Task { await loadFull(watched: watched) } }

    /// Returns once `full` is up to date, also when somebody else had asked for it.
    /// `watched`: false skips what costs most and nobody would see.
    func loadFull(watched: Bool = true) async {
        if fullRunning {
            for _ in 0..<100 where fullRunning { try? await Task.sleep(for: .milliseconds(100)) }
            return
        }
        fullRunning = true
        if let s = await fetch(FullSnapshot.self, watched ? ["full"] : ["full", "background"]) {
            full = s
            DictationStore.shared.learn(projects: s.agents.sessions.map(\.project) + s.spend_by_project.map(\.project))
            health = s.health
            apps = s.apps
        }
        fullRunning = false
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))      // whoever follows `full` gets it on the next turn
    }

    private struct StopReply: Decodable { let ok: Bool?; let error: String?; let still_running: Bool?; let name: String? }

    /// `starts` are the start times seen when the user was shown each pid: the engine refuses if
    /// the number now belongs to another program.
    func stop(pids: [Int], starts: [String: String]? = nil) async {
        busyAction = true
        var stopped = 0, problems: [String] = []
        let root = self.root
        for pid in pids {
            let args = ["stop", String(pid)] + (starts?[String(pid)].map { [$0] } ?? [])
            let data = await Task.detached { Store.run(root, args) }.value
            let r = data.flatMap { try? JSONDecoder().decode(StopReply.self, from: $0) }
            if r?.ok == true, r?.still_running != true { stopped += 1 }
            else if r?.still_running == true { problems.append(L("\(r?.name ?? L("El programa")) sigue abierto: puede estar guardando algo.")) }
            else { problems.append(r?.error ?? Store.errorMessage(data) ?? L("No se pudo detener.")) }
        }
        busyAction = false
        if let p = problems.first {
            notice = Notice(text: problems.count == 1 ? p : L("\(p) (y \(problems.count - 1) más)"), ok: false)
        } else {
            notice = Notice(text: stopped == 1 ? L("Se detuvo.") : L("Se detuvieron \(stopped) programas."), ok: true)
        }
        refreshFull()
    }

    func refreshLimits() async {
        busyAction = true
        _ = await fetch(AnyDecodable.self, ["limits-refresh"])
        busyAction = false
        refreshFull()
    }


    func cleanRun() async -> String {
        busyAction = true
        defer { busyAction = false }
        let r = await fetch([String: [String]].self, ["clean-run"])
        refreshFull()
        return r?["output"]?.first ?? L("Listo")
    }
}

/// Accepts any JSON value (used where the result is not shown).
struct AnyDecodable: Decodable {
    init(from decoder: Decoder) throws {
        if var c = try? decoder.unkeyedContainer() {
            while !c.isAtEnd { _ = try? c.decode(AnyDecodable.self) }
        }
    }
}

// MARK: - Formatting

func fmtMem(_ mb: Int) -> String { mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : L("\(mb) MB") }
/// Disk sizes in decimal GB, like Finder and Disk Utility (memory stays in binary GB, like Activity Monitor).
func fmtDisk(_ gib: Double) -> String {
    let gb = gib * 1.073741824
    return gb < 10 ? String(format: "%.1f GB", gb) : "\(Int(gb.rounded())) GB"
}
func fmtDisk(mb: Int) -> String {
    let b = Double(mb) * 1_048_576
    return b >= 1e9 ? String(format: "%.1f GB", b / 1e9) : L("\(Int((b / 1e6).rounded())) MB")
}
func fmtUSD(_ v: Double) -> String {
    // cents only matter for small amounts; "$1,465" reads better than "$1465.46"
    if v >= 100 {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "en_US")
        return "$" + (f.string(from: NSNumber(value: v.rounded())) ?? String(Int(v)))
    }
    return String(format: "$%.2f", v)
}
func fmtAge(_ s: Int) -> String {
    if s < 3600 { return "\(s / 60) min" }
    if s < 86400 { return "\(s / 3600) h" }
    return "\(s / 86400) d \(s % 86400 / 3600) h"
}
func fmtReset(_ ts: Double?) -> String {
    guard let ts else { return "?" }
    let d = Date(timeIntervalSince1970: ts)
    let f = DateFormatter()
    f.locale = L10n.locale
    f.dateFormat = Calendar.current.isDateInToday(d) ? L("'hoy' HH:mm") : "EEEE d, HH:mm"
    return f.string(from: d)
}

func fmtTokens(_ n: Int) -> String {
    n >= 1_000_000 ? String(format: "%.1f M", Double(n) / 1e6) : (n >= 1000 ? "\(n / 1000) K" : "\(n)")
}


// MARK: - Long-lived helper (`snapshot.py serve`)

enum HelperReply {
    case result(Data)
    case error(String)     // the command raised: {"id", "error"}
    case unavailable       // could not start the helper or write the request
    case died              // the helper exited (or was restarted) before replying
    case timedOut
}

/// One Python process for the whole app: requests are JSON lines on its stdin, replies come back
/// by id. Saves the interpreter start-up and keeps the caches warm between calls.
final class Helper: @unchecked Sendable {
    static let shared = Helper()
    private let lock = NSLock()
    private let writeLock = NSLock()   // one request line at a time: long lines could interleave
    private var proc: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var generation = 0         // replies and exits of a replaced helper are ignored
    private var nextId = 0
    private var waiting: [Int: (sem: DispatchSemaphore, mutating: Bool)] = [:]
    private var replies: [Int: HelperReply] = [:]

    /// Called with `lock` held.
    private func start(root: String) -> Bool {
        if let p = proc, p.isRunning { return true }
        generation += 1
        let gen = generation
        buffer = Data()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Paths.python)
        p.arguments = ["-I", "-B", root + "/bin/snapshot.py", "serve"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Paths.childPATH
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }   // EOF: stop polling
            self?.consume(chunk, gen)
        }
        p.terminationHandler = { [weak self] _ in self?.died(gen) }
        do { try p.run() } catch { return false }
        proc = p
        stdin = inPipe.fileHandleForWriting
        return true
    }

    private func consume(_ chunk: Data, _ gen: Int) {
        lock.lock()
        guard gen == generation else { lock.unlock(); return }
        buffer.append(chunk)
        var done: [DispatchSemaphore] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = obj["id"] as? Int,
                  let w = waiting.removeValue(forKey: id) else { continue }   // a late reply (timed out): dropped
            if let r = obj["result"], let d = try? JSONSerialization.data(withJSONObject: r, options: [.fragmentsAllowed]) {
                replies[id] = .result(d)
            } else {
                replies[id] = .error(obj["error"] as? String ?? L("Respuesta vacía del auxiliar"))
            }
            done.append(w.sem)
        }
        lock.unlock()
        done.forEach { $0.signal() }
    }

    private func died(_ gen: Int) {
        lock.lock()
        guard gen == generation else { lock.unlock(); return }
        proc = nil
        stdin = nil
        let all = failAllLocked()
        lock.unlock()
        all.forEach { $0.signal() }
    }

    /// Marks every pending request as failed; the caller signals the returned semaphores.
    private func failAllLocked() -> [DispatchSemaphore] {
        let all = waiting.map { id, w in replies[id] = .died; return w.sem }
        waiting.removeAll()
        return all
    }

    /// Kills the helper (it is stuck); the next request starts a fresh one.
    private func restartLocked() -> [DispatchSemaphore] {
        generation += 1
        let p = proc
        proc = nil
        stdin = nil
        buffer = Data()
        if let p, p.isRunning {
            let pid = p.processIdentifier
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(pid, SIGKILL) } }
        }
        return failAllLocked()
    }

    /// For the diagnostic report.
    var statusText: String {
        lock.lock(); defer { lock.unlock() }
        guard let p = proc, p.isRunning else { return L("detenido (se inicia con la próxima consulta)") }
        return L("corriendo (pid \(p.processIdentifier), generación \(generation), \(waiting.count) consultas pendientes)")
    }

    /// Stops the helper (used before uninstalling).
    func shutdown() {
        lock.lock()
        let all = restartLocked()
        lock.unlock()
        all.forEach { $0.signal() }
    }

    func request(root: String, args: [String], timeout: Double, mutating: Bool) -> HelperReply {
        lock.lock()
        guard start(root: root), let input = stdin else { lock.unlock(); return .unavailable }
        nextId += 1
        let id = nextId
        let sem = DispatchSemaphore(value: 0)
        waiting[id] = (sem, mutating)
        lock.unlock()
        writeLock.lock()
        let wrote = (try? JSONSerialization.data(withJSONObject: ["id": id, "args": args]))
            .map { (try? input.write(contentsOf: $0 + Data([0x0A]))) != nil } ?? false   // SIGPIPE is ignored: a dead pipe throws
        writeLock.unlock()
        if !wrote {
            lock.lock(); waiting.removeValue(forKey: id); replies.removeValue(forKey: id); lock.unlock()
            return .unavailable
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            lock.lock()
            if waiting.removeValue(forKey: id) != nil {
                // Stuck: restart it, unless another action is half-way through (killing it would
                // interrupt that action); a late reply to this id is dropped either way.
                let others = waiting.values.contains { $0.mutating } ? [] : restartLocked()
                lock.unlock()
                others.forEach { $0.signal() }
                return .timedOut
            }
            lock.unlock()   // the reply arrived just now
        }
        lock.lock()
        let r = replies.removeValue(forKey: id) ?? .died
        lock.unlock()
        return r
    }
}

/// A child process in its own process group, so a timeout kills everything it started.
enum Subprocess {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var data = Data()
        var reaped = false
        var killed = false
    }

    /// Runs `argv` (argv[0] is an absolute path) with stdin and stderr on /dev/null, collecting
    /// stdout. Returns nil if it could not start or was killed after `timeout` seconds.
    static func run(_ argv: [String], env: [String: String]? = nil, timeout: Double, mergeStderr: Bool = false) -> (status: Int32, out: Data)? {
        guard let exe = argv.first else { return nil }
        let out = Pipe()
        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fa, out.fileHandleForWriting.fileDescriptor, 1)
        if mergeStderr {
            posix_spawn_file_actions_adddup2(&fa, out.fileHandleForWriting.fileDescriptor, 2)
        } else {
            posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        let cEnv: [UnsafeMutablePointer<CChar>?] = (env ?? ProcessInfo.processInfo.environment).map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &fa, &attr, cArgs, cEnv)
        try? out.fileHandleForWriting.close()
        guard rc == 0 else { try? out.fileHandleForReading.close(); return nil }

        // Read as it arrives: a grandchild that keeps the pipe open must not block us forever.
        let box = Box()
        let eof = DispatchSemaphore(value: 0)
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; eof.signal(); return }
            box.lock.lock(); box.data.append(chunk); box.lock.unlock()
        }
        let watchdog = DispatchWorkItem {
            box.lock.lock(); box.killed = true; box.lock.unlock()
            killpg(pid, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                box.lock.lock(); let gone = box.reaped; box.lock.unlock()
                if !gone { killpg(pid, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        watchdog.cancel()
        box.lock.lock(); box.reaped = true; let killed = box.killed; box.lock.unlock()
        _ = eof.wait(timeout: .now() + 2)
        out.fileHandleForReading.readabilityHandler = nil
        if killed { return nil }
        box.lock.lock(); let data = box.data; box.lock.unlock()
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        return (code, data)
    }
}

// MARK: - Exact per-process memory and CPU (same API as Activity Monitor)

enum ProcStats {
    private static let tickNS: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()

    /// (physical footprint MB, CPU seconds) for one of this user's processes.
    static func sample(_ pid: Int) -> (memMB: Double, cpuS: Double)? {
        var info = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(Int32(pid), RUSAGE_INFO_V2, $0) }
        }
        guard rc == 0 else { return nil }
        return (Double(info.ri_phys_footprint) / 1_048_576,
                Double(info.ri_user_time + info.ri_system_time) * tickNS / 1e9)
    }
}


/// Where the engine lives. A release build carries it inside the app (Resources/core + the
/// bundled Python in Resources/python), so it needs nothing installed. A development build
/// (`build.sh --dev`) points `MacCareRoot` at the repository instead.
enum Paths {
    static let root: String = {
        if let r = Bundle.main.object(forInfoDictionaryKey: "MacCareRoot") as? String { return r }
        if let res = Bundle.main.resourcePath, FileManager.default.fileExists(atPath: res + "/core/bin/snapshot.py") { return res + "/core" }
        // development fallback: the repository, only when it is there
        let dev = NSString(string: "~/Dev/mac-care").expandingTildeInPath
        if FileManager.default.fileExists(atPath: dev + "/bin/snapshot.py") { return dev }
        return (Bundle.main.resourcePath ?? dev) + "/core"
    }()

    /// PATH for every child process: Apple Silicon and Intel Homebrew, npm/pipx installs in
    /// ~/.local/bin, Docker Desktop's CLI, then the system.
    static let childPATH: String = {
        let home = NSHomeDirectory()
        return "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:\(home)/.docker/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    }()

    static let python: String = {
        #if arch(x86_64)
        let dir = "python-x86_64"     // Intel Macs get their own bundled build
        #else
        let dir = "python"
        #endif
        for c in [root + "/../\(dir)/bin/python3", root + "/vendor/\(dir)/bin/python3", "/usr/bin/python3"]
        where FileManager.default.isExecutableFile(atPath: c) { return (c as NSString).standardizingPath }
        return "/usr/bin/python3"
    }()
}
