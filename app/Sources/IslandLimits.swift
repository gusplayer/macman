import AppKit
import SwiftUI

// The limits of the AI accounts on the island: the one that matters now on its card, all of them on a
// page, and a notice when one that was running out has room again. Everything comes from the last
// reading of the watchman, which is inside the full snapshot: nothing is asked from here.

/// One account as the card and the page tell it.
struct LimitRow: Identifiable, Equatable {
    struct Window: Equatable { let key: String, used: Int, resets: Double?, eta: Double? }
    /// What comes next for it: it runs out, it comes back after running out, or it only starts over.
    enum Next: Equatable { case stops(Double), back(Double), resets(Double) }
    let key: String
    var windows: [Window] = []           // only the known ones: 5 hours, then the week
    var sessions = 0
    var status: String?                  // "expired", "error"…: there are no figures to show
    var id: String { key }
    /// The fuller of its two windows: the one that stops it.
    var used: Int { windows.map(\.used).max() ?? 0 }
    var level: Level { Self.level(used) }
    static func level(_ used: Int) -> Level { used >= LimitResets.full ? .danger : (used >= 70 ? .busy : .ok) }

    var next: Next? {
        // both can be full: it works again when the last one starts over
        let full = windows.filter { $0.used >= 100 }
        if !full.isEmpty { return full.compactMap(\.resets).max().map(Next.back) }
        if let eta = windows.compactMap(\.eta).min() { return .stops(eta) }
        return windows.max { $0.used < $1.used }?.resets.map(Next.resets)
    }
}

extension LimitRow.Window {
    var next: LimitRow.Next? { used >= 100 ? resets.map(LimitRow.Next.back) : (eta.map(LimitRow.Next.stops) ?? resets.map(LimitRow.Next.resets)) }
}

extension LimitRow.Next {
    func text(now: Date = Date()) -> String {
        switch self {
        case .stops(let t): return L("se agota ~\(Self.time(t, now))")
        case .back(let t): return L("vuelve \(Self.time(t, now))")
        case .resets(let t): return L("se reinicia \(Self.time(t, now))")
        }
    }
    /// The hour, with the day in front if it is not one of the next few hours.
    static func time(_ ts: Double, _ now: Date) -> String {
        let d = Date(timeIntervalSince1970: ts), f = DateFormatter()
        f.locale = L10n.locale
        f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) || (0..<8 * 3600).contains(d.timeIntervalSince(now)) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }
}

extension Limits {
    static let windows = [("five_hour", 5 * 3600.0), ("seven_day", 7 * 86400.0)]

    /// Every account with the sessions open in it, the ones in use first and among them the fullest. Two
    /// folders with the same login are one account.
    func rows(_ open: [LiveSession], now: Double = Date().timeIntervalSince1970) -> [LimitRow] {
        let all = accounts ?? [:]
        return all.filter { $0.value.same_as == nil }.map { k, a in
            LimitRow(key: k, windows: Self.windows.compactMap { name, _ in
                a.windows?[name].map { w in
                    let over = (w.resets_at ?? .infinity) <= now         // it started over since the reading: nothing used
                    return .init(key: name, used: over ? 0 : min(100, w.used_pct), resets: over ? nil : w.resets_at, eta: over ? nil : w.eta.flatMap { $0 > now ? $0 : nil })
                }
            }, sessions: open.filter { Set(names(k)).contains($0.account) }.count, status: a.loggedIn == false ? "expired" : a.status)
        }
        .sorted { (-min($0.sessions, 1), $0.windows.isEmpty ? 1 : 0, -$0.used, $0.key) < (-min($1.sessions, 1), $1.windows.isEmpty ? 1 : 0, -$1.used, $1.key) }
    }

    /// The folders that share a login.
    func names(_ key: String) -> [String] { [key] + (accounts ?? [:]).filter { $0.value.same_as == key }.map(\.key).sorted() }

    /// The account to watch: the fullest of those with sessions open. With none open, the one with most room.
    static func matters(_ rows: [LimitRow]) -> LimitRow? {
        let known = rows.filter { !$0.windows.isEmpty }
        return known.filter { $0.sessions > 0 }.max { ($0.used, $0.sessions, $1.key) < ($1.used, $1.sessions, $0.key) } ?? roomiest(known)
    }

    static func roomiest(_ rows: [LimitRow]) -> LimitRow? { rows.filter { !$0.windows.isEmpty }.min { ($0.used, $0.key) < ($1.used, $1.key) } }

    /// "hace 40 min", if the reading is older than what the watchman usually takes.
    func age(now: Double = Date().timeIntervalSince1970) -> String? {
        guard let checked, now - checked > 30 * 60 else { return nil }
        return L("hace \(fmtSpan(Int(now - checked)))")
    }

    // MARK: closing an alert

    /// What a limit alert was about: "limit-<account>-five_hour", or "…-de5horas" and "…-semanal" in older rows.
    static func window(of kind: String) -> (account: String, window: String)? {
        guard kind.hasPrefix("limit-") else { return nil }
        for (end, name) in [("-five_hour", "five_hour"), ("-seven_day", "seven_day"), ("-de5horas", "five_hour"), ("-semanal", "seven_day")] where kind.hasSuffix(end) {
            return (String(kind.dropFirst("limit-".count).dropLast(end.count)), name)
        }
        return nil
    }

    /// The window of that alert started over: nobody writes a row to say it, and the time and the last reading are enough.
    static func isOver(_ kind: String, since ts: Double, _ l: Limits?, warn: Int = LimitResets.full, now: Double = Date().timeIntervalSince1970) -> Bool {
        guard let (account, name) = window(of: kind), let length = windows.first(where: { $0.0 == name })?.1 else { return false }
        if now >= ts + length { return true }                              // whichever it was, it has ended
        guard let w = l?.accounts?[account]?.windows?[name] else { return false }
        if let r = w.resets_at, r > ts, r <= now || r - length > ts { return true }     // it ended, or this is already the next one
        return (l?.checked ?? 0) > ts && w.used_pct < warn && w.eta == nil // a later reading says that there is room, and that it lasts
    }
}

// MARK: - It has room again

/// Which windows that were running out are about to start over. Each one is told once, by the clock.
struct LimitResets {
    static let full = 90
    struct Reset: Equatable { let account: String, window: String, at: Double; var topic: String { "limit-\(account)-\(window)" } }
    private var pending: [String: Reset] = [:]
    private var told: [String: Double] = [:]
    var next: Double? { pending.values.map(\.at).min() }

    mutating func read(_ l: Limits?, now: Double) {
        for (k, a) in l?.accounts ?? [:] where a.same_as == nil {
            for (name, w) in a.windows ?? [:] {
                let r = Reset(account: k, window: name, at: w.resets_at ?? 0)
                // its time came while the Mac slept: the new reading must not make it be forgotten
                if let p = pending[r.topic], p.at <= now { continue }
                // the same window can come with a few seconds of difference
                guard r.at > now, abs(r.at - (told[r.topic] ?? 0)) > 1800 else { continue }
                pending[r.topic] = w.used_pct >= Self.full ? r : nil
            }
        }
    }

    /// The ones whose time came, except in accounts that are still stopped by their other window.
    mutating func due(_ l: Limits?, now: Double) -> [Reset] {
        let out = pending.values.filter { $0.at <= now }.sorted { ($0.at, $0.account) < ($1.at, $1.account) }
        for r in out { pending[r.topic] = nil; told[r.topic] = r.at }
        return out.filter { r in
            !(l?.accounts?[r.account]?.windows ?? [:]).contains { $0.key != r.window && $0.value.used_pct >= 100 && ($0.value.resets_at ?? .infinity) > now }
        }
    }
}

@MainActor
final class LimitWatch {
    static let shared = LimitWatch()
    private var resets = LimitResets()
    private var timer: DispatchSourceTimer?, armed: Double?
    private var limits: Limits?
    var margin = 15.0                    // the clock of the server is not this one

    func read(_ l: Limits?) {
        limits = l
        resets.read(l, now: Date().timeIntervalSince1970)
        arm()
    }

    /// By the clock on the wall: a Mac that slept through it is told on waking up.
    private func arm() {
        guard resets.next != armed else { return }
        timer?.cancel()
        (timer, armed) = (nil, resets.next)
        guard let armed else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(wallDeadline: .now() + max(0, armed + margin - Date().timeIntervalSince1970), leeway: .seconds(1))
        t.setEventHandler { MainActor.assumeIsolated { LimitWatch.shared.fire() } }
        t.resume()
        timer = t
    }

    private func fire() {
        armed = nil
        resets.due(limits, now: Date().timeIntervalSince1970).forEach { IslandController.shared.roomAgain($0, limits) }
        arm()
    }
}

extension IslandController {
    /// Worded like the alert of the watchman that it answers to, and in the same places.
    func roomAgain(_ r: LimitResets.Reset, _ l: Limits?) {
        let names = Set(l?.names(r.account) ?? [r.account]), mine = model.ordered.filter { names.contains($0.account) }
        let p = IslandPeek(icon: "person.crop.circle.badge.checkmark", color: .green, title: L("Cuenta \(r.account): ya tiene cupo"), detail: Self.roomText(r, mine),
                           button: mine.count == 1 ? L("Ir") : L("Ver"), note: r.topic, stillTrue: {
            // by the time it shows, it could be running out again
            (Store.shared.full?.agents.limits?.accounts?[r.account]?.windows?[r.window]?.usedNow ?? 0) < LimitResets.full
        }) { [weak self] in
            if mine.count == 1 { self?.visit(mine[0]) } else { _ = self?.openByVoice(mine.isEmpty ? .limits : .sessions) }
        }
        // in a pomodoro or a call it waits with the rest
        if Self.quiet() || hushed && !hush { if unseen != nil { AlertCenter.shared.tell(p, quietly: true) } }
        else if showsAlerts { show(p, seconds: 12) } else { unseen?(p) }
    }

    static func roomText(_ r: LimitResets.Reset, _ mine: [LiveSession]) -> String {
        let what = r.window == "five_hour" ? L("Se reinició la ventana de 5 h") : L("Se reinició el límite semanal")
        guard !mine.isEmpty else { return what }
        // the names first: if it does not fit, what is cut is the reason
        return mine.prefix(3).map(\.label).joined(separator: ", ") + (mine.count > 3 ? L(" y \(mine.count - 3) más") : "") + " · " + what
    }
}

// MARK: - The page

/// Every account with what is left of it, to choose where to go on.
struct LimitsPage: View {
    static let row: CGFloat = 36, head: CGFloat = 16, maxRows = 5
    @MainActor static var height: CGFloat { head + CGFloat(max(1, min(maxRows, Store.shared.full?.agents.limits?.rows([]).count ?? 0))) * row }
    let model: IslandModel
    let controller: IslandController
    @ObservedObject var store: Store

    var body: some View {
        let l = store.full?.agents.limits, rows = l?.rows(model.sessions) ?? [], best = rows.count > 1 ? Limits.roomiest(rows)?.key : nil
        PageHeader(L("Cuentas de IA") + (l?.age().map { L(" · dato de \($0)") } ?? ""), controller, more: L("Ver todo"), .accounts)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Text("5 horas").frame(width: Self.cell, alignment: .leading)
                Text("Semana").frame(width: Self.cell, alignment: .leading)
            }
            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).frame(height: Self.head).accessibilityHidden(true)
            if rows.isEmpty { Text("Todavía no hay datos de límites").foregroundStyle(.white.opacity(0.5)).frame(height: Self.row) }
            if rows.count > Self.maxRows { ScrollView { list(rows, best) } } else { list(rows, best) }
        }
        Spacer(minLength: 0)
    }

    private static let cell: CGFloat = 148

    private func list(_ rows: [LimitRow], _ best: String?) -> some View {
        VStack(spacing: 0) { ForEach(rows) { r in line(r, best: r.key == best).frame(height: Self.row) } }
    }

    private func line(_ r: LimitRow, best: Bool) -> some View {
        let id = store.identity(r.key)
        let open = r.sessions == 1 ? L("1 sesión") : (r.sessions > 1 ? L("\(r.sessions) sesiones") : L("sin sesiones"))
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                ProviderBadge(isCodex: id.isCodex, size: 18).frame(width: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(id.name).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(open).foregroundStyle(.white.opacity(0.6))
                        if best { Text("· más margen").foregroundStyle(.green) }
                    }
                    .font(.system(size: 11)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if r.windows.isEmpty {
                Text(r.status == "expired" ? L("Su sesión venció: inicia sesión en Macman") : L("Sin datos de su límite")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                    .frame(width: 2 * Self.cell + 12, alignment: .leading)
            } else {
                ForEach(Limits.windows, id: \.0) { name, _ in cell(r.windows.first { $0.key == name }).frame(width: Self.cell, alignment: .leading) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(id.name + ", " + open + (best ? ", " + L("la que tiene más margen") : "") + ". " + (r.windows.isEmpty ? L("Sin datos de su límite") : r.windows.map(Self.spoken).joined(separator: ". ")))
    }

    static func spoken(_ w: LimitRow.Window) -> String {
        (w.key == "five_hour" ? L("5 horas") : L("Semana")) + ": " + L("\(w.used)% usado") + (w.next.map { ", " + $0.text() } ?? "")
    }

    @ViewBuilder private func cell(_ w: LimitRow.Window?) -> some View {
        if let w {
            let level = LimitRow.level(w.used), color = level == .ok ? Color.white : level.color
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Capsule().fill(.white.opacity(0.12)).frame(width: 74, height: 3)
                        .overlay(alignment: .leading) { Capsule().fill(level == .ok ? Color.white.opacity(0.55) : color).frame(width: max(3, 74 * Double(w.used) / 100), height: 3) }
                    Text(verbatim: "\(w.used)%").font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                    if level != .ok { LevelDot(level: level, size: 8) }
                }
                Text(w.next?.text() ?? (w.used == 0 ? L("sin usar") : L("sin fecha"))).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.85)
            }
        } else { Color.clear }
    }
}
