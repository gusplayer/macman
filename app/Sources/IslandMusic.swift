import AppKit
import CoreImage
import Observation
import SwiftUI

// The song hanging from the island: Spotify, or whatever plays without a YouTube video. Everything
// that moves for as long as the music lasts (the bars, the color behind) is animated by the window
// server at a few frames per second; the app only draws when the song or the second changes. The
// movement is an ornament: hearing the sound would need the permission to record it.

@MainActor @Observable
final class IslandMusic {
    static let shared = IslandMusic()
    let hanging = HangingPanel()
    private(set) var track: MediaTrack?
    private(set) var ambient: CGImage?               // the colors of the cover
    private(set) var size = HangingSize.saved
    @ObservationIgnored private var ambientOf: NSImage?
    @ObservationIgnored private var end: Task<Void, Never>?

    var isOpen: Bool { hanging.surface != nil }

    func open(on surface: IslandSurface?) {
        guard let t = NowPlaying.shared.track, let surface else { return }
        size = HangingSize.saved
        track = t
        paint()
        hanging.open(L("Música de Macman"), on: surface, view: MusicPanelView(music: self)) { [weak self] in Self.content(self?.size ?? .small, $0) }
    }

    /// Whatever plays now. Between two songs there can be nothing for a moment.
    func follow(_ t: MediaTrack?) {
        guard isOpen else { return }
        end?.cancel()
        guard let t else {
            end = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { close() } }
            return
        }
        if t != track { track = t; paint() }
    }

    func use(_ s: HangingSize) {
        size = s
        HangingSize.saved = s
        hanging.place(animated: true)
    }

    func place() { if isOpen, !hanging.place() { close() } }

    func close() {
        end?.cancel()
        hanging.close()
        track = nil; ambient = nil; ambientOf = nil
    }

    private func paint() {
        let art = track?.art
        guard art !== ambientOf else { return }
        ambientOf = art
        guard let cg = art?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { ambient = nil; return }
        Task {
            let colors = await Task.detached { Self.colors(of: cg) }.value
            if ambientOf === art { ambient = colors }
        }
    }

    /// The cover, tiny and out of focus.
    nonisolated static func colors(of cover: CGImage) -> CGImage? {
        let n = 96
        guard let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: n, height: n)
        c.draw(cover, in: all)
        guard let small = c.makeImage() else { return nil }
        let soft = CIImage(cgImage: small).clampedToExtent().applyingGaussianBlur(sigma: 14).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5]).cropped(to: all)
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(soft, from: all)
    }

    /// The size that fits on that display: a big cover needs height.
    nonisolated static func fitting(_ s: HangingSize, _ geo: IslandGeometry) -> HangingSize {
        let room = HangingPanel.room(geo)
        return HangingSize.allCases.last { ($0 == s || height($0) < height(s)) && height($0) <= room } ?? .small
    }
    nonisolated static func height(_ s: HangingSize) -> CGFloat { s == .small ? 112 : (s == .medium ? 172 : 500) }
    nonisolated static func content(_ s: HangingSize, _ geo: IslandGeometry) -> CGSize {
        let f = fitting(s, geo)
        return CGSize(width: min(f == .small ? 372 : (f == .medium ? 480 : 392), geo.screen.width - 24), height: height(f))
    }

    #if TESTING
    func pretend(_ t: MediaTrack?, on s: IslandSurface?, size: HangingSize = .small) {
        (track, self.size) = (t, size)
        ambient = t?.art?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(Self.colors)
        hanging.pretend(s)
    }
    #endif
}

struct MusicPanelView: View {
    let music: IslandMusic
    var forced: HangingSize?             // for the pictures of the tests
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let shape = HangingShape(neck: music.hanging.neckWidth)
        ZStack(alignment: .top) {
            shape.fill(.black)
            if let t = music.track {
                ZStack {
                    if let a = music.ambient { AmbientColors(image: a, moving: t.playing && !calm) }
                    Color.black.opacity(0.5)
                }
                // black where it meets the island
                .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.06), .init(color: .black, location: 0.5)], startPoint: .top, endPoint: .bottom) }
                .clipShape(shape)
                .accessibilityHidden(true)
                VStack(spacing: 0) {
                    song(t).frame(maxWidth: .infinity, maxHeight: .infinity)
                    strip(t).frame(height: HangingPanel.strip).padding(.horizontal, 12)
                }
                .padding(.top, HangingPanel.neck)
            }
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .monospacedDigit()
    }

    @ViewBuilder private func song(_ t: MediaTrack) -> some View {
        switch forced ?? music.hanging.surface.map({ IslandMusic.fitting(music.size, $0.geo) }) ?? music.size {
        case .small:
            HStack(spacing: 14) {
                cover(t, 92)
                VStack(alignment: .leading, spacing: 0) {
                    names(t, 13, 11)
                    Spacer(minLength: 0)
                    bar(t)
                    controls(t, 30).frame(maxWidth: .infinity)
                }
            }
            .padding(.leading, 14).padding(.trailing, 16).padding(.top, 10).padding(.bottom, 6)
        case .medium:
            HStack(spacing: 18) {
                cover(t, 146)
                VStack(alignment: .leading, spacing: 0) {
                    names(t, 17, 12)
                    Spacer(minLength: 0)
                    bar(t)
                    controls(t, 40).frame(maxWidth: .infinity).padding(.top, 4)
                }
                .padding(.vertical, 4)
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 8)
        case .large:
            VStack(alignment: .leading, spacing: 0) {
                cover(t, 336).frame(maxWidth: .infinity)
                Spacer(minLength: 8)
                names(t, 17, 13)
                Spacer(minLength: 4)
                bar(t)
                controls(t, 46).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 4)
        }
    }

    private func cover(_ t: MediaTrack, _ size: CGFloat) -> some View {
        ZStack { MediaArt(track: t, size: size, corner: min(0.08, 12 / size)).id(t.artID).transition(.opacity) }
            .animation(calm ? nil : .easeInOut(duration: 0.4), value: t.artID)
            .shadow(color: .black.opacity(0.45), radius: size / 14, y: size / 40)
            .scaleEffect(t.playing ? 1 : 0.92)              // it steps back when it is paused
            .animation(calm ? nil : .spring(response: 0.45, dampingFraction: 0.7), value: t.playing)
    }

    private func names(_ t: MediaTrack, _ title: CGFloat, _ detail: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: t.title).font(.system(size: title, weight: .bold)).lineLimit(title > 15 ? 2 : 1).help(t.title)
            if !t.artist.isEmpty { Text(verbatim: t.artist).font(.system(size: detail, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1) }
            if title > 15, !t.album.isEmpty, t.album != t.title { Text(verbatim: t.album).font(.system(size: detail)).foregroundStyle(.white.opacity(0.65)).lineLimit(1) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func bar(_ t: MediaTrack) -> some View {
        if t.duration > 0 { MediaProgress(track: t, thick: 4, seek: t.seek ? { NowPlaying.shared.seek(to: $0) } : nil) }
    }

    private func controls(_ t: MediaTrack, _ size: CGFloat) -> some View {
        HStack(spacing: size * 0.5) {
            side("backward.fill", L("Anterior"), t.previous, size) { NowPlaying.shared.send(.previous) }
            Button { NowPlaying.shared.send(t.playing ? .pause : .play) } label: {
                Image(systemName: t.playing ? "pause.fill" : "play.fill").font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.black)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: size, height: size).background(.white, in: .circle).contentShape(Circle())
            }
            .buttonStyle(.plain).help(t.playing ? L("Pausar") : L("Reproducir")).accessibilityLabel(t.playing ? L("Pausar") : L("Reproducir"))
            side("forward.fill", L("Siguiente"), t.next, size) { NowPlaying.shared.send(.next) }
        }
    }

    private func side(_ icon: String, _ name: String, _ can: Bool, _ size: CGFloat, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).font(.system(size: size * 0.45)).frame(width: size, height: size).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(can ? 0.95 : 0.3)).disabled(!can).help(name).accessibilityLabel(name)
    }

    private func strip(_ t: MediaTrack) -> some View {
        HStack(spacing: 4) {
            MediaWave(playing: t.playing)
            Text(verbatim: t.app).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).padding(.leading, 4)
            Spacer(minLength: 6)
            HangingSizes(size: music.size) { music.use($0) }
            if !t.app.isEmpty { HangingIcon("arrow.up.forward.app", L("Abrir \(t.app)")) { IslandController.shared.openPlayer(t.bundle) } }
            HangingIcon("xmark", L("Quitarlo de aquí. La música sigue")) { music.close() }
        }
    }
}

/// The colors of the cover, turning slowly.
struct AmbientColors: View {
    let image: CGImage
    let moving: Bool
    var body: some View {
        #if TESTING
        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill).frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        #else
        Turning(image: image, moving: moving)
        #endif
    }
}

struct Turning: NSViewRepresentable {
    let image: CGImage
    let moving: Bool
    func makeNSView(context: Context) -> Spot { Spot() }
    func updateNSView(_ v: Spot, context: Context) { v.show(image); v.moving = moving }

    final class Spot: NSView {
        private let colors = CALayer()
        var moving = true { didSet { if moving != oldValue { hold() } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            colors.contentsGravity = .resizeAspectFill
            layer?.masksToBounds = true
            layer?.addSublayer(colors)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ i: CGImage) {
            guard colors.contents.map({ $0 as AnyObject !== i }) ?? true else { return }
            if colors.contents != nil {
                let fade = CATransition()
                fade.type = .fade; fade.duration = 0.8
                colors.add(fade, forKey: "song")
            }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            colors.contents = i
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            let d = hypot(bounds.width, bounds.height)        // it covers the corners at any angle
            CATransaction.begin(); CATransaction.setDisableActions(true)
            colors.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            colors.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            guard window != nil, colors.animation(forKey: "turn") == nil else { return }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0; a.toValue = 2 * Double.pi
            a.duration = 40; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
            colors.add(a, forKey: "turn")
            hold()
        }

        /// It stops where it is and goes on from there.
        private func hold() {
            if moving, colors.speed == 0 {
                let at = colors.timeOffset
                colors.speed = 1; colors.timeOffset = 0; colors.beginTime = 0
                colors.beginTime = colors.convertTime(CACurrentMediaTime(), from: nil) - at
            } else if !moving, colors.speed != 0 {
                let at = colors.convertTime(CACurrentMediaTime(), from: nil)
                colors.speed = 0; colors.timeOffset = at
            }
        }
    }
}
