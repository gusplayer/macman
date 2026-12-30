import SwiftUI

// "Seguridad": the audit from bin/security.py in plain language, grouped by area, worst first.

struct Finding: Decodable, Identifiable {
    let category: String; let severity: String; let title: String; let detail: String; let fix: String
    var id: String { category + severity + title }
}
struct Audit: Decodable { let findings: [Finding]; let counts: [String: Int] }

let severityStyle: [String: (label: String, color: Color, icon: String)] = [
    "high": (L("Alto"), .red, "exclamationmark.octagon.fill"),
    "medium": (L("Medio"), .orange, "exclamationmark.triangle.fill"),
    "low": (L("Bajo"), .teal, "info.circle.fill"),
    "info": (L("Info"), .gray, "info.circle"),
    "ok": (L("Bien"), .green, "checkmark.shield.fill"),
]

let categoryIcons: [String: String] = [
    "Sistema": "lock.shield", "Arranque automático": "power", "Red": "network",
    "Secretos": "key.fill", "Agentes de IA": "sparkles",
]

struct SecurityView: View {
    @EnvironmentObject var store: Store
    /// The last audit, for when the user comes back: it takes ~2 s and changes slowly.
    private static var kept: (audit: Audit, at: Date)?
    @State private var audit: Audit? = SecurityView.kept?.audit
    @State private var error: String?
    @State private var loading = false
    @State private var showInfo = false
    @State private var open: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let a = audit {
                summary(a)
                let cats = ["Secretos", "Agentes de IA", "Red", "Arranque automático", "Sistema"]
                ForEach(cats, id: \.self) { cat in
                    let rows = a.findings.filter { $0.category == cat && (showInfo || $0.severity != "info") }
                    if !rows.isEmpty { categoryBlock(cat, rows) }
                }
                Toggle("Mostrar también lo informativo", isOn: $showInfo).toggleStyle(.switch).controlSize(.small)
                Text("La auditoría solo lee: no cambia nada ni muestra valores de claves (de los .env mira solo los nombres de las variables).")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error { LoadFailed(message: error) { Task { await load() } } } else {
                LoadingSkeleton(title: L("Revisando la seguridad del Mac"))
            }
        }
        .task { if Date().timeIntervalSince(Self.kept?.at ?? .distantPast) > 600 { await load() } }
        .toolbar {
            ToolbarItem { Button { Task { await load() } } label: { Label("Volver a revisar", systemImage: "arrow.clockwise") }.disabled(loading) }
        }
    }

    private func load() async {
        loading = true
        let r = await Store.read(Audit.self, ["security"])
        loading = false
        error = nil
        switch r {
        case .success(let a): audit = a; Self.kept = (a, Date())      // no animation: fading the whole list in took ~1 s of CPU
        case .failure(let e): error = e.message
        }
    }

    private func summary(_ a: Audit) -> some View {
        let high = a.counts["high"] ?? 0, med = a.counts["medium"] ?? 0
        let level: Level = high > 0 ? .danger : (med > 0 ? .busy : .ok)
        return HStack(alignment: .top, spacing: 16) {
            Image(systemName: high > 0 ? "exclamationmark.shield.fill" : (med > 0 ? "shield.lefthalf.filled" : "checkmark.shield.fill"))
                .font(.system(size: 40)).foregroundStyle(level.color)
            VStack(alignment: .leading, spacing: 6) {
                Text(high > 0 ? "Hay \(high) riesgos importantes" : (med > 0 ? "Algunas cosas por mejorar" : "Todo en orden"))
                    .font(.title2.weight(.semibold))
                HStack(spacing: 14) {
                    ForEach(["high", "medium", "low", "ok"], id: \.self) { k in
                        let st = severityStyle[k]!
                        Label("\(a.counts[k] ?? 0) \(st.label.lowercased())", systemImage: st.icon).foregroundStyle(st.color)
                    }
                }
                .font(.callout)
            }
            Spacer()
        }
        .padding(18)
        .background(level.color.opacity(0.10), in: .rect(cornerRadius: DS.Radius.banner))
    }

    private func categoryBlock(_ cat: String, _ rows: [Finding]) -> some View {
        let worst = rows.first.map { severityStyle[$0.severity]!.color } ?? .gray
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: categoryIcons[cat] ?? "circle").foregroundStyle(worst)
                Text(L10n.text(cat)).font(.subheadline.weight(.semibold))
                Text("\(rows.count)").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(rows) { f in
                    FindingRow(f: f, expanded: open.contains(f.id)) {
                        withAnimation(.snappy) { if open.contains(f.id) { open.remove(f.id) } else { open.insert(f.id) } }
                    }
                    if f.id != rows.last?.id { Divider().padding(.leading, 40) }
                }
            }
            .background(.background.secondary, in: .rect(cornerRadius: 12))
        }
    }
}

struct FindingRow: View {
    let f: Finding
    let expanded: Bool
    let toggle: () -> Void
    @State private var copied = false

    var body: some View {
        let st = severityStyle[f.severity] ?? ("?", .gray, "circle")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: st.icon).foregroundStyle(st.color).frame(width: 20)
                Text(f.title).font(.callout).lineLimit(expanded ? nil : 1)
                Spacer()
                Chip(text: st.label, color: st.color)
                if !f.detail.isEmpty || !f.fix.isEmpty {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if !f.detail.isEmpty { Text(f.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    if !f.fix.isEmpty {
                        HStack(alignment: .top) {
                            Label(f.fix, systemImage: "wrench.and.screwdriver").fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(copied ? "Copiado" : "Copiar") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(f.fix, forType: .string)
                                copied = true
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .font(.callout)
                .padding(.leading, 30)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}
