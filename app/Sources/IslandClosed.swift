import AppKit
import SwiftUI

// The closed island, one thing at a time: what matters most now sits around the notch, and anything else
// that is going on gets a small capsule beside it. With nothing going on, only the AI sessions. A measure
// of the Mac shows only while something is wrong with it. Whatever it shows, it opens on it.
// Settings → Isla brings back the measures of always (`IslandPrefs.simple`).

enum IslandActivity: Hashable, Identifiable {
    case sessions, pomodoro, media, mic, gauge(IslandWing)
    var id: Self { self }

    var page: IslandPage {
        switch self {
        case .sessions, .mic: return .main
        case .pomodoro: return .pomodoro
        case .media: return .music
        case .gauge: return .mac
        }
    }

    /// What is wrong with the Mac now. A disk that is low but stable is not here: it can be so for weeks.
    static func trouble(mem: Level, disk: Level, cpuBusy: Bool, lowBattery: Bool) -> (wing: IslandWing, level: Level)? {
        if disk == .danger { return (.disk, .danger) }
        if mem == .danger { return (.memory, .danger) }
        if mem > .ok { return (.memory, .busy) }
        if cpuBusy { return (.cpu, .busy) }
        return lowBattery ? (.battery, .busy) : nil
    }

    /// The first one goes around the notch: what cannot wait, who waits for the user, what the user started, and the rest.
    static func rank(trouble: (wing: IslandWing, level: Level)?, waiting: Bool, sessions: Bool, pomodoro: Bool, playing: Bool?, call: Bool) -> [IslandActivity] {
        var l: [IslandActivity] = []
        if let t = trouble, t.level == .danger { l.append(.gauge(t.wing)) }
        if waiting { l.append(.sessions) }
        if pomodoro { l.append(.pomodoro) }
        if playing == true { l.append(.media) }
        if sessions, !waiting { l.append(.sessions) }
        if call { l.append(.mic) }
        if playing == false { l.append(.media) }
        if let t = trouble, t.level != .danger { l.append(.gauge(t.wing)) }
        return l
    }
}

extension LiveStats {
    var trouble: (wing: IslandWing, level: Level)? {
        #if TESTING
        if let given { return given() }
        #endif
        return IslandActivity.trouble(mem: memLevel == .danger || memStrained ? memLevel : .ok, disk: diskLevel, cpuBusy: cpuBusy, lowBattery: battery.map { $0.pct <= 15 && !$0.charging } ?? false)
    }
}

extension IslandModel {
    var showing: [IslandActivity] {
        IslandActivity.rank(trouble: LiveStats.shared.trouble, waiting: sessions.contains(where: \.isWaiting), sessions: !sessions.isEmpty,
                            pomodoro: pomodoro != nil, playing: media?.playing, call: call != nil)
    }
}

extension IslandMetrics {
    /// Fixed for each thing, so the island does not move with every reading.
    @MainActor static func cells(_ a: IslandActivity, _ m: IslandModel) -> (left: CGFloat, right: CGFloat) {
        switch a {
        case .sessions: return (CGFloat(m.shownProviders.count) * 18 - 2, (m.count.kind == .waiting ? 15 : (m.count.kind == .busy ? 16 : 0)) + (m.count.n > 9 ? 18 : 11))
        case .pomodoro: return (16, 42)
        case .media: return (mediaCell, mediaCell)
        case .mic: return (micCell, 0)
        case .gauge: return (18, 54)
        }
    }

    @MainActor static func simpleWidth(_ m: IslandModel, notch: CGFloat) -> CGFloat {
        guard let a = m.showing.first else { return notch > 0 ? notch : 44 }
        let c = cells(a, m)
        // with a notch both sides are as wide, so it stays centred
        if notch > 0 { return notch + 2 * (max(c.left, c.right) + edge + between) }
        return max(44, c.left + (c.right > 0 ? between + c.right : 0) + 2 * edge)
    }
}

// MARK: - How each thing looks

/// Its picture.
struct ActivityLead: View {
    let what: IslandActivity
    let model: IslandModel
    var body: some View {
        switch what {
        case .sessions: SessionLogos(model: model, size: 16)
        case .pomodoro: if let p = model.pomodoro { PomodoroRing(p: p, size: 16) }
        case .media: if let t = model.media { MediaArt(track: t, size: IslandMetrics.mediaCell, corner: 0.28) }
        case .mic: if let c = model.call { MicMark(call: c) }
        case .gauge(let w): Text(GaugeReading(w, model).mood.face).font(.system(size: 14)).fixedSize()
        }
    }
}

/// Its figure.
struct ActivityTrail: View {
    let what: IslandActivity
    let model: IslandModel
    var body: some View {
        switch what {
        case .sessions: SessionCount(model: model)
        case .pomodoro: if let p = model.pomodoro { PomodoroMinutes(p: p) }
        case .media: if let t = model.media { MediaWave(playing: t.playing) }
        case .mic: EmptyView()
        case .gauge(let w):
            let g = GaugeReading(w, model)
            Text(verbatim: g.short + " " + g.value).font(.system(size: 11, weight: .semibold)).foregroundStyle(g.level.color).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

extension IslandActivity {
    @MainActor func spoken(_ m: IslandModel) -> String {
        switch self {
        case .sessions: return m.spokenCount
        case .pomodoro: return m.pomodoro.map { $0.title + ", " + L("quedan \($0.minutes()) min") + ($0.paused ? ", " + L("En pausa").lowercased() : "") } ?? ""
        case .media: return m.media.map { ($0.playing ? L("Suena: ") : L("En pausa: ")) + $0.title } ?? ""
        case .mic: return m.call.map { L("\($0.app) usa el micrófono") + ($0.muted == true ? ", " + L("silenciado") : "") } ?? ""
        case .gauge(let w): let g = GaugeReading(w, m); return "\(g.name), \(g.value), \(g.mood.words)"
        }
    }
}

/// How many sessions wait (blue), work (white), just finished (green) or are only open (dimmed).
struct SessionCount: View {
    let model: IslandModel
    var body: some View {
        let (n, kind) = model.count
        HStack(spacing: 4) {
            if kind == .waiting { Image(systemName: "bubble.left.fill").font(.system(size: 10)).foregroundStyle(Color.waits) }
            if kind == .busy { PixelRunner() }
            Text(verbatim: "\(n)").font(.system(size: 13, weight: .semibold)).foregroundStyle(model.countColor).rolls(n)
        }
        .lineLimit(1).fixedSize()
    }
}

/// The strip of the closed island, with room for the notch in the middle.
struct SimpleBar: View {
    let model: IslandModel
    var body: some View {
        let first = model.showing.first
        ZStack {
            if let a = first {
                HStack(spacing: 0) {
                    ActivityLead(what: a, model: model)
                    Spacer(minLength: 0)
                    ActivityTrail(what: a, model: model)
                }
                .id(a).transition(.pop())
                .accessibilityElement(children: .ignore).accessibilityLabel(a.spoken(model))
            } else {
                // in the black of the notch nobody sees it; on a display without one, it says all is well
                let m = Mood(.ok, load: 0, faces: model.prefs.faces)
                Text(m.face).font(.system(size: 14)).fixedSize().accessibilityLabel(L("Todo bien"))
            }
        }
        .animation(IslandMotion.page, value: first)
    }
}

// MARK: - The capsules beside it

/// They live in a window of their own, right under the island's level: the island never has to be wider than
/// what it draws around the notch, and opening it covers them.
@MainActor
final class CapsulePanel {
    static let width: CGFloat = 640, tall: CGFloat = 26
    private var panel: IslandPanel?
    private var end: Task<Void, Never>?
    var shown: Bool { panel?.isVisible == true }

    static func frame(_ geo: IslandGeometry) -> CGRect { CGRect(x: geo.screen.midX, y: geo.screen.maxY - geo.barHeight, width: min(width, geo.screen.width / 2), height: geo.barHeight) }

    func show(_ s: IslandSurface, _ controller: IslandController, on: Bool) {
        end?.cancel()
        guard on else {
            guard panel?.isVisible == true else { return }
            end = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(IslandMotion.settles))
                if !Task.isCancelled { self?.panel?.orderOut(nil) }
            }
            return
        }
        let p = panel ?? make(s, controller)
        p.alphaValue = s.panel?.alphaValue ?? 1
        p.collectionBehavior = IslandSurface.behavior(controller.model.prefs)
        let f = Self.frame(s.geo)
        if p.frame != f { p.setFrame(f, display: true) }
        if !p.isVisible { p.orderFrontRegardless() }
    }

    func close() { end?.cancel(); panel?.orderOut(nil); panel?.contentView = nil; panel = nil }

    private func make(_ s: IslandSurface, _ controller: IslandController) -> IslandPanel {
        let p = IslandPanel()
        p.level = NSWindow.Level(rawValue: p.level.rawValue - 1)
        p.allowsToolTipsWhenApplicationIsInactive = true
        let host = IslandHosting(rootView: CapsuleRow(surface: s, model: controller.model, controller: controller)), box = NSView()     // see IslandSurface.makePanel
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.frame = box.bounds
        host.autoresizingMask = [.width, .height]
        box.addSubview(host)
        p.contentView = box
        panel = p
        return p
    }
}

struct CapsuleRow: View {
    let surface: IslandSurface
    let model: IslandModel
    let controller: IslandController
    var body: some View {
        HStack(spacing: 5) {
            ForEach(surface.beside) { a in ActivityCapsule(what: a, model: model, surface: surface, controller: controller).transition(.pop(.leading)) }
        }
        // from the middle of the notch: the island pushes them as it grows
        .padding(.leading, surface.size.width / 2 + 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .monospacedDigit()
    }
}

struct ActivityCapsule: View {
    let what: IslandActivity
    let model: IslandModel
    let surface: IslandSurface
    let controller: IslandController
    @State private var hover = false

    private var alone: Bool { what == .media || what == .mic }      // its picture says it all
    var body: some View {
        Button { controller.open(what, on: surface, stay: true) } label: {
            HStack(spacing: 5) {
                ActivityLead(what: what, model: model)
                if !alone { ActivityTrail(what: what, model: model) }
            }
            .padding(.horizontal, alone ? 0 : 8)
            .frame(width: alone ? CapsulePanel.tall : nil, height: CapsulePanel.tall)
            .fixedSize()
            .background(.black, in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(.island)
        .scaleEffect(hover ? 1.08 : 1)
        .animation(IslandMotion.page, value: hover)
        .onHover { hover = $0 }
        .task(id: hover) {        // like the island itself: a pause first, it may be on its way elsewhere
            guard hover, model.prefs.hover else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled, NSEvent.pressedMouseButtons == 0 { controller.open(what, on: surface, stay: false) }
        }
        .accessibilityLabel(what.spoken(model))
    }
}
