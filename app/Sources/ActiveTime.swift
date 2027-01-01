import Charts
import Observation
import SwiftUI

// The user's own time at the Mac (bin/activity.py): keyboard, mouse or trackpad in use. What the
// agents do alone does not count.

struct ActiveTime: Decodable {
    struct Day: Decodable, Identifiable {
        let day: String; let secs: Int; let first: Double?; let last: Double?; let spans: [[Double]]
        var id: String { day }

        /// Between two stretches. A night's sleep is not a pause.
        static let longest = 5 * 3600.0
        var pauses: [[Double]] {
            zip(spans, spans.dropFirst()).map { [$0[1], $1[0]] }.filter { $0[1] - $0[0] < Self.longest }
        }
        var pauseSecs: Int { Int(pauses.reduce(0) { $0 + $1[1] - $1[0] }) }
    }
    let on: Bool; let gap_secs: Int; let today: Day; let days: [Day]
    let total_secs: Int; let average_secs: Int
}

/// "4 h 40 min"; "12 min" under an hour.
func fmtHours(_ secs: Int) -> String {
    let m = secs / 60
    return m >= 60 ? "\(m / 60) h " + String(format: "%02d", m % 60) + " min" : "\(m) min"
}

func fmtTime(_ ts: Double) -> String {
    Date(timeIntervalSince1970: ts).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale))
}

struct ActiveTimeCard: View {
    @State private var time: ActiveTime?
    @State private var error: String?

    var body: some View {
        Card(title: L("Tu tiempo en el Mac")) {
            if let time { ActiveTimeDetail(t: time) } else if let error {
                Text(error).font(.callout).foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 160) }
        }
        .task {
            while !Task.isCancelled {
                switch await Store.read(ActiveTime.self, ["active", "14"]) {
                case .success(let t): time = t; error = nil
                case .failure(let e): if time == nil { error = e.message }
                }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

struct ActiveTimeDetail: View {
    let t: ActiveTime

    @ViewBuilder var body: some View {
        StatRow {
            figure(L("Hoy"), fmtHours(t.today.secs), t.today.first.map { L("desde las \(fmtTime($0))") })
            figure(L("Promedio por día"), fmtHours(t.average_secs), L("de los días con uso"))
            figure(L("Últimos \(t.days.count) días"), fmtHours(t.total_secs), nil)
        }
        if !t.today.spans.isEmpty { DayStrip(day: t.today) }
        Chart(t.days) { d in
            BarMark(x: .value("Día", d.day), y: .value("Horas", Double(d.secs) / 3600))
                .foregroundStyle(Color.accentColor.opacity(d.day == t.today.day ? 1 : 0.5))
                .accessibilityLabel(shortDay(d.day)).accessibilityValue(fmtHours(d.secs))
        }
        .chartXAxis {
            AxisMarks { v in
                AxisValueLabel {      // "mié" over "30": fits in a narrow window too
                    Text(shortDay(v.as(String.self) ?? "").replacingOccurrences(of: " ", with: "\n")).multilineTextAlignment(.center)
                }
            }
        }
        .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text(verbatim: "\(v.as(Int.self) ?? 0) h") } } }
        .frame(height: 150)
        Text("Cuenta teclado, ratón y trackpad en cualquier app; lo que hacen los agentes solos, no. Una pausa de más de \(t.gap_secs / 60) min se descuenta, también si estabas leyendo o en una llamada.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !t.on {
            HStack {
                Label("El registro está apagado.", systemImage: "pause.circle").font(.callout)
                Button("Ajustes") { Router.shared.settingsTab = .general; Router.shared.open(.settings) }.buttonStyle(.link)
            }
        }
    }

    private func figure(_ title: String, _ value: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(DS.Typo.metric)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Today from the first use to the last one, with its pauses.
struct DayStrip: View {
    let day: ActiveTime.Day
    var body: some View {
        if let a = day.first, let b = day.last, b > a {
            VStack(spacing: 3) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        ForEach(Array(day.spans.enumerated()), id: \.offset) { _, s in
                            Rectangle().fill(Color.accentColor)
                                .frame(width: max(2, (s[1] - s[0]) / (b - a) * g.size.width))
                                .offset(x: (s[0] - a) / (b - a) * g.size.width)
                        }
                    }
                    .clipShape(.capsule)
                }
                .frame(height: 10)
                HStack { Text(fmtTime(a)); Spacer(); Text(fmtTime(b)) }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Hoy, de \(fmtTime(a)) a \(fmtTime(b))"))
        }
    }
}

// MARK: - The island's page

/// What the island shows, read when it opens.
@MainActor @Observable
final class ActiveTimeLog {
    static let shared = ActiveTimeLog()
    private(set) var time: ActiveTime?
    private(set) var error: String?
    @ObservationIgnored private var reading = false

    func refresh() {
        #if !TESTING
        guard !reading else { return }
        reading = true
        Task {
            switch await Store.read(ActiveTime.self, ["active", String(ActiveGrid.weeks * 7)]) {
            case .success(let t): time = t; error = nil
            case .failure(let e): error = e.message
            }
            reading = false
        }
        #endif
    }

    #if TESTING
    func set(_ t: ActiveTime?) { time = t }
    #endif
}

/// Squares like GitHub's: the greener, the longer. With little history, a row per day and a square per hour,
/// filled minute by minute; with a few months of it, a square per day and a column per week. Never the weeks before the first day.
enum ActiveGrid {
    static let weeks = 26, enough = 13, rows = 7
    static let greens = [Color(red: 0.05, green: 0.27, blue: 0.16), Color(red: 0, green: 0.43, blue: 0.2), Color(red: 0.15, green: 0.65, blue: 0.25), Color(red: 0.22, green: 0.83, blue: 0.33)]
    /// A few minutes are not a day of use, as in the average.
    static let dayOfUse = 600

    /// 0: no use; 1 to 4: under 2 h, 4 h, 6 h, and more.
    static func level(day secs: Int) -> Int { secs < dayOfUse ? 0 : 1 + [2, 4, 6].filter { secs >= $0 * 3600 }.count }
    /// -1: still to come.
    static let use = greens[3], pause = Color.white.opacity(0.32)
    static func color(_ level: Int) -> Color { level < 0 ? .white.opacity(0.05) : (level == 0 ? .white.opacity(0.1) : greens[level - 1]) }

    /// From the first day of use on.
    static func recorded(_ days: [ActiveTime.Day]) -> [ActiveTime.Day] {
        let d = Array(days.drop { $0.secs < dayOfUse })
        return d.isEmpty ? Array(days.suffix(1)) : d
    }
    static func byWeek(_ days: [ActiveTime.Day]) -> Bool { recorded(days).count > (enough - 1) * 7 }

    /// A stretch of use or a pause: `from` and `to` in hours of its day (13.5 is half past one), `a` and `b` as they are.
    struct Stretch { let row: Int, from: Double, to: Double, a: Double, b: Double, pause: Bool }

    /// The last days, between the first and the last hour in use on any of them.
    struct Hours { let days: [ActiveTime.Day], first: Int, count: Int, stretches: [Stretch] }

    static func hours(_ all: [ActiveTime.Day], _ cal: Calendar = .current) -> Hours {
        func hour(_ t: Double) -> Double {
            let c = cal.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSince1970: t))
            return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
        }
        let days = recorded(Array(all.suffix(rows)))
        let list = days.enumerated().flatMap { r, d in
            (d.pauses.map { ($0, true) } + d.spans.map { ($0, false) }).compactMap { s, pause -> Stretch? in
                let from = hour(s[0]), end = hour(s[1]), to = end <= from ? 24 : end       // it ends at midnight
                return s[1] > s[0] ? Stretch(row: r, from: from, to: to, a: s[0], b: s[1], pause: pause) : nil
            }
        }
        var lo = list.map { Int($0.from) }.min() ?? 8, hi = list.map { Int($0.to.rounded(.up)) - 1 }.max() ?? 17
        if hi - lo < 9 { hi = min(23, lo + 9); lo = hi - 9 }       // a short day is not three huge squares
        return Hours(days: days, first: lo, count: hi - lo + 1, stretches: list)
    }

    /// The days in their places, week by week, with today in the last one. nil: still to come, or before the first.
    /// `weekday` is today's and `first` the one that opens the week (1 is Sunday, as in Calendar).
    static func places(_ days: [ActiveTime.Day], weekday: Int, first: Int) -> [ActiveTime.Day?] {
        let today = (weekday - first + 7) % 7, n = min(weeks, max(0, days.count - today - 1 + 6) / 7 + 1)
        var out = [ActiveTime.Day?](repeating: nil, count: n * 7)
        let last = (n - 1) * 7 + today
        for (i, d) in days.reversed().enumerated() where last - i >= 0 { out[last - i] = d }
        return out
    }
}

/// What is drawn: `levels` goes row by row; nil leaves the place empty.
struct Squares {
    var rows: Int, cols: Int, levels: [Int?]
    var rowNames: [Int: String] = [:], rowValues: [Int: String] = [:], rowNotes: [Int: String] = [:], colNames: [Int: String] = [:]
    var hours: ActiveGrid.Hours?      // what fills the squares, when each one is an hour
    var mark: Int?                    // today's square
    var strong: Int?                  // today's row
    var left: CGFloat, right: CGFloat = 0
    static let gap: CGFloat = 3, top: CGFloat = 17, tallest: CGFloat = 44

    private func step(_ s: CGSize) -> CGSize {
        CGSize(width: (s.width - left - right + Self.gap) / CGFloat(cols), height: min((s.height - Self.top + Self.gap) / CGFloat(rows), Self.tallest))
    }
    func box(_ i: Int, _ s: CGSize) -> CGRect {
        let p = step(s)
        return CGRect(x: left + CGFloat(i % cols) * p.width, y: Self.top + CGFloat(i / cols) * p.height, width: p.width - Self.gap, height: p.height - Self.gap)
    }
    func index(at p: CGPoint, _ s: CGSize) -> Int? {
        let d = step(s), x = p.x - left, y = p.y - Self.top
        guard x >= 0, y >= 0, x < CGFloat(cols) * d.width, y < CGFloat(rows) * d.height else { return nil }
        let i = Int(y / d.height) * cols + Int(x / d.width)
        return levels[i] == nil ? nil : i
    }

    /// What is under the pointer: a square, or with hours a stretch, or a whole day over its name or its total.
    enum Hit: Equatable { case square(Int), stretch(Int), day(Int) }
    func hit(_ p: CGPoint, _ s: CGSize) -> Hit? {
        guard let hours else { return index(at: p, s).map(Hit.square) }
        let d = step(s), r = Int((p.y - Self.top) / d.height), h = Double(hours.first) + (p.x - left) / d.width
        guard p.y >= Self.top, r < rows else { return nil }
        if p.x < left - Self.gap || p.x > s.width - right { return .day(r) }
        // two minutes are a pixel wide: the nearest one, use before pause
        let near = 2 / d.width
        let found = hours.stretches.indices.filter { let t = hours.stretches[$0]; return t.row == r && h >= t.from - near && h <= t.to + near }
        return (found.last { !hours.stretches[$0].pause && hours.stretches[$0].to - hours.stretches[$0].from < 2 * near }
                ?? found.first { h >= hours.stretches[$0].from && h <= hours.stretches[$0].to } ?? found.last).map(Hit.stretch)
    }

    /// The parts of the squares that a stretch fills.
    func parts(_ t: ActiveGrid.Stretch, _ s: CGSize) -> [CGRect] {
        guard let hours else { return [] }
        return (max(0, Int(t.from) - hours.first)..<max(1, min(cols, Int(t.to.rounded(.up)) - hours.first))).compactMap { c in
            let box = box(t.row * cols + c, s), h = Double(hours.first + c)
            let a = max(0, t.from - h), b = min(1, t.to - h)
            return b > a ? CGRect(x: box.minX + a * box.width, y: box.minY, width: max(1.5, (b - a) * box.width), height: box.height) : nil
        }
    }
}

struct SquaresView: View {
    let q: Squares
    @Binding var over: Squares.Hit?

    var body: some View {
        GeometryReader { geo in
            Canvas { g, size in
                func write(_ t: String, _ at: CGPoint, _ anchor: UnitPoint, _ strong: Bool = false) {
                    g.draw(Text(t).font(.system(size: 11)).foregroundStyle(.white.opacity(strong ? 1 : 0.6)), at: at, anchor: anchor)
                }
                for (c, t) in q.colNames { write(t, CGPoint(x: q.box(c, size).minX, y: 0), .topLeading) }
                for r in 0..<q.rows {
                    let box = q.box(r * q.cols, size), y = box.midY, now = q.strong == r
                    if let t = q.rowNames[r] { write(t, CGPoint(x: 0, y: y), .leading, now) }
                    let note = box.height >= 28 ? q.rowNotes[r] : nil
                    if let t = q.rowValues[r] { write(t, CGPoint(x: size.width, y: note == nil ? y : y - 7), .trailing, now) }
                    if let note { write(note, CGPoint(x: size.width, y: y + 7), .trailing) }
                }
                for (i, level) in q.levels.enumerated() {
                    guard let level else { continue }
                    let box = Path(roundedRect: q.box(i, size), cornerRadius: 3)
                    g.fill(box, with: .color(ActiveGrid.color(level)))
                    let on = over == .square(i)
                    if on || i == q.mark { g.stroke(box, with: .color(.white.opacity(on ? 1 : 0.6)), lineWidth: 1) }
                }
                if let h = q.hours {
                    // round corners for what is inside them too
                    var g = g
                    g.clip(to: Path { p in q.levels.indices.forEach { p.addRoundedRect(in: q.box($0, size), cornerSize: CGSize(width: 3, height: 3)) } })
                    for (i, t) in h.stretches.enumerated() {
                        let on = over == .stretch(i), color = t.pause ? ActiveGrid.pause : ActiveGrid.use
                        for r in q.parts(t, size) {
                            g.fill(Path(r), with: .color(color))
                            if on { g.fill(Path(r), with: .color(.white.opacity(0.45))) }
                        }
                    }
                }
            }
            .onContinuousHover { p in
                var now: Squares.Hit?
                if case .active(let at) = p { now = q.hit(at, geo.size) }
                if now != over { over = now }
            }
        }
    }
}

struct ActiveTimePage: View {
    let controller: IslandController
    static let footer: CGFloat = 22, figures: CGFloat = 34, chart: CGFloat = 122
    static var height: CGFloat { figures + chart + footer + 2 * IslandMetrics.gap }
    @State private var over: Squares.Hit?
    private var log: ActiveTimeLog { .shared }

    var body: some View {
        VStack(spacing: IslandMetrics.gap) {
            if let t = log.time { page(t) } else if let e = log.error {
                Text(e).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(3).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task { while !Task.isCancelled { log.refresh(); try? await Task.sleep(for: .seconds(60)) } }
    }

    @ViewBuilder private func page(_ t: ActiveTime) -> some View {
        let cal = Calendar.current, first = cal.firstWeekday
        let weekday = date(t.today).map { cal.component(.weekday, from: $0) } ?? first
        HStack(spacing: 8) {
            figure(L("Hoy"), t.today.secs)
            figure(pauses(t.today, L("hoy")), t.today.pauseSecs)
            figure(L("Esta semana"), t.days.suffix((weekday - first + 7) % 7 + 1).reduce(0) { $0 + $1.secs })
            figure(L("Promedio por día"), t.average_secs)
            IslandButton(L("Ver todo"), quiet: true) { controller.leave(to: .mymac) }
        }
        .frame(height: Self.figures)
        if ActiveGrid.byWeek(t.days) {
            let places = ActiveGrid.places(ActiveGrid.recorded(t.days), weekday: weekday, first: first), cols = places.count / 7
            SquaresView(q: weeks(places, t.today.day, first), over: $over)
                .accessibilityElement(children: .ignore).accessibilityLabel(L("Un cuadro por día, de las últimas \(cols) semanas"))
            footer(t, over.flatMap { hit in
                if case .square(let i) = hit, i < places.count { places[(i % cols) * 7 + i / cols].map(detail) } else { nil }
            }) {
                Text(L("Menos"))
                ForEach(0..<5, id: \.self) { swatch(ActiveGrid.color($0)) }
                Text(L("Más"))
            }
            .help(L("Cada verde: menos de 2 h, de 2 a 4, de 4 a 6 y más de 6"))
        } else {
            let h = ActiveGrid.hours(t.days)
            SquaresView(q: hours(h, t.today.day), over: $over)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("Un cuadro por hora de cada día") + ". " + h.days.map(detail).joined(separator: ", "))
            footer(t, over.flatMap { detail(h, $0) }) {
                swatch(ActiveGrid.use); Text(L("En uso")).padding(.trailing, 6)
                swatch(ActiveGrid.pause); Text(L("Pausa"))
            }
        }
    }

    private func hours(_ h: ActiveGrid.Hours, _ today: String) -> Squares {
        let now = Calendar.current.component(.hour, from: Date()), live = h.days.last?.day == today && DayFormat.read.string(from: Date()) == today
        var q = Squares(rows: h.days.count, cols: h.count, levels: [], hours: h, left: 50, right: 72)
        for (r, d) in h.days.enumerated() {
            q.rowNames[r] = shortDay(d.day); q.rowValues[r] = fmtHours(d.secs); q.rowNotes[r] = pauses(d)
            let last = live && r == h.days.count - 1
            if d.day == today { q.strong = r }
            for c in 0..<h.count {
                let hour = h.first + c
                q.levels.append(last && hour > now ? -1 : 0)
            }
        }
        let every = h.count > 18 ? 3 : (h.count > 11 ? 2 : 1)          // "10 AM" needs its room
        for c in stride(from: 0, to: h.count, by: every) { q.colNames[c] = hourName(h.first + c) }
        return q
    }

    private func weeks(_ places: [ActiveTime.Day?], _ today: String, _ first: Int) -> Squares {
        var cal = Calendar.current; cal.locale = L10n.locale
        let cols = places.count / 7
        var q = Squares(rows: 7, cols: cols, levels: [Int?](repeating: nil, count: places.count), left: 32)
        for r in [1, 3, 5] { q.rowNames[r] = cal.shortWeekdaySymbols[(first - 1 + r) % 7] }
        for (i, d) in places.enumerated() {
            guard let d else { continue }
            let at = (i % 7) * cols + i / 7
            q.levels[at] = ActiveGrid.level(day: d.secs)
            if d.day == today { q.mark = at }
            // the week in which a month begins says which one
            if i % 7 == 0, let n = Int(d.day.suffix(2)), n <= 7, let m = Int(d.day.dropFirst(5).prefix(2)) { q.colNames[i / 7] = cal.shortMonthSymbols[m - 1] }
        }
        return q
    }

    private func swatch(_ c: Color) -> some View { RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 12, height: 12) }

    private func footer(_ t: ActiveTime, _ detail: String?, @ViewBuilder _ legend: () -> some View) -> some View {
        HStack(spacing: 4) {
            if let detail {
                Text(detail).foregroundStyle(.white)
            } else if !t.on {
                Text(L("El registro está apagado.")).foregroundStyle(.white.opacity(0.6))
                IslandButton(L("Ajustes"), quiet: true) { controller.close(); Router.shared.openSettings(.general) }.padding(.leading, 4)
            } else {
                Text(L("Pausa: más de \(t.gap_secs / 60) min sin tocar nada")).foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 8)
            Group { legend() }.foregroundStyle(.white.opacity(0.6))
        }
        .font(.system(size: 11)).lineLimit(1)
        .frame(height: Self.footer)
    }

    private func date(_ d: ActiveTime.Day) -> Date? { DayFormat.read.date(from: d.day) }
    private func dayName(_ d: ActiveTime.Day) -> String {
        date(d)?.formatted(Date.FormatStyle(locale: L10n.locale).weekday(.abbreviated).day().month(.abbreviated)) ?? d.day
    }
    private func hourName(_ h: Int) -> String {
        Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date())?.formatted(Date.FormatStyle(locale: L10n.locale).hour()) ?? "\(h)"
    }

    /// "3 pausas", "1 pausa hoy".
    private func pauses(_ d: ActiveTime.Day, _ when: String = "") -> String {
        let n = d.pauses.count
        return (n == 0 ? L("Sin pausas") : (n == 1 ? L("1 pausa") : L("\(n) pausas"))) + (when.isEmpty ? "" : " " + when)
    }
    private func detail(_ d: ActiveTime.Day) -> String {
        guard d.secs > 0, let a = d.first, let b = d.last else { return dayName(d) + " · " + L("sin uso") }
        return [dayName(d), fmtHours(d.secs), fmtTime(a) + " – " + fmtTime(b), pauses(d) + (d.pauses.isEmpty ? "" : ", " + fmtHours(d.pauseSecs))].joined(separator: " · ")
    }
    private func detail(_ h: ActiveGrid.Hours, _ hit: Squares.Hit) -> String? {
        switch hit {      // the table may have changed under the pointer
        case .day(let r): return h.days.indices.contains(r) ? detail(h.days[r]) : nil
        case .stretch(let i):
            guard h.stretches.indices.contains(i) else { return nil }
            let t = h.stretches[i]
            return [dayName(h.days[t.row]), t.pause ? L("Pausa") : L("En uso"), fmtTime(t.a) + " – " + fmtTime(t.b), fmtHours(Int(t.b - t.a))].joined(separator: " · ")
        case .square: return nil
        }
    }

    private func figure(_ title: String, _ secs: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            Text(fmtHours(secs)).font(.system(size: 16, weight: .semibold, design: .rounded)).rolls(secs / 60)
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
