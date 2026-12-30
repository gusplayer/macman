import AppKit
import Observation
import SwiftUI
import WebKit

// The YouTube video of a browser tab, hanging from the island. It is not a copy of the browser's
// window (browsers stop drawing one that is covered): YouTube's own embedded player goes on here at
// the same second, and the tab is paused.

struct YouTubeVideo: Equatable {
    let id: String, url: URL

    /// Only the page of one video, on YouTube's own hosts: this comes from a browser tab.
    init?(_ address: String) {
        guard let c = URLComponents(string: address), c.scheme == "https", let host = c.host?.lowercased(), c.user == nil, c.port == nil,
              ["www.youtube.com", "youtube.com", "m.youtube.com", "music.youtube.com"].contains(host), let url = c.url else { return nil }
        let path = c.path.split(separator: "/").map(String.init)
        let id = path.first == "watch" ? c.queryItems?.first { $0.name == "v" }?.value : (path.count == 2 && ["shorts", "live"].contains(path[0]) ? path[1] : nil)
        guard let id, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        self.id = id
        self.url = url
    }

    /// The same address (its playlist too), at that second.
    func at(_ seconds: Double) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.queryItems = (c.queryItems ?? []).filter { $0.name != "t" && $0.name != "start" } + [URLQueryItem(name: "t", value: "\(Int(max(0, seconds)))s")]
        return c.url ?? url
    }
}

/// The browser's tabs, asked with Apple events: macOS asks the user once for each browser.
enum BrowserTabs {
    static let known: Set<String> = ["com.apple.Safari", "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "org.chromium.Chromium"]

    enum Found: Equatable { case video(YouTubeVideo), problem(String), other }      // other: what plays is not a YouTube video

    // What changes goes as arguments, never inside the script. Only YouTube addresses leave it.
    private static let find = """
    function run(a) {
      const app = Application(a[0]), safari = a[0] === 'com.apple.Safari', all = [];
      if (!app.running()) return '{}';
      for (const w of app.windows()) {
        let u, t;
        try { u = w.tabs.url(); t = safari ? w.tabs.name() : w.tabs.title(); } catch (e) { continue; }
        u.forEach((x, i) => { if (/^https:\\/\\/((www|m|music)\\.)?youtube\\.com\\/(watch|shorts|live)/.test(x || '')) all.push([x, (t[i] || '').includes(a[1])]); });
      }
      const hit = all.find(x => x[1]) || (all.length === 1 ? all[0] : null);
      return JSON.stringify({ url: hit ? hit[0] : null });
    }
    """
    private static let go = """
    function run(a) {
      const app = Application(a[0]), safari = a[0] === 'com.apple.Safari';
      if (!app.running()) return 'no';
      for (const w of app.windows()) {
        let u;
        try { u = w.tabs.url(); } catch (e) { continue; }
        const i = u.findIndex(x => (x || '').includes('youtube.com/') && x.includes(a[1]));
        if (i < 0) continue;
        w.tabs[i].url = a[2];
        try { if (safari) w.currentTab = w.tabs[i]; else w.activeTabIndex = i + 1; w.index = 1; } catch (e) {}
        app.activate();
        return 'yes';
      }
      return 'no';
    }
    """

    private static func run(_ script: String, _ args: [String]) -> (status: Int32, out: Data)? {
        // long enough to answer macOS's question the first time
        Subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", script] + args, timeout: 60, mergeStderr: true)
    }

    static func video(in browser: String, title: String) -> Found { read(run(find, [browser, title])) }

    static func read(_ r: (status: Int32, out: Data)?) -> Found {
        guard let r else { return .problem(L("El navegador no contestó. Prueba otra vez.")) }
        let text = String(decoding: r.out, as: UTF8.self)
        if text.contains("-1743") { return .problem(L("Falta permiso: Privacidad y seguridad → Automatización → Macman")) }
        guard r.status == 0, let j = try? JSONSerialization.jsonObject(with: r.out) as? [String: Any] else { return .problem(L("No pude leer las pestañas del navegador")) }
        guard let v = (j["url"] as? String).flatMap(YouTubeVideo.init) else { return .other }
        return .video(v)
    }

    /// Its tab goes on at that second; if it is gone, a new one.
    static func resume(_ v: YouTubeVideo, in browser: String, at seconds: Double) {
        let url = v.at(seconds)
        if let r = run(go, [browser, v.id, url.absoluteString]), r.status == 0, String(decoding: r.out, as: UTF8.self).hasPrefix("yes") { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

@MainActor @Observable
final class IslandVideo: NSObject {
    static let shared = IslandVideo()
    private(set) var title = ""
    private(set) var app = ""
    private(set) var isOpen = false
    private(set) var playing = false
    private(set) var loading = false
    private(set) var searching = false               // asking the browser which video it is
    private(set) var problem: String?                // on the card: why it did not open
    private(set) var failed: String?                 // on the panel: why it does not play
    private(set) var size = HangingSize.saved
    let hanging = HangingPanel()

    @ObservationIgnored private(set) var web: WKWebView?
    @ObservationIgnored private var video: YouTubeVideo?
    @ObservationIgnored private var browser = ""
    @ObservationIgnored private var start = 0.0
    @ObservationIgnored private var pausedTab = false
    @ObservationIgnored private var played = false
    @ObservationIgnored private var limit: Task<Void, Never>?
    @ObservationIgnored private var forget: Task<Void, Never>?

    // MARK: opening

    func open(_ t: MediaTrack, on surface: IslandSurface?) {
        guard !searching, let surface else { return }
        searching = true
        problem = nil
        Task {
            let found = await Task.detached { BrowserTabs.video(in: t.bundle, title: t.title) }.value
            searching = false
            switch found {
            case .other:
                IslandController.shared.close()
                IslandMusic.shared.open(on: surface)
            case .problem(let p):
                problem = p
                forget?.cancel()
                forget = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { problem = nil } }
            case .video(let v):
                IslandController.shared.close()
                load(v, t, on: surface)
            }
        }
    }

    private func load(_ v: YouTubeVideo, _ t: MediaTrack, on surface: IslandSurface) {
        close()
        IslandMusic.shared.close()
        (video, title, app, browser, start) = (v, t.title, t.app, t.bundle, t.position())
        size = HangingSize.saved
        isOpen = true; loading = true
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()          // no cookies left behind
        c.mediaTypesRequiringUserActionForPlayback = []
        c.userContentController.add(Relay(self), name: "macman")
        let w = VideoWeb(frame: CGRect(origin: .zero, size: Self.content(size, surface.geo)), configuration: c)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.underPageBackgroundColor = .black
        web = w
        // YouTube asks apps to say who they are with their identifier as the page's address
        w.loadHTMLString(Self.page(v.id), baseURL: URL(string: "https://" + (Bundle.main.bundleIdentifier ?? "io.github.gusplayer.mac-care")))
        hanging.open(L("Video de Macman"), on: surface, view: VideoPanelView(video: self)) { [weak self] in Self.content(self?.size ?? .small, $0) }
        limit = Task { try? await Task.sleep(for: .seconds(15)); if !Task.isCancelled, loading { fail(L("YouTube no contesta. Revisa la conexión.")) } }
    }

    /// `id` is 11 letters, digits, - or _ (YouTubeVideo).
    static func page(_ id: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#p{margin:0;width:100%;height:100%;background:#000;overflow:hidden}</style><div id="p"></div>
        <script src="https://www.youtube.com/iframe_api"></script><script>
        const say = (what, value) => webkit.messageHandlers.macman.postMessage({ what, value });
        let player;
        function onYouTubeIframeAPIReady() {
          player = new YT.Player('p', { videoId: '\(id)', width: '100%', height: '100%', playerVars: { playsinline: 1, rel: 0, fs: 0 },
            events: { onReady: () => say('ready', 0), onStateChange: e => say('state', e.data), onError: e => say('error', e.data) } });
        }
        </script>
        """
    }

    /// From the page. The tab is only paused once the player is ready, so nothing is lost if it never is.
    fileprivate func heard(_ what: String, _ value: Int) {
        guard isOpen else { return }
        switch what {
        case "ready":
            if let t = NowPlaying.shared.track, t.bundle == browser {
                start = t.position()
                if t.playing { NowPlaying.shared.send(.pause); pausedTab = true }
            }
            js("player.seekTo(\(max(0, start)), true); player.playVideo()")
        case "state":
            playing = value == 1 || value == 3
            if value == 1 { loading = false; played = true }
        case "error":
            fail(L("YouTube no deja ver este video fuera de su página"))
        default: break
        }
    }

    private func fail(_ why: String) {
        failed = why
        loading = false; playing = false
        if pausedTab, !played { NowPlaying.shared.send(.play) }        // as it was
        pausedTab = false
    }

    private func js(_ code: String) { web?.evaluateJavaScript(code + "; null") }

    // MARK: its buttons

    func toggle() { js(playing ? "player.pauseVideo()" : "player.playVideo()") }

    func use(_ s: HangingSize) {
        size = s
        HangingSize.saved = s
        hanging.place(animated: true)
    }

    /// Back to its tab, at the second it is now.
    func backToBrowser() {
        guard let v = video, let web else { return close() }
        let b = browser, at = start, untouched = !played
        web.evaluateJavaScript("player.getCurrentTime()") { r, _ in
            let now = untouched ? at : (r as? Double ?? at)
            MainActor.assumeIsolated { IslandVideo.shared.close() }
            Task.detached { BrowserTabs.resume(v, in: b, at: now) }
        }
    }

    func close() {
        limit?.cancel()
        hanging.close()
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
        web?.stopLoading()
        web?.loadHTMLString("", baseURL: nil)            // it goes silent now, not when it is freed
        web = nil; video = nil; failed = nil
        isOpen = false; playing = false; loading = false; pausedTab = false; played = false
    }

    // MARK: its place

    nonisolated static let side: CGFloat = 8
    /// YouTube asks for 200 points of height or more.
    nonisolated static func content(_ size: HangingSize, _ geo: IslandGeometry) -> CGSize {
        let w = min(size == .small ? 356 : (size == .medium ? 512 : 768), geo.screen.width - 24 - 2 * side, HangingPanel.room(geo) * 16 / 9)
        return CGSize(width: w + 2 * side, height: (w * 9 / 16).rounded())
    }

    func place() { if isOpen, !hanging.place() { close() } }

    #if TESTING
    func begin(_ address: String, _ t: MediaTrack, on s: IslandSurface) { YouTubeVideo(address).map { load($0, t, on: s) } }
    func pretend(_ title: String, app: String, on s: IslandSurface?, failed: String? = nil, size: HangingSize = .medium) {
        (self.title, self.app, self.failed, self.size, isOpen, playing) = (title, app, failed, size, s != nil, true)
        hanging.pretend(s)
    }
    #endif
}

/// The controller of a web view keeps its handler alive: this one does not keep the player.
private final class Relay: NSObject, WKScriptMessageHandler {
    weak var target: IslandVideo?
    init(_ t: IslandVideo) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, let d = m.body as? [String: Any], let what = d["what"] as? String else { return }
        target?.heard(what, (d["value"] as? NSNumber)?.intValue ?? 0)
    }
}

/// The panel never takes the focus, so every click is a first one.
private final class VideoWeb: WKWebView {
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
}

extension IslandVideo: WKNavigationDelegate, WKUIDelegate {
    /// The page stays where it is; what the user opens from the player goes to the browser.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = a.request.url
        guard let frame = a.targetFrame else { Self.outside(url); return decisionHandler(.cancel) }
        if !frame.isMainFrame { return decisionHandler(url?.scheme == "https" || url?.scheme == "about" ? .allow : .cancel) }
        let own = url?.scheme == "about" || url?.host == w.url?.host || w.url == nil
        if !own { Self.outside(url) }
        decisionHandler(own ? .allow : .cancel)
    }

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
        Self.outside(a.request.url)
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { if isOpen { fail(L("El reproductor se cerró")) } }

    private static func outside(_ url: URL?) { if let url, url.scheme == "https" { NSWorkspace.shared.open(url) } }
}

// MARK: - What it looks like

struct VideoPanelView: View {
    let video: IslandVideo
    var body: some View {
        ZStack(alignment: .top) {
            HangingShape(neck: video.hanging.neckWidth).fill(.black)
            VStack(spacing: 0) {
                picture.clipShape(.rect(cornerRadius: 10)).padding(.horizontal, IslandVideo.side)
                strip.frame(height: HangingPanel.strip).padding(.horizontal, 12)
            }
            .padding(.top, HangingPanel.neck)
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .font(.system(size: 12, weight: .medium, design: .rounded))
    }

    @ViewBuilder private var picture: some View {
        ZStack {
            Color.black
            if let why = video.failed {
                VStack(spacing: 10) {
                    Image(systemName: "play.slash").font(.system(size: 24)).foregroundStyle(.white.opacity(0.6)).accessibilityHidden(true)
                    Text(why).multilineTextAlignment(.center)
                    IslandButton(L("Verlo en \(video.app)"), main: false) { video.backToBrowser() }
                }
                .padding(16)
            } else {
                if let w = video.web { WebBox(web: w) }
                if video.loading { ProgressView().controlSize(.small) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var strip: some View {
        HStack(spacing: 4) {
            if video.failed == nil { HangingIcon(video.playing ? "pause.fill" : "play.fill", video.playing ? L("Pausar") : L("Reproducir")) { video.toggle() } }
            Text(video.title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            Spacer(minLength: 6)
            HangingSizes(size: video.size) { video.use($0) }
            HangingIcon("arrow.up.forward.app", L("Seguir en \(video.app.isEmpty ? L("el navegador") : video.app)")) { video.backToBrowser() }
            HangingIcon("xmark", L("Cerrar el video")) { video.close() }
        }
    }
}

private struct WebBox: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ v: WKWebView, context: Context) {}
}
