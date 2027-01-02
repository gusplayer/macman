#if SHOTS
import AppKit
import SwiftUI

/// The pictures of the README and the landing (tests/app/shots.sh): the real island, in English, with made-up data.
@MainActor func showcase(_ dir: String) {
    let c = IslandController.shared, m = c.model, store = Store.shared, ask = AskCenter.shared, now = Date(), t = now.timeIntervalSince1970
    let notch = CGSize(width: 185, height: 32)
    func shot(_ name: String, _ mode: IslandMode) {
        let one = IslandSurface(notch: notch, bar: notch.height, mode: mode, c)
        let sky = LinearGradient(colors: [Color(red: 0.36, green: 0.33, blue: 0.86), Color(red: 0.12, green: 0.55, blue: 0.62)], startPoint: .topLeading, endPoint: .bottomTrailing)
        let v = IslandRoot(surface: one, model: m, controller: c, store: store).frame(width: one.size.width, height: one.size.height)
            .padding(.horizontal, 48).padding(.bottom, 40).background(sky)
        let r = ImageRenderer(content: v); r.scale = 2
        r.isOpaque = true; if #available(macOS 26, *) { r.allowedDynamicRange = .standard }
        guard let raw = r.cgImage, let g = CGContext(data: nil, width: raw.width, height: raw.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        g.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
        if let i = g.makeImage() { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
    }
    func one(_ pid: Int, _ project: String, _ status: String, _ minutes: Double, _ name: String?) -> LiveSession {
        var s = LiveSession(pid: pid, sessionId: "s\(pid)", cwd: "/x/" + project, status: status, waitingFor: status == "waiting" ? "input needed" : nil, statusUpdatedAt: (t - minutes * 60) * 1000, entrypoint: "cli", name: name)
        s.account = "personal"; return s
    }
    let shop = one(1, "shop-app", "waiting", 2, "Move the reports"), api = one(2, "admin-api", "busy", 6, "Fix time zones"), web = one(3, "web", "busy", 1, "New landing"), docs = one(4, "docs", "idle", 40, nil)
    LiveStats.shared.demo()
    let limits = #"{"checked":\#(t),"accounts":{"personal":{"loggedIn":true,"windows":{"five_hour":{"used_pct":64,"resets_at":\#(t + 6600)},"seven_day":{"used_pct":38,"resets_at":\#(t + 3 * 86400)}}}}}"#
    store.full = try? JSONDecoder().decode(FullSnapshot.self, from: Data(#"{"health":{"memory":{"pressure":"1","available_pct":50,"ram_gb":24,"compressor_mb":1},"disk_gb":{"free":212,"total":460},"cpu":{"load":[],"cores":12},"uptime_hours":1},"apps":[],"agents":{"sessions":[],"orphans":[],"claude":{},"accounts":{},"limits":\#(limits)},"spend_by_day":[],"spend_day_account":[],"spend_by_project":[],"advice":[],"history":[],"alerts":[]}"#.utf8))
    m.prefs = IslandPrefs(); m.prefs.enabled = true
    m.sessions = [shop, api, web, docs]
    shot("open", .expanded)
    (m.talkOf, m.page) = (web, .talk)
    m.talk = SessionTalk(Data([
        ["type": "user", "message": ["content": "Make the landing load faster on phones. It takes 4 seconds"]],
        ["type": "assistant", "message": ["content": [["type": "text", "text": "I measured it first: the pictures are most of the wait.\n\n- **Pictures**: 3.1 MB, all loaded at once\n- **Fonts**: two files that block the first paint\n\nI will start with the pictures."]]]],
        ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Bash", "input": ["description": "Convert the pictures"]]]]],
        ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Edit", "input": ["file_path": "index.html"]]]]],
        ["type": "assistant", "message": ["content": [["type": "text", "text": "Done: the page now weighs 420 KB and only loads what is on screen."]]]],
        ["type": "user", "message": ["content": "great, now the fonts"]],
        ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Bash", "input": ["description": "Measure the page again"]]]]],
    ].map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n").utf8), whole: true)
    shot("talk", .expanded)
    (m.talkOf, m.talk, m.page) = (nil, nil, .main)
    func come(_ d: Data, _ who: LiveSession) -> AskItem? { ask.receive(AskHello(id: UUID().uuidString, input: String(decoding: d, as: UTF8.self)), claude: who.pid, sessions: m.sessions, answer: { _ in }, hangUp: {}) }
    func card(_ name: String, _ i: AskItem?) {
        guard let i else { print("no card for", name); return }
        m.peek = IslandPeek(icon: "", color: .waits, title: "", detail: "", button: "", kind: .waits, sessions: [(i.session, 0)], ask: i) {}
        m.unfolded = true; shot(name, .peek); (m.peek, m.unfolded) = (nil, false)
    }
    let q = come(hook("AskUserQuestion", ["questions": [["question": "The old reports keep their dates in the sheet. How should I move them?", "header": "Reports", "multiSelect": false, "options": [
        ["label": "Copy and compare (recommended)", "description": "Copy the data and compare both results for a week. Nothing that works today is touched."],
        ["label": "Move everything now", "description": "Faster. The sheet stays as a backup."],
        ["label": "Not yet", "description": "I write the plan and go on with the rest."]]]]]), shop)
    if let q { ask.appeared(q, now: now.addingTimeInterval(-1)); ask.pick(0, q) }
    card("question", q)
    card("permission", come(hook("Bash", ["command": "pnpm --filter web build && rsync -a --delete dist/ ~/Sites/web/", "description": "Build the site and copy it"], session: "s3", more: ["cwd": "/Users/ana/Dev/web"]), web))
    ask.forget()
    print("shots: OK")
}
#endif
