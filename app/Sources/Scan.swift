import SwiftUI

// The scan: what to improve on this Mac, worst first, each with its button. It only looks
// (bin/checkup.py, ~10 s); the weekly Smart Care is the one that also cleans.

struct ScanResult: Decodable {
    let items: [AdviceItem]; let good: [String]; let missing: [String]; let plan: CleanPlan?
    var title: String { items.isEmpty ? L("Todo en orden") : (items.count == 1 ? L("1 cosa que mejorar") : L("\(items.count) cosas que mejorar")) }
    /// What could not be read is said, never taken as good.
    var note: String {
        [good.isEmpty ? nil : L("Bien: ") + good.joined(separator: ", ").lowercased() + ".", missing.isEmpty ? nil : L("No pude revisar: ") + missing.joined(separator: ", ") + "."]
            .compactMap { $0 }.joined(separator: " ")
    }
}

@MainActor @Observable
final class ScanStore {
    static let shared = ScanStore()
    private(set) var result: ScanResult?
    private(set) var at = Date.distantPast
    private(set) var running = false
    private(set) var error: String?
    @ObservationIgnored var finished: (ScanResult) -> Void = { _ in }

    /// One at a time, whoever asks.
    func run() {
        guard !running else { return }
        running = true
        error = nil
        let root = Paths.root
        Task {
            let data = await Task.detached { Store.run(root, ["checkup"]) }.value
            running = false
            guard Store.errorMessage(data) == nil, let data, let r = try? JSONDecoder().decode(ScanResult.self, from: data) else {
                error = L("No pude terminar el escaneo. ") + (Store.errorMessage(data) ?? "")
                return
            }
            set(r)
            finished(r)
        }
    }

    func set(_ r: ScanResult, at now: Date = Date()) {
        (result, at) = (r, now)
        if let p = r.plan { CleanEstimate.shared.set(p) }       // the island's button already knows how much
    }

    /// Opening it again soon shows the same one; an old one is made again.
    func refresh(olderThan seconds: Double = 600) { if Date().timeIntervalSince(at) > seconds { run() } }
}

extension AdviceItem {
    var level: Level { severity == "high" ? .danger : (severity == "medium" ? .busy : .ok) }
    var symbol: String { level == .ok ? "lightbulb.fill" : level.symbol }
    var color: Color { level == .ok ? .yellow : level.color }
    var question: String { L("Ayúdame con esto paso a paso, en lenguaje simple: «\(title). \(text)»") }
    /// The word on the island's button.
    var verb: String {
        switch action {
        case "clean": return L("Liberar")
        case "close-idle": return L("Cerrar…")
        case "stop": return L("Detener…")
        case "open": return L("Ver")
        default: return L("Ayúdame")
        }
    }
}

/// On the island.
struct ScanPage: View {
    let controller: IslandController
    private var scan: ScanStore { .shared }

    var body: some View {
        PageHeader(scan.running ? L("Escaneando este Mac…") : (scan.result?.title ?? L("Escaneo")), controller, more: L("Abrir en Macman"), .home)
        VStack(spacing: 0) {
            if scan.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).frame(width: 22)
                    Text("Disco, memoria, sesiones de IA, seguridad y proyectos. Unos 10 s.").foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    Spacer()
                }
                .frame(height: IslandMetrics.row)
                note(L("Solo mira: no borra ni cierra nada."))
            } else if let e = scan.error {
                note(e, .orange)
            } else if let r = scan.result {
                ForEach(r.items.prefix(IslandMetrics.scanRows)) { i in row(i) }
                note(r.items.count > IslandMetrics.scanRows ? L("\(r.items.count - IslandMetrics.scanRows) más en Macman. \(r.note)") : r.note)
            }
        }
        Spacer(minLength: 0)
    }

    private func note(_ t: String, _ color: Color = .white.opacity(0.6)) -> some View {
        Text(t).font(.system(size: 11)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 30).frame(height: IslandMetrics.row)
    }

    private func row(_ i: AdviceItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: i.symbol).font(.system(size: 12)).foregroundStyle(i.color).frame(width: 22).accessibilityLabel(["Mejora", "Importante", "Urgente"][i.level.rawValue])
            Text(i.title).lineLimit(1)
            Spacer(minLength: 6)
            if let m = i.impact { Text(m).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).fixedSize() }
            IslandButton(i.verb) { controller.solve(i) }.fixedSize().accessibilityLabel("\(i.verb): \(i.title)")
        }
        .frame(height: IslandMetrics.row)
        .help(i.text)
    }
}

/// On the summary of the app: the button, and what it found with the text of each thing.
struct ScanCard: View {
    private var scan: ScanStore { .shared }
    var body: some View {
        Card {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "stethoscope").font(.title).foregroundStyle(.blue).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(scan.running ? L("Escaneando este Mac…") : (scan.result?.title ?? L("Escanear este Mac"))).font(.headline)
                    Text(scan.running || scan.result == nil ? "Disco, memoria, sesiones de IA, seguridad y proyectos. Solo mira: no borra ni cierra nada."
                         : "Escaneado \(relative(scan.at.timeIntervalSince1970)). No se cambió nada.")
                        .font(DS.Typo.meta).foregroundStyle(.secondary)
                }
                Spacer(minLength: DS.Space.s)
                if scan.running { ProgressView().controlSize(.small) }
                if scan.result == nil { Button("Escanear") { scan.run() }.buttonStyle(.borderedProminent).disabled(scan.running) }
                else { Button("Volver a escanear") { scan.run() }.disabled(scan.running) }
            }
            if let e = scan.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
            if let r = scan.result {
                ForEach(r.items) { i in Divider(); AdviceRow(item: i) }
                if !r.note.isEmpty { Divider(); Text(r.note).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}
