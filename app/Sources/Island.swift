import AppKit
import Combine
import IOKit.pwr_mgt
import Observation
import SwiftUI

// The top island: a small panel around the notch (or a capsule at the top of a screen without
// one) with the numbers the user chose, the AI sessions that wait for them and a few tools.
// There is one per display (IslandSurface), all fed by the same IslandController.
// It never takes the keyboard focus, so dictation keeps typing in the app in front.

// MARK: - What it can show

enum IslandWidget: String, CaseIterable, Identifiable {
    case memory, cpu, disk, swap, network, battery, account, topApp, spend, uptime, active
    var id: String { rawValue }
    var title: String {
        switch self {
        case .memory: return L("Memoria RAM")
        case .cpu: return L("Procesador")
        case .disk: return L("Disco")
        case .swap: return "Swap"
        case .network: return L("Red")
        case .battery: return L("Batería")
        case .account: return L("Límite de tu cuenta de IA")
        case .topApp: return L("App que más usa")
        case .spend: return L("Gasto de IA, 5 h")
        case .uptime: return L("Tiempo encendido")
        case .active: return L("Tu tiempo hoy")
        }
    }
    static let defaults: [IslandWidget] = [.memory, .cpu, .disk, .account]
    static let maxCount = 4
}

/// What fits beside the notch: only what is live in this process.
enum IslandWing: String, CaseIterable, Identifiable {
    case sessions, memory, disk, cpu, battery, swap, network
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sessions: return L("Sesiones de IA")
        default: return IslandWidget(rawValue: rawValue)?.title ?? rawValue
        }
    }
    static let maxPerSide = 3
}

/// How a measure looks beside the notch.
enum IslandStyle: String, CaseIterable, Identifiable {
    case face, faceOnly, icon
    var id: String { rawValue }
    var title: String { self == .face ? L("Cara y número") : (self == .faceOnly ? L("Solo la cara") : L("Icono y número")) }
}

enum IslandTool: String, CaseIterable, Identifiable {
    case dictate, ask, pomodoro, awake, mic, scan, clean, closeIdle, power
    var id: String { rawValue }
    var title: String {
        switch self {
        case .scan: return L("Escanear")
        case .dictate: return L("Dictar")
        case .ask: return L("Preguntar")
        case .awake: return L("No dormir")
        case .pomodoro: return "Pomodoro"
        case .clean: return L("Liberar disco")
        case .closeIdle: return L("Dormidas")
        case .power: return L("Apagar…")
        case .mic: return L("Micrófono")
        }
    }
    var help: String {
        switch self {
        case .scan: return L("Buscar qué mejorar en este Mac. Solo mira")
        case .dictate: return L("Dictar en la app que está delante")
        case .ask: return L("Pregúntale o pídele algo a Macman con la voz")
        case .awake: return L("Que el Mac no se duerma durante un rato")
        case .pomodoro: return L("Trabajar por ratos, con descansos")
        case .clean: return L("Ver qué se puede borrar para liberar espacio")
        case .closeIdle: return L("Cerrar sesiones de IA dormidas")
        case .power: return L("Reposo, reiniciar o apagar el Mac")
        case .mic: return L("Silenciar el micrófono en una llamada")
        }
    }
    var icon: String {
        switch self {
        case .scan: return "stethoscope"
        case .dictate: return "mic.fill"
        case .ask: return "bubble.left.and.text.bubble.right"
        case .awake: return "cup.and.saucer.fill"
        case .pomodoro: return "timer"
        case .clean: return "internaldrive"
        case .closeIdle: return "moon.zzz"
        case .power: return "power"
        case .mic: return "mic.and.signal.meter.fill"
        }
    }
    /// The page it goes with: what is used while working, beside the sessions; the care of the Mac, on its own.
    var page: IslandPage { [.scan, .clean, .closeIdle, .power].contains(self) ? .mac : .main }
    static let maxCount = 9            // all of them: four or five on each page
    static let defaults: [IslandTool] = [.dictate, .ask, .pomodoro, .awake, .scan, .clean, .closeIdle, .power]
}

struct IslandPrefs: Equatable {
    var profile = IslandProfile.normal
    var enabled = false
    var always = true              // false: only when something happens
    var hover = true               // false: only a click opens it
    var simple = true              // closed, one thing at a time; false: the measures of each side, always
    var fullscreen = false
    var screen = "all"             // all | notch | main
    var left: [IslandWing] = [.sessions, .memory], right: [IslandWing] = [.cpu, .disk]
    var style = IslandStyle.face
    var faces = Mood.faces
    var widgets = IslandWidget.defaults
    var tools = IslandTool.defaults
    var media = true               // what is playing
    var eventWaiting = true, eventFinished = true, eventAlerts = true
    var eventText = true           // the notices quote what is asked and what was done

    static func load(_ d: UserDefaults = .standard) -> IslandPrefs {
        var p = IslandPrefs()
        func bool(_ k: String, _ v: Bool) -> Bool { d.object(forKey: k) == nil ? v : d.bool(forKey: k) }
        func list<T: RawRepresentable>(_ k: String, _ v: [T]) -> [T] where T.RawValue == String {
            d.string(forKey: k).map { $0.split(separator: ",").compactMap { T(rawValue: String($0)) } } ?? v
        }
        p.profile = d.string(forKey: "islandProfile").flatMap(IslandProfile.init) ?? p.profile
        p.enabled = bool("islandEnabled", p.enabled)
        p.always = bool("islandAlways", p.always)
        p.hover = bool("islandHover", p.hover)
        p.simple = bool("islandSimple", p.profile.preset.simple)
        p.fullscreen = bool("islandFullscreen", p.fullscreen)
        p.screen = d.string(forKey: "islandScreen") ?? p.screen
        p.left = Array(list("islandLeft", p.left).prefix(IslandWing.maxPerSide))
        p.right = Array(list("islandRight", p.right).prefix(IslandWing.maxPerSide))
        p.style = d.string(forKey: "islandStyle").flatMap(IslandStyle.init) ?? p.style
        if let f = d.string(forKey: "islandFaces")?.map(String.init), valid(faces: f) { p.faces = f }
        p.widgets = Array(list("islandWidgets", p.widgets).prefix(IslandWidget.maxCount))
        p.tools = list("islandTools", p.tools)
        p.media = bool("islandMedia", true)
        p.eventWaiting = bool("islandEventWaiting", true)
        p.eventFinished = bool("islandEventFinished", true)
        p.eventAlerts = bool("islandEventAlerts", true)
        p.eventText = bool("islandEventText", p.profile != .meeting)
        return p
    }

    func save(_ d: UserDefaults = .standard) {
        let old = IslandPrefs.load(d)
        if old.profile != profile { old.keep(d) }        // what is left behind, as it was
        keep(d)
        d.set(profile.rawValue, forKey: "islandProfile")
        d.set(enabled, forKey: "islandEnabled"); d.set(always, forKey: "islandAlways"); d.set(hover, forKey: "islandHover"); d.set(simple, forKey: "islandSimple")
        d.set(fullscreen, forKey: "islandFullscreen"); d.set(screen, forKey: "islandScreen")
        d.set(left.map(\.rawValue).joined(separator: ","), forKey: "islandLeft"); d.set(right.map(\.rawValue).joined(separator: ","), forKey: "islandRight")
        d.set(style.rawValue, forKey: "islandStyle"); d.set(faces.joined(), forKey: "islandFaces")
        d.set(widgets.map(\.rawValue).joined(separator: ","), forKey: "islandWidgets")
        d.set(tools.map(\.rawValue).joined(separator: ","), forKey: "islandTools")
        d.set(media, forKey: "islandMedia")
        d.set(eventWaiting, forKey: "islandEventWaiting"); d.set(eventFinished, forKey: "islandEventFinished"); d.set(eventAlerts, forKey: "islandEventAlerts")
        d.set(eventText, forKey: "islandEventText")
    }
}

// MARK: - State

enum IslandMode: Equatable { case hidden, compact, peek, expanded, dictation, reply }
/// The first four are the tabs at the top; the rest open from one of them and go back to it.
enum IslandPage: Hashable {
    case main, mac, time, music, power, awake, pomodoro, memory, cpu, disk, profiles, sessions, scan, meanwhile, ask, limits, talk

    var isTab: Bool { [.main, .mac, .time, .music].contains(self) }
    /// Where it goes back to; nil: to the tab it was opened from.
    var home: IslandPage? {
        switch self {
        case .main, .mac, .time, .music: return self
        case .memory, .cpu, .disk, .scan, .limits, .power: return .mac
        case .profiles: return nil
        default: return .main
        }
    }
    var tabTitle: String { [.mac: L("Tu Mac"), .time: L("Tu tiempo"), .music: L("Lo que suena")][self] ?? L("Sesiones de IA") }
    var tabIcon: String { [.mac: "laptopcomputer", .time: "clock", .music: "music.note"][self] ?? "bubble.left.and.bubble.right.fill" }
}

extension IslandWidget {
    /// Where pressing its card leads: a page of the island, or a section of the app.
    var page: IslandPage? {
        switch self {
        case .memory, .topApp, .swap: return .memory
        case .cpu: return .cpu
        case .disk: return .disk
        case .active: return .time
        case .account: return .limits
        default: return nil
        }
    }
    var section: Section? { self == .spend ? .agents : nil }
}

/// What the top of the open island says and what solves it: what cannot wait, then the sessions that wait
/// for the user, then what comes and goes, and last the disk, which can be low for weeks.
struct IslandSummary: Equatable {
    let level: Level, text: String, page: IslandPage?
    var waits = false             // it is about the sessions that wait

    init(mem: Level, disk: Level, cpuBusy: Bool, waiting: Int = 0, busy: Int = 0) {
        if disk == .danger {
            (level, text, page) = (disk, L("Casi no queda disco"), .disk)
        } else if mem == .danger {
            (level, text, page) = (mem, L("Memoria al límite"), .memory)
        } else if waiting > 0 {
            (level, text, page, waits) = (.ok, waiting == 1 ? L("1 sesión te espera") : L("\(waiting) sesiones te esperan"), nil, true)
        } else if mem > .ok {
            (level, text, page) = (mem, L("Memoria exigida"), .memory)
        } else if cpuBusy {
            (level, text, page) = (.busy, L("Procesador al máximo"), .cpu)
        } else if disk > .ok {
            (level, text, page) = (disk, L("Queda poco disco"), .disk)
        } else { (level, text, page) = (.ok, busy > 0 ? L("Todo bien · \(busy) trabajando") : L("Todo bien"), nil) }
    }
}

/// One event, for a few seconds.
struct IslandPeek: Identifiable {
    /// In this order when several are due.
    enum Kind: Int { case waits, mac, finished }
    let id = UUID()
    var at = Date()
    let icon: String
    let color: Color
    let title: String
    let detail: String
    let button: String
    var kind = Kind.mac
    var sessions: [(session: LiveSession, seconds: Int)] = []
    var seconds = 6.0                    // how long it stays
    var note: String?                    // the notification it stands for, if it has one of its own
    var urgent = false                   // before any other
    var insists = false                  // shown even when the island is asked for quiet (IslandHush.swift)
    var acts = false                     // its button changes something, so only the button does it; else the whole notice leads there
    var inside: [IslandPeek] = []        // the ones it sums up
    var text: PeekText?                  // what it quotes, only on the island
    var ask: AskItem?                    // it can be answered right here: a card instead of the two lines
    var veiled = false                   // the card stays closed: somebody else may be looking at the screen
    /// Asked when its turn comes: what no longer matters is not shown.
    var stillTrue: @MainActor () -> Bool = { true }
    let run: @MainActor () -> Void
}

/// What every island shows, whatever its display.
@MainActor @Observable
final class IslandModel {
    var page = IslandPage.main
    var tab = IslandPage.main           // the one that is open, or the one a page goes back to
    var forward = true                  // the way the pages turned last
    var peek: IslandPeek?
    var unfolded = false           // the notice shows all of it; else, one line (IslandNotice.swift)
    var prefs = IslandPrefs()
    var sessions: [LiveSession] = []
    var notes: [String: SessionNote] = [:]      // the end of their transcripts
    var dictation: DictationState?
    var awakeUntil: Date?
    var pomodoro: Pomodoro?
    var armed: PowerAction?             // pressed once, waiting for the second click
    var powerError: String?
    var armedQuit: String?              // the app whose "Cerrar" was pressed once
    var closing: Set<String> = []       // asked to quit, still there
    var stillOpen: Set<String> = []     // asked to quit and it did not: it may be asking something
    var lost: String?                   // the session whose window was not found
    var appOrder: [String] = []         // the apps as they were when the pointer came in
    var hosts: Set<String> = []         // apps (their path) where AI sessions live: closing them would end the sessions
    var dictationNote: String?          // why the last dictation was not typed
    var recordingSince: Date?
    var reply: IslandReply?             // the answer to a spoken order
    var media: MediaTrack?              // what is playing, or was a moment ago
    var call: IslandCall?               // an app has the microphone open
    var micOffered = false              // its button is there
    var meanwhile: [IslandPeek] = []    // what was held, for its page
    var keyboard = false                // opened with its shortcut: the numbers press the buttons
    var selected: String?               // the session that Return goes to
    var talkOf: LiveSession?            // whose conversation is being read
    var talk: SessionTalk?
    var talkMissing = false             // there was nothing to read

    /// What there is to see, in the order of the swipes. The music comes last: it comes and goes without moving the others.
    var tabs: [IslandPage] { [.main, .mac, .time] + (media != nil || tab == .music ? [.music] : []) }

    /// Those of a tab.
    func tools(on tab: IslandPage) -> [IslandTool] { tools.filter { $0.page == tab } }

    /// The buttons: with a pomodoro going there is always one to stop it, whatever the profile.
    var tools: [IslandTool] {
        let l = pomodoro == nil || prefs.tools.contains(.pomodoro) ? prefs.tools : prefs.tools + [.pomodoro]
        return micOffered ? (l.contains(.mic) ? l : l + [.mic]) : l.filter { $0 != .mic }       // only in a call
    }

    /// Waiting for the user first (longest wait first), then the ones at work.
    var rows: [LiveSession] {
        guard !order.isEmpty else { return liveRows }
        // a new one goes at the end, if there is room
        return Array(ordered.filter { shown.contains($0.sessionId) || !order.contains($0.sessionId) }.prefix(max(shown.count, min(Self.maxRows, sessions.count))))
    }
    /// With few sessions, all of them. With many, the ones left alone for an hour go together in one line.
    private var liveRows: [LiveSession] {
        let l = live
        return Array((l.count <= Self.maxRows ? l : l.filter { !isAsleep($0) }).prefix(Self.maxRows))
    }
    func isAsleep(_ s: LiveSession, now: Date = Date()) -> Bool {
        !s.isWaiting && !s.isBusy && done[s.sessionId] == nil && s.since.map { now.timeIntervalSince($0) > 3600 } ?? false
    }

    /// While the pointer is on the open island nothing changes places: the button about to be pressed
    /// would be another session's.
    private(set) var order: [String] = []
    private(set) var shown: [String] = []
    func freeze() {
        let o = live.map(\.sessionId), s = liveRows.map(\.sessionId)
        if o != order { order = o }
        if s != shown { shown = s }
    }
    func thaw() { if !order.isEmpty { (order, shown) = ([], []) } }

    var ordered: [LiveSession] {
        guard !order.isEmpty else { return live }
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return live.enumerated().sorted { (place[$0.element.sessionId] ?? 1000 + $0.offset) < (place[$1.element.sessionId] ?? 1000 + $1.offset) }.map(\.element)
    }
    private var live: [LiveSession] {
        let waiting = sessions.filter(\.isWaiting).sorted { ($0.statusUpdatedAt ?? 0) < ($1.statusUpdatedAt ?? 0) }
        let busy = sessions.filter(\.isBusy).sorted { ($0.statusUpdatedAt ?? 0) > ($1.statusUpdatedAt ?? 0) }
        // then the ones that just finished, and the quiet ones, latest first
        let quiet = sessions.filter { !$0.isWaiting && !$0.isBusy }.sorted {
            (done[$0.sessionId] != nil ? 1 : 0, $0.statusUpdatedAt ?? 0) > (done[$1.sessionId] != nil ? 1 : 0, $1.statusUpdatedAt ?? 0)
        }
        return waiting + busy + quiet
    }
    static let maxRows = 4
    /// Open sessions that do not fit in `rows`.
    var more: Int { max(0, sessions.count - rows.count) }
    var moreText: String {
        let ids = Set(rows.map(\.sessionId)), rest = sessions.filter { !ids.contains($0.sessionId) }, asleep = rest.filter { isAsleep($0) }.count
        let sleeping = asleep == 1 ? L("1 dormida") : L("\(asleep) dormidas")
        if asleep == rest.count { return sleeping }
        return (rest.count == 1 ? L("1 sesión más") : L("\(rest.count) sesiones más")) + (asleep > 0 ? ", \(sleeping)" : "")
    }

    /// Beside the name: the folder, or what tells apart two sessions that would read the same.
    func hint(_ s: LiveSession, now: Date = Date()) -> String? {
        if s.title != nil { return s.project }
        let same = sessions.filter { $0.label == s.label && $0.sessionId != s.sessionId }
        guard !same.isEmpty else { return nil }
        if !same.contains(where: { $0.account == s.account && $0.provider == s.provider }) { return s.provider == .codex ? "Codex" : s.account.capitalized }
        return s.startedAt.map { L("abierta hace ") + fmtSpan(max(0, Int(now.timeIntervalSince1970 - $0 / 1000))) }
    }

    /// Sessions that finished a long task and the user has not gone back to: id and when. There is no way
    /// to know which tab the user is reading, so besides "Ir" and writing to it, the mark ends by itself.
    var done: [String: Date] = [:]
    static let doneFor: TimeInterval = 30 * 60

    func forgetDone(now: Date = Date()) {
        let idle = Set(sessions.filter { !$0.isWaiting && !$0.isBusy }.map(\.sessionId))
        let left = done.filter { idle.contains($0.key) && now.timeIntervalSince($0.value) < Self.doneFor }
        if left != done { done = left }
    }

    enum Count { case waiting, busy, done, open }
    /// The number beside the notch: how many wait for the user; if none, how many work; then, how many just
    /// finished; and with nothing going on, how many are open.
    var count: (n: Int, kind: Count) {
        let waiting = sessions.filter(\.isWaiting).count, busy = sessions.filter(\.isBusy).count
        if waiting > 0 { return (waiting, .waiting) }
        if busy > 0 { return (busy, .busy) }
        return done.isEmpty ? (sessions.count, .open) : (done.count, .done)
    }

    /// Whose logos go beside the notch: those of the sessions counted, else Claude's.
    var shownProviders: Set<AIProvider> {
        let kind = count.kind
        let shown = Set(sessions.filter { s in
            switch kind {
            case .waiting: return s.isWaiting
            case .busy: return s.isBusy
            case .done: return done[s.sessionId] != nil
            case .open: return true
            }
        }.map(\.provider))
        return shown.isEmpty ? [.claude] : shown
    }
}

enum IslandMetrics {
    static let ear: CGFloat = 6, edge: CGFloat = 10, between: CGFloat = 10
    static let width: CGFloat = 560, pageRows = 5, allRows = 10, scanRows = 7
    static let widget: CGFloat = 68, row: CGFloat = 30, tools: CGFloat = 50, gap: CGFloat = 10, bottom: CGFloat = 14

    @MainActor static func size(_ mode: IslandMode, _ m: IslandModel, notch: CGSize, bar: CGFloat) -> CGSize {
        let resting = closedWidth(m, notch: notch.width) + 2 * ear, top = Self.bar(mode, m, notch: notch, bar: bar)
        switch mode {
        case .hidden: return .zero
        case .compact: return CGSize(width: resting, height: bar)
        case .peek:
            if !m.unfolded, let p = m.peek { return CGSize(width: max(PeekLine.width(p), resting), height: top + PeekLine.height) }
            if let a = m.peek?.ask, m.peek?.veiled == false { return CGSize(width: max(width, resting), height: top + AskCard.height(a)) }
            let w = max(m.peek?.text == nil ? 400 : PeekText.width, resting)
            return CGSize(width: w, height: top + (m.peek?.text?.height(width: w) ?? 58))
        case .dictation: return CGSize(width: max(480, resting), height: bar + 66)
        case .reply:
            let w = max(480, resting)
            return CGSize(width: w, height: bar + (m.reply?.height(width: w) ?? 58))
        case .expanded:
            // The pages that open from a tab are never lower than it: the pointer is on the button that
            // opened them, at the bottom, and it would be left outside, which closes the island.
            let main = tabHeight(m.page.isTab ? m.page : m.tab, m)
            var h = main
            switch m.page {
            case .main, .mac, .time, .music: break
            case .pomodoro: h = max(main, 30 + gap + 72 + gap + tools)
            case .power, .awake, .profiles: h = max(main, 30 + gap + tools + gap + tools)
            case .sessions: h = max(main, 30 + gap + CGFloat(max(1, min(m.sessions.count, allRows))) * row)
            case .meanwhile: h = max(main, 30 + gap + CGFloat(max(1, min(MeanwhilePage.rows(m).count, allRows))) * row)
            case .scan:
                let n = ScanStore.shared.running ? 1 : min(ScanStore.shared.result?.items.count ?? 0, scanRows)
                h = max(main, 30 + gap + CGFloat(n + 1) * row)
            case .memory, .cpu, .disk: h = max(main, 30 + gap + CGFloat(pageRows) * row)
            case .ask: h = max(main, AskCenter.shared.page.map(AskCard.height) ?? 0)
            case .limits: h = max(main, 30 + gap + LimitsPage.height)
            case .talk: h = max(main, 30 + gap + TalkPage.height)
            }
            return CGSize(width: max(width, resting), height: bar + 4 + h + bottom)
        }
    }

    /// The buttons stay at the bottom: under a double click there must be the same as always.
    @MainActor static func tabHeight(_ tab: IslandPage, _ m: IslandModel) -> CGFloat {
        let under = m.tools(on: tab).isEmpty ? 0 : gap + tools
        switch tab {
        case .mac: return (m.prefs.widgets.isEmpty ? row : widget) + under
        case .time: return ActiveTimePage.height
        case .music: return MediaPage.height
        default: return CGFloat(max(1, m.rows.count + (m.more > 0 ? 1 : 0))) * row + under
        }
    }

    /// The strip at the height of the menu bar. A notice brings nothing up there: without a notch, no room is left for it.
    @MainActor static func bar(_ mode: IslandMode, _ m: IslandModel, notch: CGSize, bar: CGFloat) -> CGFloat {
        mode == .peek && notch.width == 0 && m.prefs.simple ? (m.unfolded ? 6 : 0) : bar
    }

    static let mediaCell: CGFloat = 20, pomodoroCell: CGFloat = 54, micCell: CGFloat = 16

    /// Fixed per measure, so the island does not move with every reading.
    @MainActor static func cell(_ w: IslandWing, _ m: IslandModel) -> CGFloat {
        switch w {
        case .sessions: return m.shownProviders.count > 1 ? 61 : 44
        case .swap, .network: return 64
        default: return m.prefs.style == .icon ? 46 : 50
        }
    }

    @MainActor static func sideWidth(_ side: [IslandWing], _ m: IslandModel) -> CGFloat {
        side.map { cell($0, m) }.reduce(0, +) + between * CGFloat(max(0, side.count - 1))
    }

    /// Without a notch, one row as wide as what it shows. With it, both sides as wide as the fuller
    /// one, so the island stays centred; what is left over goes next to the notch, where it is not seen.
    @MainActor static func closedWidth(_ m: IslandModel, notch: CGFloat) -> CGFloat {
        if m.prefs.simple { return simpleWidth(m, notch: notch) }
        // the picture opens the left side and the wave closes the right one
        func side(_ s: [IslandWing]) -> CGFloat { sideWidth(s, m) + (m.media == nil ? 0 : mediaCell + (s.isEmpty ? 0 : between)) }
        var l = side(m.prefs.left)
        var r = side(m.prefs.right)
        if m.pomodoro != nil { l += pomodoroCell + (l > 0 ? between : 0) }
        if m.call != nil { r += micCell + (r > 0 ? between : 0) }
        if notch == 0 { return max(l + r + (l > 0 && r > 0 ? between : 0) + 2 * edge, 60) }
        return notch + (max(l, r) > 0 ? 2 * (max(l, r) + edge + between) : 0)
    }

    /// The open island does not shrink from under the pointer (a session that ends, for example).
    static func steady(_ new: CGSize, now: CGSize, _ geo: IslandGeometry, pointer: CGPoint) -> CGSize {
        guard new.height < now.height, geo.rect(now).contains(pointer), !geo.rect(new).contains(pointer) else { return new }
        return now
    }
}

// MARK: - Window

struct IslandGeometry: Equatable {
    let screen: CGRect, notch: CGSize, barHeight: CGFloat

    init(screen: CGRect, notch: CGSize, barHeight: CGFloat) { self.screen = screen; self.notch = notch; self.barHeight = barHeight }

    init(_ s: NSScreen) {
        screen = s.frame
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, s.safeAreaInsets.top > 0 {
            notch = CGSize(width: r.minX - l.maxX, height: s.safeAreaInsets.top)
            barHeight = notch.height
        } else {
            let bar = s.frame.maxY - s.visibleFrame.maxY     // 0 with an auto-hidden menu bar
            notch = .zero
            barHeight = bar > 0 ? min(bar, 26) : 26           // lower than the menu bar: nothing to hide here
        }
    }

    /// A pointer pushed against the top of the screen is at exactly `maxY`, which `CGRect.contains` leaves out.
    static func holds(_ frame: CGRect, _ pointer: CGPoint) -> Bool { NSMouseInRect(pointer, frame, false) }

    func rect(_ size: CGSize) -> CGRect {
        let w = min(size.width, screen.width - 24)
        return CGRect(x: (screen.midX - w / 2).rounded(), y: screen.maxY - size.height, width: w, height: size.height)
    }
}

/// Clicks on its transparent parts fall through to what is behind only while `ignoresMouseEvents`
/// is never assigned (setting it, even to false, makes the window catch them all).
final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        title = L("Isla de Macman")
        appearance = NSAppearance(named: .darkAqua)     // black in light mode too, like the notch
    }
    override var canBecomeKey: Bool { false }     // the focus stays in the terminal
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }   // over the menu bar
}

final class IslandHosting<V: View>: NSHostingView<V> {
    var swipe: ((Swipe) -> Void)?
    private var fingers = SwipeReader()

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }   // the first click already presses

    /// Two fingers on the trackpad. A wheel says no phase, and what glides on after the fingers left is not a gesture.
    override func scrollWheel(with e: NSEvent) {
        super.scrollWheel(with: e)
        guard let swipe, !e.phase.isEmpty, e.momentumPhase.isEmpty else { return }
        let way: Double = e.isDirectionInvertedFromDevice ? 1 : -1
        if let s = fingers.add(e.scrollingDeltaX * way, e.scrollingDeltaY * way, began: e.phase.contains(.began)) { swipe(s) }
    }
}

/// The island of one display: its window, its size and what it is doing now.
@MainActor @Observable
final class IslandSurface: NSObject {
    private(set) var mode = IslandMode.hidden
    private(set) var size = CGSize.zero
    private(set) var geo: IslandGeometry
    private(set) var beside: [IslandActivity] = []       // its capsules (IslandClosed.swift)
    private(set) var near = false                        // the pointer has just arrived: it answers at once, before opening
    @ObservationIgnored let capsules = CapsulePanel()
    let display: CGDirectDisplayID
    @ObservationIgnored private(set) var panel: IslandPanel?
    @ObservationIgnored private unowned let controller: IslandController
    @ObservationIgnored private var dwell: Task<Void, Never>?
    @ObservationIgnored private var leave: Task<Void, Never>?
    @ObservationIgnored private var shrink: Task<Void, Never>?

    init(_ screen: NSScreen, _ controller: IslandController) {
        geo = IslandGeometry(screen)
        display = screen.displayID
        self.controller = controller
    }

    #if TESTING
    init(notch: CGSize, bar: CGFloat, mode: IslandMode, _ controller: IslandController) {
        geo = IslandGeometry(screen: .zero, notch: notch, barHeight: bar)
        display = 0
        self.controller = controller
        self.mode = mode
        super.init()
        size = measure(mode)
        if mode == .compact, controller.model.prefs.simple { beside = Array(controller.model.showing.dropFirst()) }
    }
    #endif

    var underPointer: Bool { NSMouseInRect(NSEvent.mouseLocation, geo.screen, false) }
    /// Really on screen: over an app in full screen, or with the display asleep, the panel is there and nobody sees it.
    var seen: Bool { panel?.isVisible == true && panel?.occlusionState.contains(.visible) == true }
    var pointerInside: Bool { panel.map { $0.isVisible && IslandGeometry.holds($0.frame, NSEvent.mouseLocation) } ?? false }

    private func measure(_ mode: IslandMode) -> CGSize {
        let s = IslandMetrics.size(mode, controller.model, notch: geo.notch, bar: geo.barHeight)
        return mode == .compact && near ? CGSize(width: s.width + 12, height: s.height + 3) : s
    }

    /// The other things that are going on, each in its capsule, only with the island closed.
    func placeBeside() {
        let m = controller.model, now = mode == .compact && m.prefs.simple ? Array(m.showing.dropFirst()) : []
        guard now != beside || !now.isEmpty else { return }
        capsules.show(self, controller, on: !now.isEmpty)
        if now != beside { withAnimation(IslandMotion.page) { beside = now } }
    }

    private func approach(_ on: Bool) {
        guard near != on else { return }
        near = on
        if mode == .compact { set(.compact) }
    }

    func set(_ mode: IslandMode) {
        var size = measure(mode)
        if mode == .expanded, self.mode == .expanded { size = IslandMetrics.steady(size, now: self.size, geo, pointer: NSEvent.mouseLocation) }
        if mode == self.mode && size == self.size { return }
        go(mode, size)
    }

    /// The window grows before the content animates and shrinks after it, so it never covers more
    /// of the menu bar than what is drawn.
    private func go(_ mode: IslandMode, _ size: CGSize) {
        shrink?.cancel()
        let panel = self.panel ?? makePanel()
        let target = geo.rect(size), now = panel.frame, slack = IslandMotion.calm ? 0 : IslandMotion.slack      // the spring goes a little past its size
        if self.mode == .hidden || !panel.isVisible {
            guard mode != .hidden else { return }
            panel.setFrame(target, display: false)
            panel.orderFrontRegardless()
        } else if mode != .hidden {
            panel.setFrame(geo.rect(CGSize(width: max(now.width, target.width + slack), height: max(now.height, target.height + slack))), display: true)
            panel.contentView?.layoutSubtreeIfNeeded()        // or its new place in the window is animated too, and it opens from the left
        }
        // Macman is never the active app here, and macOS would hide the help of every button
        panel.allowsToolTipsWhenApplicationIsInactive = mode == .expanded
        withAnimation(size.height >= self.size.height ? IslandMotion.open : IslandMotion.close) {
            self.mode = mode
            self.size = size
        }
        shrink = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(IslandMotion.settles))
            guard !Task.isCancelled, let self, self.mode == mode else { return }
            // the size and place of now: the screen may have changed during the animation
            if mode == .hidden { self.panel?.orderOut(nil) } else { self.panel?.setFrame(self.geo.rect(self.size), display: true) }
        }
    }

    private func makePanel() -> IslandPanel {
        let p = IslandPanel()
        p.collectionBehavior = Self.behavior(controller.model.prefs)
        let host = IslandHosting(rootView: IslandRoot(surface: self, model: controller.model, controller: controller, store: controller.store!))
        host.safeAreaRegions = []
        host.sizingOptions = []          // the surface owns the frame
        host.swipe = { [weak self] in if let self { self.controller.swipe($0, on: self) } }
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        // Inside a plain view on purpose. As the window's own content view, NSHostingView also resizes
        // the window during layout; against our setFrame that loops until AppKit aborts.
        let box = NSView()
        host.frame = box.bounds
        host.autoresizingMask = [.width, .height]
        box.addSubview(host)
        p.contentView = box
        panel = p
        return p
    }

    static func behavior(_ p: IslandPrefs) -> NSWindow.CollectionBehavior {
        let base: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return p.fullscreen ? base.union(.fullScreenAuxiliary) : base
    }

    func prefsChanged() { panel?.collectionBehavior = Self.behavior(controller.model.prefs) }

    /// The display changed its resolution, its place or its menu bar.
    func moved(to s: NSScreen) {
        geo = IslandGeometry(s)
        guard mode != .hidden else { return }
        size = measure(mode)
        panel?.setFrame(geo.rect(size), display: true)
        panel?.orderFrontRegardless()
    }

    /// Its display is gone.
    func remove() {
        [dwell, leave, shrink].forEach { $0?.cancel() }
        capsules.close()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    @objc(mouseEntered:) func mouseEntered(_ e: NSEvent) {
        leave?.cancel()
        guard controller.model.prefs.enabled else { return }
        approach(true)
        guard controller.model.prefs.hover else { return }
        // a pause first: the pointer crosses this spot on its way to a display above
        dwell = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, NSEvent.pressedMouseButtons == 0, self.pointerInside else { return }
            self.controller.hover(self, true)
            IslandTouch.tick()
        }
    }

    @objc(mouseExited:) func mouseExited(_ e: NSEvent) {
        dwell?.cancel()
        approach(false)
        leave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, !self.pointerInside else { return }
            self.controller.hover(self, false)
            self.controller.fold(self)
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0 }
}

@MainActor
final class IslandController: NSObject {
    static let shared = IslandController()
    let model = IslandModel()
    private(set) var surfaces: [IslandSurface] = []      // one per display, in the order of NSScreen.screens
    fileprivate var store: Store?
    private var bag: Set<AnyCancellable> = []
    // at most one island is open, tells an event or shows the dictation
    private weak var hovering: IslandSurface?, pinned: IslandSurface?, peeking: IslandSurface?, dictating: IslandSurface?
    private(set) var isOpen = false
    let news = IslandNews()
    private var peekEnd: Task<Void, Never>?, noteEnd: Task<Void, Never>?, replyEnd: Task<Void, Never>?
    private var outside: Any?
    private var wasPlugged: Bool?
    private var codex: [LiveSession] = []
    private(set) var lastUndo: (at: Date, run: @MainActor () -> Void)?     // of the last spoken order
    var lastTold: (at: Date, id: String)?      // "dile que…": to whom
    private var queue: [IslandPeek] = []          // events that wait for their turn
    var unseen: ((IslandPeek) -> Void)?           // tells an event some other way; nil in the tests
    private var armedAt = Date.distantPast, disarm: Task<Void, Never>?
    var pomodoroEnd: Task<Void, Never>?
    private var reading: Task<Void, Never>?       // refreshes the apps while their page is open

    /// The island is on screen and can carry a warning by itself.
    var showsAlerts: Bool {
        model.prefs.enabled && model.prefs.eventAlerts && (hush || !model.prefs.always || resting.contains(where: \.seen))
    }

    func start(store: Store) {
        self.store = store
        model.prefs = IslandPrefs.load()
        SessionWatch.shared.onEvent = { [weak self] in self?.session($0) }
        SessionWatch.shared.$sessions.receive(on: DispatchQueue.main)
            .sink { [weak self] s in MainActor.assumeIsolated { self?.sessionsChanged(s) } }.store(in: &bag)
        store.$full.receive(on: DispatchQueue.main)
            .sink { [weak self] f in MainActor.assumeIsolated { self?.codex = Self.codexSessions(f); self?.sessionsChanged(SessionWatch.shared.sessions); LimitWatch.shared.read(f?.agents.limits) } }.store(in: &bag)
        store.$apps.receive(on: DispatchQueue.main)
            .sink { [weak self] a in MainActor.assumeIsolated { self?.appsChanged(a) } }.store(in: &bag)
        DictationStore.shared.$state.receive(on: DispatchQueue.main)
            .sink { [weak self] s in MainActor.assumeIsolated { self?.dictation(s) } }.store(in: &bag)
        LiveStats.shared.onSample = { [weak self] in self?.powerSource(); if self?.model.pomodoro?.forgotten() == true { self?.stopPomodoro() }; self?.model.forgetDone(); self?.readMedia(); self?.offerMic(); self?.stray(); self?.update(); self?.newsTick() }
        NowPlaying.shared.onChange = { [weak self] in IslandMusic.shared.follow(NowPlaying.shared.track); self?.readMedia(); self?.update() }
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.prefsChanged() } }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.screensChanged() } }.store(in: &bag)
        ScanStore.shared.finished = { [weak self] in self?.scanned($0) }
        SessionWatch.shared.start()
        applyPrefs()
        startFocus()
    }

    /// Claude Code tells its state live. Codex does not: the engine works it out, so it can be a few minutes old.
    static func codexSessions(_ full: FullSnapshot?, now: Date = Date()) -> [LiveSession] {
        (full?.agents.sessions ?? []).filter(\.isCodex).map { codexSession($0, now: now) }
    }

    static func codexSession(_ s: Session, now: Date) -> LiveSession {
        let ms = now.timeIntervalSince1970 * 1000
        return LiveSession(pid: s.pid, sessionId: s.session, cwd: s.cwd ?? s.project, status: s.isWorking ? "busy" : "idle", waitingFor: nil,
                           statusUpdatedAt: s.isWorking ? nil : ms - Double(s.idle_s) * 1000, entrypoint: nil, startedAt: ms - Double(s.age_s) * 1000, account: s.account, provider: .codex)
    }

    private func sessionsChanged(_ claude: [LiveSession]) {
        model.sessions = claude + codex.filter { kill(pid_t($0.pid), 0) == 0 }
        model.forgetDone()
        IslandHush.shared.held.forget(Set(model.sessions.filter { $0.isBusy || $0.isWaiting }.map(\.sessionId)))
        if isOpen, !pointerOnOpen, !model.keyboard { model.freeze() }
        update()
        newsChanged()
    }

    /// With the pointer on the open island its card neither comes nor goes: it would move the buttons.
    private func readMedia() {
        var t = NowPlaying.shared.track.flatMap { $0.isCurrent() ? $0 : nil }
        if isOpen, pointerOnOpen, (t == nil) != (model.media == nil) {
            guard var kept = model.media else { return }
            (kept.elapsed, kept.at) = (kept.position(), Date())
            kept.playing = false
            t = kept
        }
        if t != model.media { model.media = t }
    }

    func media(_ c: MediaCommand) { NowPlaying.shared.send(c) }

    /// What the card shows, hanging from the island where it was pressed: the video of a browser's tab, or
    /// the song. Again: it goes away.
    func hang() {
        guard let t = model.media else { return }
        if IslandVideo.shared.isOpen || IslandMusic.shared.isOpen { IslandVideo.shared.close(); return IslandMusic.shared.close() }
        let s = surfaces.first { $0.mode == .expanded } ?? surfaces.first(where: \.underPointer)
        if BrowserTabs.known.contains(t.bundle) { return IslandVideo.shared.open(t, on: s) }
        close()
        IslandMusic.shared.open(on: s)
    }

    func openPlayer(_ bundle: String? = nil) {
        if bundle ?? model.media?.bundle == Bundle.main.bundleIdentifier { return close() }      // the video that hangs from the island
        guard let id = bundle ?? model.media?.bundle, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        close()
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: c)
    }

    var pointerOnOpen: Bool { surfaces.contains { $0.mode == .expanded && $0.pointerInside } }

    private func appsChanged(_ apps: [AppUsage]) {
        guard isOpen, model.page == .memory || model.page == .cpu, model.appOrder.isEmpty || !pointerOnOpen else { return }
        model.appOrder = Self.appRows(apps, byCPU: model.page == .cpu, order: []).map(\.app)
    }

    /// The apps by what they use, or in the order they had; new ones, at the end.
    static func appRows(_ apps: [AppUsage], byCPU: Bool, order: [String]) -> [AppUsage] {
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let live = byCPU ? apps.filter { $0.cpu_pct > 0 || place[$0.app] != nil }.sorted { $0.cpu_pct > $1.cpu_pct } : apps
        return live.enumerated().sorted { (place[$0.element.app] ?? 1000 + $0.offset) < (place[$1.element.app] ?? 1000 + $1.offset) }.map(\.element)
    }

    private func prefsChanged() {
        let p = IslandPrefs.load()
        guard p != model.prefs else { return }
        model.prefs = p
        applyPrefs()
    }

    private func applyPrefs() {
        surfaces.forEach { $0.prefsChanged() }
        if !model.prefs.enabled { hovering = nil; unpin(); model.peek = nil; queue = []; IslandHush.shared.held.clear(); if model.pomodoro != nil { stopPomodoro() } }
        hideQuotes()
        watchCalls()
        HotKeys.shared.apply(model.prefs.enabled)
        LiveStats.shared.run(every: model.prefs.enabled ? 5 : 0)
        NowPlaying.shared.run(model.prefs.enabled && model.prefs.media)
        readMedia()
        screensChanged()
    }

    // MARK: which displays, and what each one shows

    private func screensChanged() {
        let screens = NSScreen.screens
        var old = Dictionary(surfaces.map { ($0.display, $0) }, uniquingKeysWith: { a, _ in a })
        surfaces = screens.map { s in
            guard let known = old.removeValue(forKey: s.displayID) else { return IslandSurface(s, self) }
            known.moved(to: s)
            return known
        }
        for gone in old.values {
            if gone === pinned { unpin() }
            gone.remove()
        }
        update()
        IslandVideo.shared.place()
        IslandMusic.shared.place()
    }

    /// The displays the user chose for the island at rest.
    private var resting: [IslandSurface] {
        switch model.prefs.screen {
        case "main": return Array(surfaces.prefix(1))
        case "notch": return (surfaces.first { $0.geo.notch.width > 0 } ?? surfaces.first).map { [$0] } ?? []
        default: return surfaces
        }
    }

    /// The one place that decides what an island is. Dictation > answer > open > event > resting.
    private func target(_ s: IslandSurface, resting: Bool) -> IslandMode {
        if s === dictating { return DictationStore.shared.isActive || model.dictationNote != nil ? .dictation : .reply }
        guard model.prefs.enabled, resting else { return .hidden }
        if s === pinned { return .expanded }
        if model.peek != nil, s === peeking { return .peek }      // the pointer over an event is on its way to the button
        if s === hovering { return .expanded }
        if model.prefs.always { return .compact }
        return model.pomodoro != nil || model.call?.muted == true || LiveStats.shared.worst == .danger || model.sessions.contains(where: \.isWaiting) ? .compact : .hidden
    }

    func update() {
        if DictationStore.shared.isActive || model.dictationNote != nil || model.reply != nil {
            // where the user is looking when it starts; it stays there
            if dictating == nil { dictating = surfaces.first(where: \.underPointer) ?? surfaces.first }
        } else { dictating = nil }
        let resting = self.resting
        func targets() -> [IslandMode] { surfaces.map { s in target(s, resting: resting.contains { $0 === s }) } }
        let open = targets().contains(.expanded)
        if open != isOpen {
            isOpen = open
            if open { opened() } else { closed() }
        }
        for (s, mode) in zip(surfaces, targets()) { s.set(mode); s.placeBeside() }      // again: opening one ends the event
    }

    /// Opened by a capsule, the pointer may leave without ever having come in.
    private func stray() {
        if let s = hovering, s.mode == .expanded, s !== pinned, NSEvent.pressedMouseButtons == 0, let f = s.panel?.frame, s.panel?.alphaValue == 1, !f.insetBy(dx: -30, dy: -30).contains(NSEvent.mouseLocation) { hover(s, false) }
    }

    // MARK: opening and closing

    func hover(_ s: IslandSurface, _ inside: Bool) {
        if inside { hovering = s } else if hovering === s { hovering = nil } else { return }
        update()
    }

    /// A click on the bar keeps it open until another click there or anywhere else.
    func tapBar(_ s: IslandSurface) {
        if s === dictating, let r = model.reply { return r.thinking ? () : dismissReply() }       // a question is cancelled with its cross
        guard model.prefs.enabled else { return }
        if pinned === s { unpin(); hovering = nil } else { pin(s) }
        update()
    }

    private func pin(_ s: IslandSurface) {
        unpin()              // it may be open on another display
        pinned = s
        // only while pinned; mouse clicks need no permission
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// Opens it on a page where the user is; false if there is no island there to open.
    func openByVoice(_ page: IslandPage) -> Bool {
        let resting = self.resting
        guard model.prefs.enabled, let s = resting.first(where: \.underPointer) ?? resting.first else { return false }
        pin(s)
        update()
        open(page)
        return true
    }

    /// A capsule beside the closed island: on its page. `stay`: with a click, as on the island itself.
    func open(_ a: IslandActivity, on s: IslandSurface, stay: Bool) {
        guard s.mode == .compact, model.prefs.enabled else { return }
        if stay { pin(s) } else { hovering = s; IslandTouch.tick() }
        update()
        if a.page != model.page { open(a.page) }
    }

    /// Two fingers over it: sideways the pages turn, down opens it and up puts away what is there.
    func swipe(_ way: Swipe, on s: IslandSurface) {
        switch (s.mode, way) {
        case (.compact, .down): pin(s); update(); IslandTouch.tick()
        case (.peek, .down): unfold()
        case (.peek, _): dismissPeek()        // up, or to a side as in macOS
        case (.reply, .up): dismissReply()
        case (.expanded, .up): if model.page != .talk { close() }        // there it scrolls
        case (.expanded, .left): turn(1)
        case (.expanded, .right): model.page.isTab ? turn(-1) : back()
        default: break
        }
    }

    /// To the tab beside; from a page inside one, nowhere.
    func turn(_ step: Int) {
        let l = model.tabs
        guard model.page.isTab, let i = l.firstIndex(of: model.page), l.indices.contains(i + step) else { return }
        open(l[i + step])
        IslandTouch.tick()
    }

    private func unpin() {
        pinned = nil
        if let outside { NSEvent.removeMonitor(outside) }
        outside = nil
    }

    func close() { unpin(); hovering = nil; update() }

    private func opened() {
        model.peek = nil
        queue.removeAll { $0.kind != .mac }           // the list already shows the sessions
        IslandHush.shared.held.forgetFinished()
        // on what it was showing; with the measures of always, on the Mac only if something is wrong with it
        let first = model.prefs.simple ? model.showing.first?.page : (LiveStats.shared.worst == .danger ? .mac : nil)
        if model.page == .main, let first { (model.page, model.tab) = (first, first.home ?? .main) }
        model.freeze()
        LiveStats.shared.run(every: 1)
        read(model.page)
    }

    /// What a page needs to know when it comes up.
    private func read(_ page: IslandPage) {
        switch page {
        case .main, .sessions: readNotes()
        case .mac:
            if model.prefs.widgets.contains(.topApp) { store?.refreshFast() }
            if model.prefs.widgets.contains(.active) { ActiveTimeLog.shared.refresh() }
            // it reads many small files: not while the Mac is already short of something
            if model.prefs.tools.contains(.clean) || LiveStats.shared.diskLevel > .ok, LiveStats.shared.memLevel == .ok, !LiveStats.shared.cpuBusy { CleanEstimate.shared.refresh(olderThan: 6 * 3600) }
        case .disk: CleanEstimate.shared.refresh(olderThan: 600)
        case .scan: ScanStore.shared.refresh(); update()
        case .talk:
            reading = Task { [weak self] in
                while !Task.isCancelled, let self, let s = self.model.talkSession {
                    let t = await TalkReader.shared.talk(s)
                    guard !Task.isCancelled else { return }
                    if t != self.model.talk { self.model.talk = t }
                    self.model.talkMissing = t == nil
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        case .memory, .cpu:
            model.appOrder = Self.appRows(store?.apps ?? [], byCPU: page == .cpu, order: []).map(\.app)
            reading = Task { [weak self] in
                while !Task.isCancelled {
                    self?.findHosts()
                    self?.store?.refreshFast()
                    try? await Task.sleep(for: .seconds(4))
                }
            }
        default: break
        }
    }

    private func closed() {
        IslandKeys.shared.end()
        LiveStats.shared.run(every: model.prefs.enabled ? 5 : 0)
        reset()
        guard !queue.isEmpty else { return }
        Task { try? await Task.sleep(for: .milliseconds(600)); if model.peek == nil, !isOpen { next() } }      // open again: it waits
    }

    private func reset(to page: IslandPage = .main) {
        let l = model.tabs, from = model.page
        // which way it turns: along the tabs, into a page, or back from it
        model.forward = page.isTab ? (from.isTab ? (l.firstIndex(of: page) ?? 0) >= (l.firstIndex(of: from) ?? 0) : false) : true
        let tab = page.home ?? model.tab
        if isOpen { withAnimation(IslandMotion.page) { (model.page, model.tab) = (page, tab) } } else { (model.page, model.tab) = (page, tab) }
        model.armed = nil
        model.armedQuit = nil
        model.powerError = nil
        model.lost = nil
        model.stillOpen = []
        model.appOrder = []
        disarm?.cancel()
        reading?.cancel()
        if page != .talk, model.talkOf != nil { forgetTalk() }
        if isOpen { model.freeze() } else { model.thaw() }
    }

    // MARK: events

    /// One at a time: what waits for the user goes first, and nothing replaces what the pointer is on.
    func show(_ p: IslandPeek, seconds: Double = 6) {
        guard model.prefs.enabled else { return }
        var p = p
        p.seconds = seconds
        if hold(p) { return }                         // told later, all together
        IslandHush.shared.held.forget(Set(p.sessions.map(\.session.sessionId)))
        if isOpen { if p.kind == .mac { queue.append(p) }; return }
        guard let now = model.peek else { return present(p) }
        let touched = peeking?.pointerInside == true
        if let a = p.ask {                             // the card says the same and more
            func plain(_ q: IslandPeek) -> Bool { q.ask == nil && q.kind == .waits && q.sessions.contains { $0.session.sessionId == a.session.sessionId } }
            queue.removeAll(where: plain)
            if !touched, plain(now) { return present(p) }
        }
        if !touched, p.kind == .finished, now.kind == .finished { return present(finished(now.sessions + p.sessions)) }
        if !touched, p.kind.rawValue < now.kind.rawValue { queue.insert(now, at: 0); return present(p) }
        if p.kind == .finished, let i = queue.firstIndex(where: { $0.kind == .finished }) { queue[i] = finished(queue[i].sessions + p.sessions) } else { queue.append(p) }
    }

    /// After an event, the next one that still matters.
    private func next() {
        (model.peek, model.unfolded) = (nil, false)
        hovering = nil                                // or its place would become the open island
        queue.removeAll { p in
            if Date().timeIntervalSince(p.at) > 600 || !p.stillTrue() || hold(p) { return true }
            if p.ask != nil { return false }          // of a subagent: its session does not say it waits
            switch p.kind {
            case .mac: return false
            case .waits: return !p.sessions.contains { w in model.sessions.contains { $0.sessionId == w.session.sessionId && $0.isWaiting } }
            case .finished: return !p.sessions.contains { model.done[$0.session.sessionId] != nil }
            }
        }
        guard !isOpen, let i = queue.indices.min(by: { (queue[$0].urgent ? -1 : queue[$0].kind.rawValue, $0) < (queue[$1].urgent ? -1 : queue[$1].kind.rawValue, $1) }) else { return update() }
        present(queue.remove(at: i))
    }

    private func present(_ p: IslandPeek, unfolded: Bool = false) {
        var p = p
        p = unquoted(p)                               // it may have been written before the call, or with another profile
        // once, on the display in use, instead of on all of them
        let resting = self.resting, seen = resting.filter(\.seen), places = seen.isEmpty ? resting : seen
        peeking = places.first(where: \.underPointer) ?? places.first
        (model.peek, model.unfolded) = (p, unfolded)
        peekEnd?.cancel()
        peekEnd = Task { [weak self] in
            // under an answer or the dictation nobody sees it: its time starts afterwards
            while !Task.isCancelled, self?.dictating != nil { try? await Task.sleep(for: .milliseconds(300)) }
            // over an app in full screen the island is not drawn: it goes out as a notification
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, let self, let tell = self.unseen, self.peeking?.seen != true, self.model.peek?.id == p.id { tell(p); return self.next() }
            try? await Task.sleep(for: .seconds(max(0, p.seconds - 1)))
            while !Task.isCancelled, self?.peeking?.pointerInside == true { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled, let self, self.model.peek?.id == p.id else { return }
            self.next()
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: p.text?.spoken ?? p.title + ". " + p.detail, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        update()
    }

    func dismissPeek() { peekEnd?.cancel(); next() }

    private func unquoted(_ p: IslandPeek) -> IslandPeek {
        guard !model.quotes else { return p }
        var p = p
        if p.text?.quotes == true { p.text = nil }
        p.veiled = true
        return p
    }
    /// A call began, or the texts were turned off: also in the notice that is on screen.
    func hideQuotes() { if !model.quotes, let p = model.peek { model.peek = unquoted(p) } }

    /// What cannot wait for its turn: the one on screen comes back afterwards.
    func interrupt(_ p: IslandPeek, seconds: Double) {
        guard model.prefs.enabled else { return }
        var p = p
        (p.seconds, p.urgent, p.insists) = (seconds, true, true)
        queue.removeAll(where: \.urgent)
        if let now = model.peek, !now.urgent { queue.insert(now, at: 0) }
        if isOpen { queue.insert(p, at: 0) } else { present(p) }
    }

    /// The same notice, now with what it quotes, wherever it is; if it is gone, it stays gone.
    func complete(_ id: UUID, with p: IslandPeek) {
        if model.peek?.id == id { present(p, unfolded: model.unfolded) } else if let i = queue.firstIndex(where: { $0.id == id }) { queue[i] = p }
    }

    /// What happened while nobody was here, instead of the notice of each session.
    func sumUp(_ p: IslandPeek) {
        queue.removeAll { $0.kind != .mac }
        if hold(p) { return }
        IslandHush.shared.held.forget(Set(p.sessions.map(\.session.sessionId)))
        if model.peek != nil, model.peek?.kind == .mac || peeking?.pointerInside == true { queue.append(p) } else { present(p) }
    }

    /// The answer to an order: it stays long enough to read it, and while the pointer is on it.
    func answer(_ r: IslandReply) {
        model.reply = r
        if !r.thinking { lastUndo = r.actions.first(where: \.undoes).map { (Date(), $0.run) } }
        replyEnd?.cancel()
        update()
        guard !r.thinking else { return }
        replyEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(r.seconds))
            while !Task.isCancelled, self?.dictating?.pointerInside == true { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { self?.dismissReply() }
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: String(inlineMarkdown(r.text).characters), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func dismissReply() {
        replyEnd?.cancel()
        guard let r = model.reply else { return }
        if r.thinking { VoiceAssistant.shared.stop() }
        model.reply = nil
        hovering = nil
        update()
    }

    private func session(_ e: SessionEvent) {
        switch e {
        case .needsInput(let s): if model.prefs.eventWaiting, !Self.quiet() { tellWaiting(s) }
        case .finished(let s, let secs): model.done[s.sessionId] = Date(); tellFinished(s, secs)
        }
    }

    /// The user is looking at it, as far as can be known: with several sessions in one terminal, it can be any of its tabs.
    func isInFront(_ s: LiveSession) -> Bool {
        guard let app = hostApp(of: s.pid), app.isActive else { return false }
        return !model.sessions.contains { $0.sessionId != s.sessionId && hostApp(of: $0.pid)?.processIdentifier == app.processIdentifier }
    }

    func alert(_ a: AlertItem) {
        guard showsAlerts else { return }
        show(IslandPeek(icon: a.category.icon, color: a.uiLevel.color, title: a.title, detail: a.message, button: L("Ver"), note: a.topic, insists: a.level == "critical", stillTrue: { !AlertCenter.shared.isOver(a) }) {
            Router.shared.openAlerts(focus: a.ts)
        })
    }

    /// The watchman applies QUIET_HOURS to its alerts; session events do not go through it.
    static func quiet(_ setting: String? = Prefs.setting("QUIET_HOURS"), hour: Int = Calendar.current.component(.hour, from: Date())) -> Bool {
        let p = (setting ?? "").split(separator: "-").compactMap { Int($0) }
        guard p.count == 2 else { return false }
        return p[0] <= p[1] ? (hour >= p[0] && hour < p[1]) : (hour >= p[0] || hour < p[1])
    }

    private func dictation(_ s: DictationState?) {
        let was = model.dictation?.phase
        model.dictation = s
        if s?.phase == .recording, was != .recording {
            model.recordingSince = Date()
            model.dictationNote = nil
        }
        // it ended with something to say: keep it up a while, longer if there is text to rescue
        if let s, was == .recording || was == .transcribing, s.phase != .recording, s.phase != .transcribing, let e = s.error {
            model.dictationNote = e
            noteEnd?.cancel()
            noteEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(s.undelivered == nil ? 4 : 12))
                if !Task.isCancelled { self?.clearNote() }
            }
        }
        update()
    }

    func clearNote() { model.dictationNote = nil; noteEnd?.cancel(); update() }

    func copyUndelivered() {
        if let t = model.dictation?.undelivered {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(t, forType: .string)
        }
        clearNote()
    }

    // MARK: actions

    /// Through LaunchServices: a background app may not hand the focus over by itself.
    @discardableResult
    func goTo(_ s: LiveSession) -> Bool {
        guard let app = hostApp(of: s.pid), let url = app.bundleURL else { return false }
        model.done[s.sessionId] = nil
        IslandHush.shared.held.forget([s.sessionId])
        if model.peek?.sessions.contains(where: { $0.session.sessionId == s.sessionId }) == true { dismissPeek() }
        close()
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        // handed to the app that hosts the session, not to whoever registered the scheme
        if app.bundleIdentifier?.hasPrefix("dev.warp.") == true, let tab = terminalTab(of: s.pid) {
            NSWorkspace.shared.open([tab], withApplicationAt: url, configuration: c)
        } else {
            SessionPlace.show(s, in: app, at: url)
        }
        return true
    }

    /// From the island: when its window is not found it says so where the user is looking.
    func visit(_ s: LiveSession) {
        guard !goTo(s) else { return }
        if isOpen { model.lost = s.sessionId } else {
            show(IslandPeek(icon: "questionmark.circle.fill", color: .orange, title: L("No encuentro la ventana de \(s.label)"), detail: L("Puede estar en otra app o en segundo plano"), button: L("Ver sesiones"), insists: true) {
                Router.shared.open(.agents)
            })
        }
    }

    func use(_ t: IslandTool) {
        let router = Router.shared
        switch t {
        case .dictate:
            let d = DictationStore.shared
            close()
            if d.enabled, let p = d.state?.phase, p != .setup { d.send(.toggle) } else { router.openSettings(.dictation) }
        case .scan: open(.scan)
        case .ask:
            close()
            // it listens and answers right here; writing is one button away, and what there is without the dictation
            let d = DictationStore.shared
            if d.enabled, let p = d.state?.phase, p == .ready || p == .conflict { d.send(.toggleOrder) } else { write() }
        case .awake:
            open(.awake)                  // on: to change it or end it, never with a stray click
        case .pomodoro: open(.pomodoro)
        case .clean:
            close()
            router.open(.space)
            router.triggerClean = true
        case .power: open(.power)
        case .closeIdle:
            close()
            router.open(.agents)
            router.showCloseIdle = true
        case .mic: CallWatch.shared.toggle()       // it stays open: what it did is seen there
        }
    }

    func write() {
        Router.shared.showChat = true
        Router.shared.openRequest += 1
    }

    /// The button of something the scan found. What closes or deletes is confirmed in the app.
    func solve(_ i: AdviceItem) {
        let router = Router.shared
        switch i.action {
        case "clean": use(.clean)
        case "close-idle": use(.closeIdle)
        case "stop": leave(to: .home)
        case "open": leave(to: i.args?.section.flatMap(Section.init(rawValue:)) ?? .home)
        default:
            close()
            router.pendingQuestion = i.question
            write()
        }
    }

    /// It takes a while: whoever went on with something else is told.
    private func scanned(_ r: ScanResult) {
        update()
        guard !isOpen, !NSApp.isActive else { return }
        let bad = r.items.filter { $0.level > .ok }
        show(IslandPeek(icon: "stethoscope", color: r.items.first?.level.color ?? .green, title: L("Escaneo: ") + r.title.prefix(1).lowercased() + r.title.dropFirst(),
                        detail: (bad.isEmpty ? r.items : bad).prefix(2).map(\.title).joined(separator: ". "), button: L("Ver"), insists: true) { [weak self] in _ = self?.openByVoice(.scan) }, seconds: 10)
    }

    func back() { reset(to: model.tab); update(); read(model.tab) }

    /// A page with the detail of one measure.
    func open(_ page: IslandPage) {
        reset(to: page)
        update()
        read(page)
    }

    /// What was said in a session, without leaving for its terminal. It takes a while to read: the island stays
    /// open until a click somewhere else. What cannot be read here is opened where it is.
    func openTalk(_ s: LiveSession) {
        guard model.canRead(s) else { return visit(s) }
        (model.talkOf, model.talk, model.talkMissing) = (s, nil, false)
        model.done[s.sessionId] = nil             // seen
        open(.talk)
        if pinned == nil, let here = surfaces.first(where: { $0.mode == .expanded }) { pin(here); update() }
    }

    private func forgetTalk() {
        (model.talkOf, model.talk, model.talkMissing) = (nil, nil, false)
        Task { await TalkReader.shared.forget() }
    }

    func open(_ w: IslandWidget) {
        if let p = w.page { open(p) } else if let s = w.section { leave(to: s) }
    }

    func leave(to s: Section) {
        close()
        if s == .settings { Router.shared.openSettings(.island) } else { Router.shared.open(s) }
    }

    func use(_ p: IslandProfile) {
        model.prefs.switching(to: p).save()
        prefsChanged()
        back()
    }

    /// In a meeting, a call or a pomodoro ordinary warnings go straight to the Notification Center, without a banner.
    var hushed: Bool { model.prefs.enabled && (hush || model.prefs.profile == .meeting && !model.prefs.eventAlerts) }

    /// Opt-in: the battery profile while the charger is out.
    private func powerSource() {
        let plugged = LiveStats.shared.battery?.charging, d = UserDefaults.standard
        defer { if plugged != nil { wasPlugged = plugged } }
        guard model.prefs.enabled, d.bool(forKey: "islandBatteryAuto") else { return }
        let now = model.prefs.profile, before = d.string(forKey: "islandBeforeBattery").flatMap(IslandProfile.init)
        guard let p = IslandProfile.automatic(was: wasPlugged, plugged: plugged, now: now, before: before) else { return }
        if p == .battery { d.set(now.rawValue, forKey: "islandBeforeBattery") }
        use(p)
        show(IslandPeek(icon: p.icon, color: .green, title: L("Perfil \(p.title)"), detail: p == .battery ? L("El cargador está desconectado") : L("Cargador conectado"),
                        button: L("Deshacer"), acts: true, stillTrue: { [weak self] in self?.model.prefs.profile == p }) { [weak self] in self?.use(now) })
    }

    /// The first press asks, the second one closes it as the user would: the app can ask about unsaved work.
    func quit(_ a: AppUsage) {
        guard model.armedQuit == a.app else { model.armedQuit = a.app; return arm() }
        guard confirms else { return }
        model.armedQuit = nil
        model.stillOpen.remove(a.app)
        findHosts()
        guard let store, isQuittable(a), !model.hosts.contains(a.bundle ?? "") else { return }
        model.closing.insert(a.app)
        quitApp(a, store: store)
        Task { try? await Task.sleep(for: .seconds(6)); model.closing.remove(a.app); if isOpen, isQuittable(a) { model.stillOpen.insert(a.app) } }
    }

    /// The second click confirms, but not the one of a double click, nor one much later.
    private var confirms: Bool { Date().timeIntervalSince(armedAt) >= NSEvent.doubleClickInterval }
    private func arm() {
        armedAt = Date()
        disarm?.cancel()
        disarm = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { model.armed = nil; model.armedQuit = nil }
        }
    }

    func hostsSessions(_ path: String) -> Bool { findHosts(); return model.hosts.contains(path) }

    private func findHosts() { model.hosts = Set(model.sessions.compactMap { hostApp(of: $0.pid)?.bundleURL?.path }) }

    /// nil: until the user turns it off.
    func stayAwake(_ seconds: Double?) {
        KeepAwake.shared.start(seconds: seconds)
        model.awakeUntil = KeepAwake.shared.until
        if model.awakeUntil == nil, isOpen { model.powerError = L("macOS no me dejó mantenerlo despierto."); return }
        back()
    }

    func power(_ a: PowerAction) {
        model.powerError = nil
        if a.needsConfirmation {
            if model.armed != a { model.armed = a; return arm() }
            guard confirms else { return }
        }
        model.armed = nil
        if a == .sleep { KeepAwake.shared.stop(); close() }
        Task {
            let problem = await Task.detached { a.run() }.value
            if let problem { model.powerError = problem; NSSound.beep() }
        }
    }

    /// Confirmed on the answer to a spoken order.
    func powerNow(_ a: PowerAction, heard: String) {
        if a == .sleep { KeepAwake.shared.stop() }
        Task {
            if let problem = await Task.detached(operation: { a.run() }).value {
                answer(IslandReply(heard: heard, icon: "exclamationmark.triangle.fill", color: .orange, text: problem))
            }
        }
    }

}

/// Keeps the Mac and its screen awake for an hour. Ends by itself, and with the app.
@MainActor
final class KeepAwake {
    static let shared = KeepAwake()
    private(set) var until: Date?
    private var id = IOPMAssertionID(0)
    private var end: Task<Void, Never>?

    static let choices: [(title: String, seconds: Double?)] = [("30 min", 1800), (L("1 hora"), 3600), (L("4 horas"), 4 * 3600), (L("Sin límite"), nil)]

    /// nil: no end (`until` is then `distantFuture`).
    func start(seconds: Double?) {
        stop()
        var props: [String: Any] = [kIOPMAssertionTypeKey: kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionNameKey: L("Macman: despierto"),
                                    kIOPMAssertionLevelKey: kIOPMAssertionLevelOn]
        if let seconds {
            props[kIOPMAssertionTimeoutKey] = seconds
            props[kIOPMAssertionTimeoutActionKey] = kIOPMAssertionTimeoutActionRelease
        }
        guard IOPMAssertionCreateWithProperties(props as CFDictionary, &id) == kIOReturnSuccess else { return }
        guard let seconds else { until = .distantFuture; return }
        until = Date().addingTimeInterval(seconds)
        end = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { stop() } }
    }

    func stop() {
        guard until != nil else { return }
        end?.cancel()
        IOPMAssertionRelease(id)
        until = nil
        IslandController.shared.model.awakeUntil = nil
    }
}

func waitText(_ s: String?) -> String {
    guard let s, !s.isEmpty else { return L("Claude no puede seguir sin ti") }
    if asksPermission(s) { return L("Pide permiso para continuar") }
    if s.localizedCaseInsensitiveContains("input") { return L("Te hizo una pregunta") }
    return L("Claude no puede seguir sin ti")
}

extension Color {
    /// Something waits for the user: the same blue everywhere on the island.
    static let waits = Color(red: 0.4, green: 0.7, blue: 1)
}

/// What the button says while the Mac is kept awake.
func awakeText(_ until: Date, now: Date = Date()) -> String {
    until == .distantFuture ? L("Despierto") : fmtSpan(max(0, Int(until.timeIntervalSince(now))))
}

func fmtSpan(_ s: Int) -> String {
    s < 60 ? "\(s) s" : (s < 3600 ? "\(s / 60) min" : (s < 86400 ? "\(s / 3600) h \(s % 3600 / 60) min" : (s < 172_800 ? L("1 día") : L("\(s / 86400) días"))))
}
