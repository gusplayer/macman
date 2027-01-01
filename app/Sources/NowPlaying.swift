import AppKit
import Observation
import SwiftUI

// What is playing on this Mac, whoever plays it: Spotify, a YouTube tab, a podcast. macOS only tells
// its own programs, so a small library (app/Media/MediaBridge.m) reads it from inside the system's
// perl, in a process with no permissions that ends with the app. Titles are shown and forgotten:
// they are never written to disk, logged, or given to the assistant.

struct MediaTrack: Equatable {
    var title: String, artist: String, album = ""
    var duration = 0.0, elapsed = 0.0, rate = 1.0
    var at = Date()                  // when `elapsed` was true
    var playing = true
    var pausedAt: Date?
    var bundle = "", app = ""        // who plays it: its identifier and its name
    var next = false, previous = false, seek = false
    var artID = "", art: NSImage?

    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.artist == b.artist && a.album == b.album && a.duration == b.duration && a.elapsed == b.elapsed && a.rate == b.rate && a.at == b.at
            && a.playing == b.playing && a.pausedAt == b.pausedAt && a.bundle == b.bundle && a.next == b.next && a.previous == b.previous && a.seek == b.seek && a.art === b.art
    }

    /// A browser keeps a paused video for as long as its tab is open: after a while it is not news.
    static let keptFor: TimeInterval = 600
    func isCurrent(now: Date = Date()) -> Bool { playing || pausedAt.map { now.timeIntervalSince($0) < Self.keptFor } ?? false }

    func position(now: Date = Date()) -> Double {
        let p = max(0, elapsed + (playing ? now.timeIntervalSince(at) * rate : 0))
        return duration > 0 ? min(p, duration) : p
    }

    var detail: String { [artist, app].filter { !$0.isEmpty }.joined(separator: " · ") }

    private struct Line: Decodable {
        let playing: Bool, title: String, artist: String, duration: Double, elapsed: Double, rate: Double
        let at: Double?, album: String?, app: String, can: [String], artID: String, art: Data?
    }

    /// One line of the reader. `old`: what there was, whose picture is only sent once.
    /// nil: the line is not valid; a nil track: nothing is playing.
    static func parse(_ line: Data, after old: MediaTrack?, now: Date = Date(), name: (String) -> String = appName) -> MediaTrack?? {
        guard let l = try? JSONDecoder().decode(Line.self, from: line) else { return nil }
        guard !l.title.isEmpty else { return .some(nil) }
        var t = MediaTrack(title: l.title, artist: l.artist, album: l.album ?? "", duration: l.duration, elapsed: l.elapsed, rate: l.rate)
        let at = l.at.map { min(Date(timeIntervalSince1970: $0), now) }
        t.at = at ?? now
        t.playing = l.playing
        t.bundle = l.app
        t.app = old?.bundle == l.app ? old!.app : name(l.app)
        t.next = l.can.contains("next"); t.previous = l.can.contains("previous"); t.seek = l.can.contains("seek")
        t.artID = l.artID
        if !l.artID.isEmpty { t.art = l.art.flatMap(NSImage.init(data:)) ?? (old?.artID == l.artID ? old?.art : nil) }
        // it was playing until now, or it was already paused when Macman opened
        if !l.playing { t.pausedAt = old.map { $0.playing ? now : $0.pausedAt ?? now } ?? at ?? now }
        return t
    }

    static func appName(_ bundle: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return "" }
        let n = FileManager.default.displayName(atPath: url.path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }
}

enum MediaCommand: String { case play, pause, next, previous }

@MainActor
final class NowPlaying {
    static let shared = NowPlaying()
    private(set) var track: MediaTrack?
    var onChange: () -> Void = {}

    private let library: String
    private var proc: Process?, input: FileHandle?
    private var generation = 0, startedAt = Date.distantPast, failures = 0
    private var wanted = false

    init(library: String = (Bundle.main.privateFrameworksPath ?? "") + "/libMacmanMedia.dylib") { self.library = library }

    func run(_ on: Bool) {
        guard on != wanted else { return }
        wanted = on
        failures = 0
        if on { start() } else { stop() }
    }

    func send(_ c: MediaCommand) { write(c.rawValue) }

    /// Shown at once: the player takes a moment to say where it is.
    func seek(to seconds: Double) {
        write("seek \(seconds)")
        guard var t = track else { return }
        (t.elapsed, t.at) = (seconds, Date())
        set(t)
    }

    private func write(_ order: String) { try? input?.write(contentsOf: Data((order + "\n").utf8)) }

    /// Splits what arrives into lines. Only the pipe's own queue uses it.
    private final class Lines: @unchecked Sendable {
        private var buffer = Data()
        func add(_ chunk: Data) -> [Data] {
            buffer.append(chunk)
            var out: [Data] = []
            while let nl = buffer.firstIndex(of: 0x0A) {
                out.append(buffer.subdata(in: buffer.startIndex..<nl))
                buffer.removeSubrange(buffer.startIndex...nl)
            }
            if buffer.count > 4_000_000 { buffer = Data() }
            return out
        }
    }

    private static let loader = """
    require DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or exit 4; \
    my $f = DynaLoader::dl_find_symbol($l, "macman_media") or exit 4; \
    DynaLoader::dl_install_xsub("main::media", $f); &main::media();
    """

    private func start() {
        guard wanted, proc == nil, FileManager.default.fileExists(atPath: library) else { return }
        generation += 1
        let gen = generation, p = Process(), i = Pipe(), o = Pipe(), lines = Lines()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", Self.loader, library]
        p.environment = [:]                     // no PERL5OPT or PERL5LIB from outside
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        o.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }
            let new = lines.add(chunk)
            if !new.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.received(new, gen) } } }
        }
        p.terminationHandler = { _ in DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.ended(gen) } } }
        startedAt = Date()
        guard (try? p.run()) != nil else { return }
        proc = p; input = i.fileHandleForWriting
    }

    private func stop() {
        generation += 1
        try? input?.close()                     // it ends by itself
        proc = nil; input = nil
        set(nil)
    }

    private func received(_ lines: [Data], _ gen: Int) {
        guard gen == generation else { return }
        for l in lines { if let t = MediaTrack.parse(l, after: track) { set(t) } }
    }

    private func set(_ t: MediaTrack?) {
        guard t != track else { return }
        track = t
        onChange()
    }

    /// It should not end while it is wanted. If it keeps failing, this macOS does not allow it: the
    /// island goes on without it.
    private func ended(_ gen: Int) {
        guard gen == generation else { return }
        proc = nil; input = nil
        set(nil)
        failures = Date().timeIntervalSince(startedAt) > 60 ? 1 : failures + 1
        guard failures < 4 else { return }
        Task { try? await Task.sleep(for: .seconds(5)); if gen == generation { start() } }
    }
}

// MARK: - On the island

struct MediaArt: View {
    let track: MediaTrack
    let size: CGFloat
    var corner: CGFloat = 0.2
    var body: some View {
        ZStack {
            if let i = track.art { Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fill) }
            else {
                Color.white.opacity(0.16)
                Image(systemName: "music.note").font(.system(size: size * 0.5)).foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * corner))
        .accessibilityHidden(true)
    }
}

/// Moves while something plays.
struct MediaWave: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        ZStack {
            #if TESTING
            Image(systemName: playing ? "waveform" : "pause.fill")      // the pictures of the tests cannot draw an NSView
            #else
            if playing { WaveBars(moving: !calm).frame(width: 16, height: 14) } else { Image(systemName: "pause.fill") }
            #endif
        }
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(playing ? 0.9 : 0.6))
        .accessibilityHidden(true)
    }
}

/// Animated by the window server at a few frames per second. A SwiftUI or symbol animation draws the
/// whole island on every frame: 6 % of a core for as long as the music lasts, against nothing.
struct WaveBars: NSViewRepresentable {
    let moving: Bool
    func makeNSView(context: Context) -> Bars { Bars() }
    func updateNSView(_ v: Bars, context: Context) { v.moving = moving }

    final class Bars: NSView {
        var moving = false { didSet { if moving != oldValue { animate() } } }
        private let bars = [0.5, 1, 0.7, 0.4].map { tall in
            let l = CALayer()
            l.backgroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
            l.cornerRadius = 1.25
            l.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 14 * tall)
            return l
        }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for (i, b) in bars.enumerated() { b.position = CGPoint(x: 2 + 4 * Double(i), y: 7); layer?.addSublayer(b) }
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }       // the clicks are the island's
        override func viewDidMoveToWindow() { animate() }

        private func animate() {
            for (i, b) in bars.enumerated() {
                b.removeAllAnimations()
                guard moving, window != nil else { continue }
                let a = CABasicAnimation(keyPath: "transform.scale.y")
                a.fromValue = 0.35; a.toValue = [1.6, 1, 1.25, 1.9][i]
                a.duration = [0.55, 0.42, 0.63, 0.48][i]
                a.autoreverses = true; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
                b.add(a, forKey: "wave")
            }
        }
    }
}

/// How far it is, and the time. With `seek`, it can be moved.
struct MediaProgress: View {
    let track: MediaTrack
    var thick: CGFloat = 3
    var seek: ((Double) -> Void)?
    @State private var drag: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: track.playing ? 1 : 3600)) { t in
            let at: Double = drag ?? track.position(now: t.date)
            let time: String = fmtClock(at) + " / " + fmtClock(track.duration)
            HStack(spacing: 6) {
                GeometryReader { g in line(at, g.size.width) }.frame(height: seek == nil ? thick : 16)
                Text(verbatim: time).font(.system(size: 10)).foregroundStyle(.white.opacity(seek == nil ? 0.6 : 0.8)).fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityHidden(seek == nil)
            .accessibilityLabel(L("Avance")).accessibilityValue(time)
            .accessibilityAdjustableAction { way in seek?(min(track.duration, max(0, at + (way == .increment ? 10 : -10)))) }
        }
    }

    private func line(_ at: Double, _ width: CGFloat) -> some View {
        let done: CGFloat = max(thick, width * at / track.duration)
        let move = DragGesture(minimumDistance: 0)
            .onChanged { drag = Self.second($0.location.x, width, track.duration) }
            .onEnded { seek?(Self.second($0.location.x, width, track.duration)); drag = nil }
        return ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(seek == nil ? 0.12 : 0.22))
            Capsule().fill(.white.opacity(seek == nil ? 0.55 : 0.9)).frame(width: done)
        }
        .frame(height: thick).frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(move, including: seek == nil ? .none : .all)
    }

    static func second(_ x: CGFloat, _ width: CGFloat, _ duration: Double) -> Double { width > 0 ? min(1, max(0, x / width)) * duration : 0 }
}

/// What is playing, with its controls. The picture and the title lead to the app.
struct MediaPage: View {
    let model: IslandModel
    let controller: IslandController
    static let height: CGFloat = 92
    @Environment(\.accessibilityReduceMotion) private var calm
    private var video: IslandVideo { .shared }

    var body: some View {
        if let t = model.media { player(t) } else { Text("No suena nada").foregroundStyle(.white.opacity(0.5)).frame(maxWidth: .infinity).frame(height: Self.height) }
    }

    private func player(_ t: MediaTrack) -> some View {
        HStack(spacing: 16) {
            Button { controller.openPlayer() } label: {
                ZStack { MediaArt(track: t, size: Self.height, corner: 0.14).id(t.artID).transition(.opacity) }
                    .animation(calm ? nil : .easeInOut(duration: 0.35), value: t.artID)
                    .scaleEffect(t.playing ? 1 : 0.92)          // it steps back when it is paused
                    .animation(calm ? nil : .spring(response: 0.4, dampingFraction: 0.7), value: t.playing)
            }
            .buttonStyle(.island)
            .help(t.app.isEmpty ? t.title : L("Abrir \(t.app)"))
            .accessibilityLabel((t.playing ? L("Suena: ") : L("En pausa: ")) + t.title + (t.detail.isEmpty ? "" : ", " + t.detail) + (t.app.isEmpty ? "" : L(". Abrir \(t.app)")))
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).help(t.title)
                        Text(verbatim: video.problem ?? t.detail).font(.system(size: 11)).foregroundStyle(video.problem == nil ? .white.opacity(0.6) : .orange).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    let hangs = video.isOpen || IslandMusic.shared.isOpen
                    if video.searching { ProgressView().controlSize(.small).frame(width: 30, height: 30) }
                    else { control(hangs ? "pip.exit" : "pip.enter", hangs ? L("Quitarlo de debajo de la isla") : L("Dejarlo a la vista, bajo la isla"), true, size: 14) { controller.hang() } }
                }
                Spacer(minLength: 0)
                if t.duration > 0 { MediaProgress(track: t, thick: 4, seek: t.seek ? { NowPlaying.shared.seek(to: $0) } : nil) }
                HStack(spacing: 18) {
                    control("backward.fill", L("Anterior"), t.previous) { controller.media(.previous) }
                    Button { controller.media(t.playing ? .pause : .play) } label: {
                        Image(systemName: t.playing ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.black).contentTransition(.symbolEffect(.replace))
                            .frame(width: 32, height: 32).background(.white, in: .circle).contentShape(Circle())
                    }
                    .buttonStyle(.island).help(t.playing ? L("Pausar") : L("Reproducir")).accessibilityLabel(t.playing ? L("Pausar") : L("Reproducir"))
                    control("forward.fill", L("Siguiente"), t.next) { controller.media(.next) }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: Self.height)
    }

    private func control(_ icon: String, _ name: String, _ can: Bool, size: CGFloat = 15, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).font(.system(size: size)).frame(width: 30, height: 30).contentShape(Rectangle()) }
            .buttonStyle(.island).foregroundStyle(.white.opacity(can ? 0.9 : 0.25)).disabled(!can).help(name).accessibilityLabel(name)
    }
}

/// 3:07, 1:02:09
func fmtClock(_ seconds: Double) -> String {
    let s = Int(max(0, min(seconds, 359_999)))
    return s < 3600 ? String(format: "%d:%02d", s / 60, s % 60) : String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
}
