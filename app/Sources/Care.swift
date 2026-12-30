import SwiftUI

// Smart Care in the app: card on the summary (last run, headline, run now) and the full report.

struct CareReport: Decodable {
    struct AI: Decodable {
        struct Sleeping: Decodable { let project: String; let account: String; let idle_h: Int; let mem_mb: Int }
        let sessions: Int; let sleeping: [Sleeping]
    }
    struct Projects: Decodable { let total: Int; let unused: [String]; let regenerable_idle_mb: Int }
    struct DBs: Decodable { let postgres_total: Int; let test_like: Int; let test_like_mb: Int }
    struct Sec: Decodable { let counts: [String: Int]; let top: [String] }
    let date: String
    let freed_mb: Int?
    let disk_before_gb: Double
    let disk_after_gb: Double
    let ai: AI?
    let projects: Projects?
    let databases: DBs?
    let security: Sec?
    let advice: [String]?
    let crashes_7d: Int?
}

@MainActor
final class CareStore: ObservableObject {
    @Published var latest: CareReport?
    @Published var running = false
    @Published var markdown = ""

    func load(root: String) async {
        let data = await Task.detached { Store.run(root, ["care-latest"]) }.value
        if let data { latest = try? JSONDecoder().decode(CareReport.self, from: data) }
        let dir = NSHomeDirectory() + "/Library/Application Support/mac-care/reports"
        if let md = (try? FileManager.default.contentsOfDirectory(atPath: dir))?.filter({ $0.hasSuffix(".md") }).sorted().last {
            markdown = (try? String(contentsOfFile: dir + "/" + md, encoding: .utf8)) ?? ""
        }
    }

    func run(root: String) async {
        running = true
        let data = await Task.detached { Store.run(root, ["care-run"]) }.value
        running = false
        if let e = Store.errorMessage(data) { Store.shared.notice = Store.Notice(text: L("Smart Care no terminó: \(e)"), ok: false) }
        await load(root: root)
    }
}

struct SmartCareCard: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var care: CareStore
    @ObservedObject private var router = Router.shared

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: DS.Space.m) {
                Image(systemName: "sparkles.rectangle.stack.fill").font(.title).foregroundStyle(.purple)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Smart Care").font(.headline)
                    Text(care.latest.map { "Revisión semanal · la última \(friendlyDate($0.date))" } ?? "Revisión semanal, sola")
                        .font(DS.Typo.meta).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: DS.Space.s)
                if care.running { ProgressView().controlSize(.small) }
                if care.latest != nil { Button("Ver informe") { router.showReport = true } }
                // the button says it when it also deletes
                Button(care.running ? "Revisando…" : (Prefs.careAutoClean ? "Limpiar y revisar" : "Revisar ahora")) { Task { await care.run(root: store.root) } }
                    .disabled(care.running)
            }
            if let r = care.latest {
                StatRow {
                    Stat(value: fmtDisk(mb: r.freed_mb ?? 0), label: L("liberado"))
                    Stat(value: "\(r.ai?.sleeping.count ?? 0)", label: L("sesiones dormidas"), color: (r.ai?.sleeping.count ?? 0) > 0 ? .orange : .primary)
                    Stat(value: "\(r.security?.counts["high"] ?? 0)", label: L("cosas que revisar"), color: (r.security?.counts["high"] ?? 0) > 0 ? .orange : .primary)
                    Stat(value: "\(r.projects?.unused.count ?? 0)", label: L("proyectos sin uso"))
                    Stat(value: "\(r.crashes_7d ?? 0)", label: L("bloqueos en 7 días"), color: (r.crashes_7d ?? 0) > 0 ? .red : .primary)
                }
                .padding(.top, DS.Space.xs)
            } else {
                Text(Prefs.careAutoClean ? "Limpia lo que se regenera solo, revisa el Mac completo y te deja un informe. Corre sola una vez por semana."
                     : "Revisa el Mac completo y te deja un informe. Corre sola una vez por semana.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await care.load(root: store.root) }
        .onReceive(NotificationCenter.default.publisher(for: .smartCareFinished)) { _ in Task { await care.load(root: store.root) } }
    }

    private func friendlyDate(_ iso: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let d = f.date(from: iso) else { return iso }
        return relative(d.timeIntervalSince1970)
    }
}

/// Renders the Markdown report (headings, bullets, numbered items, bold) without a web view.
struct ReportSheet: View {
    @EnvironmentObject var care: CareStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(care.markdown.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, raw in
                    line(String(raw))
                }
            }
            .padding(.horizontal, DS.Space.xl).padding(.vertical, DS.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .floatingBar(.top) {
            HStack {
                Text("Informe de Smart Care").font(.title2.weight(.semibold))
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(DS.Space.xl)
        }
        .buttonBorderShape(.capsule)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 480, idealHeight: 640)
        .task { await care.load(root: Paths.root) }   // the weekly run may have written a newer one
    }

    @ViewBuilder private func line(_ l: String) -> some View {
        if l.hasPrefix("# ") {
            EmptyView()
        } else if l.hasPrefix("## ") {
            Text(l.dropFirst(3)).font(.headline).padding(.top, 10)
        } else if l.hasPrefix("- ") || l.hasPrefix("  - ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(inline(l.trimmingCharacters(in: .whitespaces).dropFirst(2))).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, l.hasPrefix("  ") ? 18 : 0)
        } else if l.isEmpty {
            Spacer().frame(height: 2)
        } else {
            Text(inline(Substring(l))).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inline(_ s: Substring) -> AttributedString {
        (try? AttributedString(markdown: String(s), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(String(s))
    }
}
