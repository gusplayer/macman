import AppKit
import SwiftUI
import UserNotifications

// Alerts. The watchman (bin/monitor.sh) appends every alert to alerts.jsonl; the app keeps the
// file as its history (the alert center) and publishes new rows as native notifications: one per
// topic (a newer one replaces the older), quiet unless it is critical, and a tap opens its detail.

@MainActor
final class Router: ObservableObject {
    static let shared = Router()
    @Published var section: Section? = .home
    @Published var showChat: Bool = UserDefaults.standard.bool(forKey: "showChat") {
        didSet { UserDefaults.standard.set(showChat, forKey: "showChat") }
    }
    @Published var pendingStop: (pid: Int, name: String, start: String?)?
    @Published var openRequest = 0 { didSet { MainWindow.raise() } }     // bump to open/raise the main window
    @Published var pendingQuestion: String?     // asked in the chat as soon as it shows
    @Published var showCloseIdle = false
    @Published var adoptVoice = false           // the chat takes over what was asked with the voice
    @Published var triggerClean = false
    @Published var showReport = false
    @Published var exploreTab = ExploreTab.projects     // what "Proyectos y datos" shows
    @Published var showAlerts = false
    @Published var pendingQuit = false          // confirm closing the app that uses most memory
    @Published var focusedAlert: Double?        // ts of the alert to show expanded in the alert center
    @Published var settingsTab = SettingsTab.general

    func openSettings(_ tab: SettingsTab? = nil) {
        if let tab { settingsTab = tab }
        open(.settings)
    }

    func open(_ s: Section) {
        section = s
        openRequest += 1
        NSApp.activate(ignoringOtherApps: true)
    }

    func continueVoice() {
        adoptVoice = true
        showChat = true
        openRequest += 1
    }

    func openAlerts(focus: Double? = nil) {
        focusedAlert = focus
        showAlerts = true
        openRequest += 1
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum AlertCategory: String, CaseIterable {
    case memory = "MEMORY", disk = "DISK", limit = "LIMIT", cpu = "CPU", crash = "CRASH", care = "CARE", general = "GENERAL"

    static func from(kind: String) -> AlertCategory {
        if kind.hasPrefix("mem-") || kind == "swap" || kind.hasPrefix("guard") { return .memory }
        if kind.hasPrefix("disk") || kind == "reserve" { return .disk }
        if kind.hasPrefix("limit-") { return .limit }
        if kind.hasPrefix("cpu-") { return .cpu }
        if kind == "crash" { return .crash }
        if kind == "care" { return .care }
        return .general
    }

    var actions: [UNNotificationAction] {
        let details = UNNotificationAction(identifier: "details", title: L("Ver detalles"), options: [.foreground])
        let ask = UNNotificationAction(identifier: "ask", title: L("Preguntar por qué"), options: [.foreground])
        switch self {
        case .memory:
            return [details, UNNotificationAction(identifier: "quit-top", title: L("Cerrar la app que más usa…"), options: [.foreground]),
                    UNNotificationAction(identifier: "close-idle", title: L("Cerrar sesiones dormidas"), options: [.foreground])]
        case .disk:
            return [details, UNNotificationAction(identifier: "free-space", title: L("Liberar espacio"), options: [.foreground])]
        case .limit:
            return [UNNotificationAction(identifier: "open", title: L("Ver cuentas"), options: [.foreground]), ask]
        case .cpu:
            return [details, UNNotificationAction(identifier: "stop", title: L("Detener…"), options: [.foreground])]
        case .crash:
            return [details, ask]
        case .care:
            return [UNNotificationAction(identifier: "report", title: L("Ver informe"), options: [.foreground])]
        case .general:
            return [details]
        }
    }

    var section: Section {
        switch self {
        case .memory: return .performance
        case .disk: return .space
        case .limit: return .accounts
        case .cpu: return .performance
        case .crash, .care, .general: return .home
        }
    }

    var icon: String {
        switch self {
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .limit: return "person.crop.circle.badge.clock"
        case .cpu: return "cpu"
        case .crash: return "bolt.trianglebadge.exclamationmark"
        case .care: return "sparkles"
        case .general: return "bell"
        }
    }
}

/// One row of alerts.jsonl.
struct AlertItem: Identifiable, Hashable {
    let ts: Double
    let kind: String
    let level: String      // info | warn | critical
    let title: String
    let message: String
    private let given: String?
    let quiet: Bool        // muted or in quiet hours: the problem is real, only the banner is skipped
    let pid: Int?          // cpu alerts; none for macOS's own processes, which cannot be stopped
    let start: String?     // cpu alerts: when that process started (its pid may be reused later)
    var id: Double { ts }
    var category: AlertCategory { AlertCategory.from(kind: kind) }
    /// Alerts about the same thing share a topic: mem, disk, cpu-<pid>, limit-<account>…
    var topic: String {
        // what Macman did about a problem must not replace the problem itself
        if let given { return given }         // newer rows say it themselves
        if kind == "disk-reserve" { return "reserve" }
        if kind.hasPrefix("mem-guard") || kind.hasPrefix("guard") { return "guard" }
        return kind.hasPrefix("mem-") || kind.hasPrefix("disk-") ? String(kind.prefix { $0 != "-" }) : kind
    }
    var isResolved: Bool { kind.hasSuffix("-ok") }
    var uiLevel: Level { isResolved ? .ok : (level == "critical" ? .danger : (level == "warn" ? .busy : .ok)) }

    init?(_ obj: [String: Any]) {
        guard let ts = obj["ts"] as? Double else { return nil }
        self.ts = ts
        kind = obj["kind"] as? String ?? "info"
        title = obj["title"] as? String ?? "Macman"
        message = obj["message"] as? String ?? ""
        start = obj["start"] as? String
        given = obj["topic"] as? String
        // rows from older versions only have it inside the kind
        pid = obj["pid"] as? Int ?? (given == nil && kind.hasPrefix("cpu-") ? Int(kind.dropFirst(4)) : nil)
        quiet = obj["quiet"] as? Bool ?? false
        // rows written before levels existed
        level = obj["level"] as? String
            ?? (kind == "mem-critical" || kind == "crash" ? "critical" : (kind == "care" ? "info" : "warn"))
    }
}

@MainActor
final class AlertCenter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = AlertCenter()
    @Published private(set) var history: [AlertItem] = []   // newest first
    private var timer: Timer?
    private var offset: UInt64 = 0
    private var root = ""
    /// macOS is not letting Macman show notifications: nobody would see a critical alert.
    @Published private(set) var denied = false
    static let stateDir = NSHomeDirectory() + "/Library/Application Support/mac-care"
    private let queue = AlertCenter.stateDir + "/alerts.jsonl"

    /// The latest alert of each topic that is still open (not followed by its "back to normal"),
    /// from the last 24 h, most severe first.
    var active: [AlertItem] {
        var seen = Set<String>(), out: [AlertItem] = []
        let since = Date().timeIntervalSince1970 - 86400
        for a in history where a.ts >= since && !seen.contains(a.topic) {
            seen.insert(a.topic)
            // a process that ended has no alert of its own to close it
            if a.category == .cpu, let pid = Int32(a.kind.dropFirst("cpu-".count)), kill(pid, 0) != 0 { continue }
            // nor does a limit whose window started over
            if a.category == .limit, Limits.isOver(a.kind, since: a.ts, Store.shared.full?.agents.limits, warn: Int(Prefs.setting("LIMIT_WARN_PCT") ?? "") ?? LimitResets.full) { continue }
            if !a.isResolved && a.level != "info" { out.append(a) }
        }
        return out.sorted { $0.uiLevel > $1.uiLevel }
    }

    func start(root: String) {
        self.root = root
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Set(AlertCategory.allCases.map {
            UNNotificationCategory(identifier: $0.rawValue, actions: $0.actions, intentIdentifiers: [])
        }))
        // permission is requested in the onboarding (with an example), not abruptly at launch
        loadHistory()
        checkPermission()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AlertCenter.shared.checkPermission() }
        }
        watch()
        // in case the file did not exist yet, or was replaced without telling
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.drain(); self?.watch() }
        }
        timer?.tolerance = 5
    }

    private var watcher: DispatchSourceFileSystemObject?

    /// macOS says when the watchman writes an alert: sooner than looking every few seconds, and free
    /// the rest of the time.
    private func watch() {
        guard watcher == nil else { return }
        let fd = open(queue, O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write, .delete, .rename], queue: .main)
        w.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let w = self.watcher else { return }
                if !w.data.isDisjoint(with: [.delete, .rename]) {      // trimmed: another file has its name now
                    w.cancel(); self.watcher = nil
                    self.watch()
                }
                self.drain()
            }
        }
        w.setCancelHandler { close(fd) }
        w.resume()
        watcher = w
    }

    private func checkPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let d = s.authorizationStatus == .denied
            Task { @MainActor in if AlertCenter.shared.denied != d { AlertCenter.shared.denied = d } }
        }
    }

    /// The last rows already in the file are history; only rows that arrive from now on are posted.
    private func loadHistory() {
        guard let data = FileManager.default.contents(atPath: queue) else { return }
        offset = UInt64(data.count)
        history = parse(data).suffix(300).reversed()
    }

    private func parse(_ data: Data) -> [AlertItem] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]).flatMap(AlertItem.init)
        }
    }

    private func drain() {
        guard let h = FileHandle(forReadingAtPath: queue) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < offset {                         // trimmed by watch.sh: reload, post nothing
            try? h.close()
            loadHistory()
            return
        }
        guard size > offset else { return }
        try? h.seek(toOffset: offset)
        let data = h.readDataToEndOfFile()
        offset = size
        let items = parse(data)
        history = Array((items.reversed() + history).prefix(300))
        items.forEach(post)
        if items.contains(where: { $0.kind == "care" }) { NotificationCenter.default.post(name: .smartCareFinished, object: nil) }
    }

    private func post(_ a: AlertItem) {
        let c = UNMutableNotificationContent()
        c.title = a.title
        c.body = a.message
        // "Detener…" only where there is something Macman may stop
        c.categoryIdentifier = (a.category == .cpu && a.pid == nil ? .general : a.category).rawValue
        c.threadIdentifier = a.topic
        // the island shows ordinary warnings by itself: one place, not two. Critical ones use both,
        // and when notifications are off the island is the only voice left.
        let hushed = a.level == "warn" && IslandController.shared.hushed
        let island = !a.quiet && !a.isResolved && (a.level == "warn" || (a.level == "critical" && denied)) && IslandController.shared.showsAlerts
        if island { IslandController.shared.alert(a) }
        // no notifications and no island: the plain banner the watchman uses when the app is closed
        if denied && !island && !hushed && !a.quiet && !a.isResolved && a.level != "info" { plainBanner(a.title, a.message) }
        switch a.quiet || island || hushed ? "info" : a.level {
        case "critical":
            c.sound = .defaultCritical
            c.interruptionLevel = .timeSensitive
        case "warn":
            c.interruptionLevel = .active          // a banner, no sound
        default:
            c.interruptionLevel = .passive         // straight to the Notification Center, no banner
        }
        var info: [String: Any] = ["kind": a.kind, "title": a.title, "message": a.message, "ts": a.ts]
        if let pid = a.pid { info["pid"] = pid }
        if let s = a.start { info["start"] = s }
        c.userInfo = info
        // same identifier per topic: the new one replaces the old instead of piling up
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "mac-care." + a.topic, content: c, trigger: nil))
    }

    /// Something newer says its problem is gone.
    func isOver(_ a: AlertItem) -> Bool { history.first { $0.topic == a.topic }?.isResolved == true }

    /// An event of the island that nobody could see there (an app in full screen, the display asleep).
    /// `quietly`: only in the Notification Center.
    func tell(_ p: IslandPeek, quietly: Bool = false) {
        let id = "mac-care." + (p.note ?? "island-" + (p.sessions.first?.session.sessionId ?? p.title))
        missed[id] = p
        if missed.count > 20, let old = missed.min(by: { $0.value.at < $1.value.at })?.key { missed[old] = nil }
        if denied { return quietly ? () : plainBanner(p.title, p.detail) }
        let c = UNMutableNotificationContent()
        if quietly { c.interruptionLevel = .passive }
        c.title = p.title
        c.body = p.detail
        c.categoryIdentifier = AlertCategory.general.rawValue
        c.userInfo = ["kind": "island", "title": p.title, "message": p.detail, "island": id]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
    private var missed: [String: IslandPeek] = [:]

    /// `osascript` shows it under its own permission. The texts travel as arguments, never inside the script.
    private func plainBanner(_ title: String, _ text: String) {
        DispatchQueue.global(qos: .utility).async {
            _ = Subprocess.run(["/usr/bin/osascript", "-e", "on run a", "-e",
                                "display notification (item 2 of a) with title \"Macman\" subtitle (item 1 of a)", "-e", "end run", title, text], timeout: 10)
        }
    }

    /// "Silenciar 24 h": the watchman keeps the topic's non-critical alerts in the history only.
    func mute(_ a: AlertItem, hours: Int = 24) {
        let topic = String(a.kind.prefix { $0 != "-" })
        let until = Int(Date().timeIntervalSince1970) + hours * 3600
        try? "\(until)\n".write(toFile: AlertCenter.stateDir + "/mute-" + topic, atomically: true, encoding: .utf8)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["mac-care." + a.topic])
    }

    func isMuted(_ a: AlertItem) -> Bool {
        let topic = String(a.kind.prefix { $0 != "-" })
        guard let s = try? String(contentsOfFile: AlertCenter.stateDir + "/mute-" + topic, encoding: .utf8),
              let until = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return until > Date().timeIntervalSince1970
    }

    func unmute(_ a: AlertItem) {
        try? FileManager.default.removeItem(atPath: AlertCenter.stateDir + "/mute-" + String(a.kind.prefix { $0 != "-" }))
        objectWillChange.send()
    }

    // Show banners even while the app is frontmost.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let kind = info["kind"] as? String ?? ""
        let title = info["title"] as? String ?? ""
        let message = info["message"] as? String ?? ""
        let pid = info["pid"] as? Int
        let ts = info["ts"] as? Double
        let start = info["start"] as? String
        let island = info["island"] as? String
        Task { @MainActor in
            if let island, action == UNNotificationDefaultActionIdentifier, let p = AlertCenter.shared.missed.removeValue(forKey: island) { p.run(); return completionHandler() }
            AlertCenter.shared.handle(action: action, kind: kind, title: title, message: message, pid: pid, start: start, ts: ts)
            completionHandler()
        }
    }

    func handle(action: String, kind: String, title: String, message: String, pid: Int?, start: String? = nil, ts: Double? = nil) {
        let router = Router.shared
        let cat = AlertCategory.from(kind: kind)
        switch action {
        case "close-idle":
            router.open(.agents)
            router.showCloseIdle = true
        case "quit-top":   // never from the banner itself: the app names the app and asks
            router.open(.performance)
            router.pendingQuit = true
        case "report":
            router.open(.home)
            router.showReport = true
        case "free-space":
            router.open(.space)
            router.triggerClean = true
        case "ask":
            router.pendingQuestion = L("Recibí este aviso de Macman: «\(title). \(message)». ¿Por qué pasa y qué me recomiendas hacer?")
            router.openRequest += 1
            router.showChat = true
        case "stop":   // never kill from the banner: open the app and confirm with the process name
            if let pid {
                router.open(.performance)
                let name = message.components(separatedBy: " lleva").first ?? ""
                router.pendingStop = (pid, name.isEmpty ? L("proceso \(pid)") : name, start)
            }
        case "open":
            router.open(cat.section)
        default:   // "details", or a tap on the notification itself
            router.openAlerts(focus: ts)
        }
    }
}

extension Notification.Name { static let smartCareFinished = Notification.Name("mac-care.smart-care-finished") }

// MARK: - Alert center

/// Every alert the watchman sent: what is going on now, and the history, each with its actions.
struct AlertsSheet: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var center = AlertCenter.shared
    @ObservedObject private var router = Router.shared
    @Environment(\.dismiss) private var dismiss
    @State private var expanded: Double?
    @State private var showInfo = false

    private var shown: [AlertItem] {
        center.history.filter { showInfo || $0.level != "info" || $0.ts == expanded }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    let active = center.active
                    Text("Ahora").font(DS.Typo.section).foregroundStyle(.secondary)
                    if active.isEmpty {
                        Label("Todo en orden: no hay avisos abiertos.", systemImage: "checkmark.circle")
                            .foregroundStyle(.green).font(.callout)
                    } else {
                        ForEach(active) { a in row(a, current: true) }
                    }
                    Text("Historial").font(DS.Typo.section).foregroundStyle(.secondary).padding(.top, DS.Space.s)
                    if shown.isEmpty {
                        Text("Todavía no hay avisos.").font(.callout).foregroundStyle(.secondary)
                    }
                    LazyVStack(alignment: .leading, spacing: DS.Space.xs) {
                        ForEach(shown) { a in row(a, current: false).id(a.ts) }
                    }
                }
                .padding(.horizontal, DS.Space.xl).padding(.vertical, DS.Space.s)
            }
            .floatingBar(.top) {
                HStack {
                    Text("Avisos").font(.title2.weight(.semibold))
                    Spacer()
                    Toggle("Incluir menores", isOn: $showInfo).toggleStyle(.switch).controlSize(.small)
                    Button("Listo") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                .padding(DS.Space.xl)
            }
            .onAppear {
                expanded = router.focusedAlert
                if let f = router.focusedAlert { DispatchQueue.main.async { proxy.scrollTo(f, anchor: .center) } }
                router.focusedAlert = nil
            }
        }
        .buttonBorderShape(.capsule)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 440, idealHeight: 620)
    }

    @ViewBuilder private func row(_ a: AlertItem, current: Bool) -> some View {
        let open = expanded == a.ts || current
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Button {
                if !current { withAnimation(.snappy) { expanded = expanded == a.ts ? nil : a.ts } }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                    Image(systemName: a.isResolved ? "checkmark.circle" : a.category.icon)
                        .foregroundStyle(a.uiLevel.color)
                        .frame(width: 18)
                        .accessibilityLabel(a.isResolved ? L("resuelto") : [L("aviso menor"), L("aviso"), L("crítico")][a.uiLevel.rawValue])
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title).font(.callout.weight(current ? .semibold : .medium))
                        if !open {
                            Text(a.message).font(DS.Typo.meta).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    Text(relative(a.ts)).font(DS.Typo.meta).foregroundStyle(.secondary).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(a.message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.leading, 18 + DS.Space.m)
                if !a.isResolved { actions(a).padding(.leading, 18 + DS.Space.m) }
            }
        }
        .padding(current ? DS.Space.m : DS.Space.s)
        .background(current ? AnyShapeStyle(a.uiLevel.color.opacity(0.08)) : AnyShapeStyle(open ? Color.primary.opacity(0.04) : .clear),
                    in: .rect(cornerRadius: DS.Radius.row))
    }

    @ViewBuilder private func actions(_ a: AlertItem) -> some View {
        HStack(spacing: DS.Space.s) {
            switch a.category {
            case .memory:
                Button("Ver qué consume") { dismiss(); router.open(.performance) }
                if let top = topQuittableApp(store.apps) {
                    Button("Cerrar \(friendlyApp(top.app))…") { dismiss(); router.pendingQuit = true }
                }
                Button("Cerrar sesiones dormidas") { dismiss(); router.showCloseIdle = true }
            case .disk:
                Button("Liberar espacio") { dismiss(); router.open(.space); router.triggerClean = true }
                EmptyQuarantineButton()
            case .cpu:
                Button("Ver procesos") { dismiss(); router.open(.performance) }
            case .limit:
                Button("Ver cuentas") { dismiss(); router.open(.accounts) }
            case .care:
                Button("Ver informe") { dismiss(); router.showReport = true }
            case .crash, .general:
                EmptyView()
            }
            Button("Preguntar por qué") {
                dismiss()
                router.pendingQuestion = L("Recibí este aviso de Macman: «\(a.title). \(a.message)». ¿Por qué pasa y qué me recomiendas hacer?")
                router.showChat = true
            }
            Spacer()
            if a.level != "critical" {
                if center.isMuted(a) {
                    Button("Volver a avisar") { center.unmute(a) }.buttonStyle(.link)
                } else {
                    Button("Silenciar 24 h") { center.mute(a); center.objectWillChange.send() }.buttonStyle(.link)
                }
            }
        }
        .controlSize(.small)
    }
}

/// The last few alerts on the home screen, with a way into the alert center.
struct RecentAlertsCard: View {
    @ObservedObject private var center = AlertCenter.shared
    @ObservedObject private var router = Router.shared

    var body: some View {
        let recent = Array(center.history.filter { $0.level != "info" || $0.isResolved }.prefix(3))
        if !recent.isEmpty {
            Card {
                HStack {
                    Text("Avisos").font(.headline)
                    Spacer()
                    Button("Ver todos") { router.openAlerts() }.buttonStyle(.link)
                }
                ForEach(recent) { a in
                    Button { router.openAlerts(focus: a.ts) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                            Image(systemName: a.isResolved ? "checkmark.circle" : a.category.icon)
                                .foregroundStyle(a.uiLevel.color).frame(width: 16)
                            Text(a.title).font(.callout).lineLimit(1)
                            Spacer(minLength: DS.Space.s)
                            Text(relative(a.ts)).font(DS.Typo.meta).foregroundStyle(.secondary).fixedSize()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Close sleeping sessions (from the memory notification or the sessions screen)

struct CloseIdleSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int> = []
    @State private var result: String?
    @State private var working = false

    var candidates: [Session] {
        (store.full?.agents.sessions ?? []).filter(\.isCloseable)
            .sorted { $0.totalMemMB > $1.totalMemMB }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Cerrar sesiones dormidas").font(.title2.weight(.semibold))
            Text("Estas sesiones de Claude llevan más de 3 horas sin actividad. Cerrarlas libera su memoria; la conversación queda guardada y se puede retomar después con `claude --resume`.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if candidates.isEmpty {
                Label("No hay sesiones dormidas ahora mismo.", systemImage: "checkmark.circle").foregroundStyle(.green)
            } else {
                VStack(spacing: 0) {
                    ForEach(candidates) { s in
                        let id = store.identity(s.account)
                        Toggle(isOn: Binding(get: { selected.contains(s.pid) },
                                             set: { if $0 { selected.insert(s.pid) } else { selected.remove(s.pid) } })) {
                            HStack(spacing: 10) {
                                AccountAvatar(id: id, size: 24)
                                VStack(alignment: .leading) {
                                    Text(s.project).font(.callout.weight(.medium))
                                    Text("\(id.name) · durmiendo hace \(fmtAge(s.idle_s))").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(fmtMem(s.totalMemMB)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.vertical, 6)
                    }
                }
                let mb = candidates.filter { selected.contains($0.pid) }.reduce(0) { $0 + $1.totalMemMB }
                Text("Liberarías unos \(fmtMem(mb)).").font(.callout.weight(.medium))
            }
            if let result { Text(result).font(.callout).foregroundStyle(.green) }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }
                Button(working ? "Cerrando…" : "Cerrar \(selected.count) sesiones") {
                    working = true
                    let pids = Array(selected)
                    let root = store.root
                    Task {
                        let data = await Task.detached { Store.run(root, ["close-idle"] + pids.map(String.init)) }.value
                        let closed = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["closed"] as? [Any])?.count ?? 0
                        result = Store.errorMessage(data).map { L("No se pudieron cerrar: \($0)") } ?? L("Se cerraron \(closed) sesiones.")
                        working = false
                        selected = []
                        store.refreshFull()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || working)
            }
        }
        .padding(24)
        .buttonBorderShape(.capsule)
        .frame(minWidth: 480, idealWidth: 560)
        .onAppear { selected = Set(candidates.map(\.pid)) }
    }
}
