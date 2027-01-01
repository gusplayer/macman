import SwiftUI

// Choosing what shows, and in which order, by dragging. Everything can also be done without
// dragging: a click adds, the cross removes, and the context menu (VoiceOver's actions) moves.

/// `item` moved to a zone (nil: hidden), over `target` or at its end. Dropped on something in a full
/// zone, it takes its place. nil: nothing changes.
func boardMove<T: Hashable>(_ item: T, to zone: Int?, over target: T? = nil, in zones: [[T]], max: Int) -> [[T]]? {
    if item == target { return nil }
    var z = zones
    let from = z.firstIndex { $0.contains(item) }, at = from.flatMap { z[$0].firstIndex(of: item) }
    if let from, let at { z[from].remove(at: at) }
    if let zone {
        let i = target.flatMap { z[zone].firstIndex(of: $0) }
        if z[zone].count >= max {
            guard let i, let target else { return nil }
            z[zone][i] = item
            if let from, let at { z[from].insert(target, at: at) }        // swapped with the other side
        } else if let i {
            z[zone].insert(item, at: from == zone && at! <= i ? i + 1 : i)     // moving right: after it
        } else { z[zone].append(item) }
    }
    return z == zones ? nil : z
}

struct ChipBoard<T: Hashable & Identifiable & RawRepresentable>: View where T.RawValue == String {
    let kind: String                      // a chip is only accepted by its own board
    let names: [String]                   // one per zone
    let zones: [[T]]
    let all: [T]
    let max: Int
    let title: (T) -> String
    let set: ([[T]]) -> Void
    @State private var over: String?

    var body: some View {
        ForEach(Array(names.enumerated()), id: \.offset) { i, name in zone(name, zones[i], i) }
        zone(L("Sin mostrar"), all.filter { t in !zones.contains { $0.contains(t) } }, nil)
    }

    private func zone(_ name: String, _ items: [T], _ i: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.callout.weight(.medium))
                Spacer()
                if i != nil { Text("\(items.count) de \(max)").font(.caption).foregroundStyle(.secondary) }
            }
            ChipFlow {
                ForEach(items) { chip($0, i) }
                if items.isEmpty { Text(i == nil ? "Todo está a la vista" : "Arrastra aquí").font(.callout).foregroundStyle(.tertiary).padding(.vertical, 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(Color.accentColor.opacity(over == "zone\(i ?? -1)" ? 0.15 : 0), in: .rect(cornerRadius: DS.Radius.row))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { s, _ in drop(s, i, nil) } isTargeted: { target("zone\(i ?? -1)", $0) }
    }

    private func chip(_ t: T, _ i: Int?) -> some View {
        HStack(spacing: 5) {
            Text(title(t)).lineLimit(1)
            if i != nil {
                Button { move(t, to: nil) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).padding(3).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("No mostrar").accessibilityLabel("No mostrar \(title(t))")
            } else {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .font(.callout)
        .padding(.leading, 10).padding(.trailing, i == nil ? 10 : 6).padding(.vertical, 4)
        .background(over == t.rawValue ? Color.accentColor.opacity(0.35) : Color.primary.opacity(i == nil ? 0.05 : 0.12), in: .capsule)
        .contentShape(Capsule())
        .onTapGesture { if i == nil { add(t) } }
        .help(i == nil ? (freeZone == nil ? "Está lleno: arrástralo encima del que quieras cambiar" : "Clic para mostrarlo, o arrástralo") : "Arrastra para cambiar el orden")
        .draggable(kind + ":" + t.rawValue)
        .dropDestination(for: String.self) { s, _ in drop(s, i, t) } isTargeted: { target(t.rawValue, $0) }
        .contextMenu {
            ForEach(Array(names.enumerated()), id: \.offset) { n, name in
                if n != i { Button("Mover a «\(name)»") { move(t, to: n) }.disabled(zones[n].count >= max) }
            }
            if let i, let at = zones[i].firstIndex(of: t) {
                if at > 0 { Button("Antes") { move(t, to: i, over: zones[i][at - 1]) } }
                if at < zones[i].count - 1 { Button("Después") { move(t, to: i, over: zones[i][at + 1]) } }
                Button("No mostrar") { move(t, to: nil) }
            }
        }
        .accessibilityAddTraits(i == nil ? .isButton : [])
    }

    /// The emptiest zone with room.
    private var freeZone: Int? { zones.indices.filter { zones[$0].count < max }.min { zones[$0].count < zones[$1].count } }
    private func add(_ t: T) { if let z = freeZone { move(t, to: z) } }

    private func target(_ id: String, _ on: Bool) { if on { over = id } else if over == id { over = nil } }

    private func drop(_ s: [String], _ zone: Int?, _ t: T?) -> Bool {
        over = nil
        guard let s = s.first, s.hasPrefix(kind + ":"), let item = T(rawValue: String(s.dropFirst(kind.count + 1))) else { return false }
        return move(item, to: zone, over: zone == nil ? nil : t)
    }

    @discardableResult private func move(_ t: T, to zone: Int?, over other: T? = nil) -> Bool {
        guard let z = boardMove(t, to: zone, over: other, in: zones, max: max) else { return false }
        withAnimation(.snappy(duration: 0.2)) { set(z) }
        return true
    }
}

/// Chips in rows, as many as fit in each.
struct ChipFlow: SwiftUI.Layout {
    var gap: CGFloat = 6

    private func place(_ width: CGFloat, _ views: Subviews) -> (points: [CGPoint], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0, out: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + gap; line = 0 }
            out.append(CGPoint(x: x, y: y))
            x += s.width + gap; line = Swift.max(line, s.height); widest = Swift.max(widest, x - gap)
        }
        return (out, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(b.width, subviews).points) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
}

/// The closed island as it will look, with today's real figures.
struct IslandPreview: View {
    let prefs: IslandPrefs
    var body: some View {
        let m = IslandModel(), notch = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 } ? CGFloat(185) : 0
        let _ = { m.prefs = prefs; m.sessions = IslandController.shared.model.sessions; m.done = IslandController.shared.model.done }()
        HStack(spacing: 0) {
            if prefs.simple { SimpleBar(model: m) } else {
                WingSide(items: prefs.left, model: m)
                Spacer(minLength: 0)
                WingSide(items: prefs.right, model: m)
            }
        }
        .padding(.horizontal, IslandMetrics.edge + IslandMetrics.ear)
        .frame(width: IslandMetrics.closedWidth(m, notch: notch) + 2 * IslandMetrics.ear, height: notch > 0 ? 32 : 26)
        .background(IslandShape(bottom: 10).fill(.black))
        .environment(\.colorScheme, .dark)        // as the real one, whatever the theme
        .foregroundStyle(.white).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
        .frame(maxWidth: .infinity).padding(.bottom, 22)
        .background(LinearGradient(colors: [.blue.opacity(0.45), .purple.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(.rect(cornerRadius: DS.Radius.row))
        .accessibilityElement(children: .combine).accessibilityLabel("Vista previa de la isla cerrada")
    }
}
