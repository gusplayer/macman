import Charts
import SwiftUI

// The user's own time at the Mac (bin/activity.py): keyboard, mouse or trackpad in use. What the
// agents do alone does not count.

struct ActiveTime: Decodable {
    struct Day: Decodable, Identifiable {
        let day: String; let secs: Int; let first: Double?; let last: Double?; let spans: [[Double]]
        var id: String { day }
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
