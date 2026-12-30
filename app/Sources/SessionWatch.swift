import AppKit
import CoreServices

enum AIProvider: Equatable { case claude, codex }

/// One interactive session. Claude Code's, as Claude Code itself records it in
/// `<config>/sessions/<pid>.json`: the real state (idle, busy, waiting for you), not a guess from
/// CPU and silence. The format is not documented: everything that is not essential is optional.
struct LiveSession: Decodable, Equatable, Identifiable {
    let pid: Int
    let sessionId: String
    let cwd: String
    var status: String?            // idle | busy | waiting
    var waitingFor: String?
    var statusUpdatedAt: Double?   // milliseconds
    let entrypoint: String?
    var startedAt: Double? = nil   // milliseconds
    var account = "personal"
    var provider = AIProvider.claude
    var name: String? = nil        // what the conversation is about, in Claude Code's words
    var nameSource: String? = nil  // "derived": only the folder and a number
    var parkedJobId: String? = nil // it went on in the background, as the job with this id
    var jobId: String? = nil
    var kind: String? = nil        // interactive | bg | …
    var id: String { sessionId }
    var project: String { (cwd as NSString).lastPathComponent }
    var title: String? {
        guard let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, nameSource != "derived", n != project else { return nil }
        return n
    }
    /// What tells it apart: several sessions can share a folder.
    var label: String { title ?? project }
    var isWaiting: Bool { status == "waiting" }
    var isBusy: Bool { status == "busy" }
    var since: Date? { statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }

    private enum CodingKeys: String, CodingKey { case pid, sessionId, cwd, status, waitingFor, statusUpdatedAt, entrypoint, startedAt, name, nameSource, parkedJobId, jobId, kind }

    /// Sent to the background, a conversation is recorded twice: the terminal it was left in and the job
    /// that carries it on. They are one: the terminal is where to go, the job is what it is doing.
    static func merged(_ all: [LiveSession]) -> [LiveSession] {
        let jobs = Dictionary(all.compactMap { s in s.jobId.map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
        var taken: Set<Int> = []
        let out = all.map { s -> LiveSession in
            guard let id = s.parkedJobId, let job = jobs[id], job.pid != s.pid, taken.insert(job.pid).inserted else { return s }
            var one = s
            (one.status, one.waitingFor, one.statusUpdatedAt) = (job.status, job.waitingFor, job.statusUpdatedAt)
            return one
        }
        return out.filter { !taken.contains($0.pid) }
    }
}

enum SessionEvent: Equatable {
    case needsInput(LiveSession)
    case finished(LiveSession, busySeconds: Int)
}

/// What changed between two readings. Pure, so it can be tested without files.
struct SessionTransitions {
    static let minBusy = 60                       // shorter turns are a conversation, not a task
    private var busySince: [String: Double] = [:]

    mutating func events(from old: [LiveSession], to new: [LiveSession], now: Double) -> [SessionEvent] {
        let before = Dictionary(old.map { ($0.sessionId, $0.status) }, uniquingKeysWith: { a, _ in a })
        var out: [SessionEvent] = []
        for s in new {
            let at = (s.statusUpdatedAt ?? now * 1000) / 1000
            if s.isBusy, busySince[s.sessionId] == nil { busySince[s.sessionId] = at }
            let started = s.isBusy ? nil : busySince.removeValue(forKey: s.sessionId)
            guard let was = before[s.sessionId], was != s.status else { continue }   // new sessions say nothing
            if s.isWaiting {
                out.append(.needsInput(s))
            } else if s.status == "idle", let started, at - started >= Double(Self.minBusy) {
                out.append(.finished(s, busySeconds: Int(at - started)))
            }
        }
        let alive = Set(new.map(\.sessionId))
        busySince = busySince.filter { alive.contains($0.key) }
        return out
    }
}

@MainActor
final class SessionWatch: ObservableObject {
    static let shared = SessionWatch()
    @Published private(set) var sessions: [LiveSession] = []
    var onEvent: (SessionEvent) -> Void = { _ in }
    private var transitions = SessionTransitions()
    private var watch: FolderWatch?
    private var timer: Timer?

    var waiting: [LiveSession] { sessions.filter(\.isWaiting).sorted { ($0.statusUpdatedAt ?? 0) < ($1.statusUpdatedAt ?? 0) } }
    var busy: [LiveSession] { sessions.filter(\.isBusy) }

    func start() {
        guard timer == nil else { return }
        reload(announce: false)
        rewatch()
        // a session killed without cleaning up writes nothing: a slow check removes it, and picks up
        // an account folder created after launch
        let t = Timer(timeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { SessionWatch.shared.rewatch(); SessionWatch.shared.reload(announce: true) }
        }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// `~/.claude/sessions` is "personal", `~/.claude-work/sessions` is "work" (same keys as the engine).
    private static func folders() -> [(path: String, account: String)] {
        let home = NSHomeDirectory(), fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: home)) ?? []).filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.sorted()
            .map { (home + "/" + $0 + "/sessions", $0 == ".claude" ? "personal" : String($0.dropFirst(".claude-".count))) }
            .filter { fm.fileExists(atPath: $0.0) }
    }

    private func rewatch() {
        let paths = Self.folders().map(\.path)
        guard paths != watch?.paths, !paths.isEmpty else { return }
        watch = FolderWatch(paths) { MainActor.assumeIsolated { SessionWatch.shared.reload(announce: true) } }
    }

    private func reload(announce: Bool) {
        var now: [LiveSession] = []
        for (dir, account) in Self.folders() {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
                guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                      var s = try? JSONDecoder().decode(LiveSession.self, from: d),
                      s.entrypoint == nil || s.entrypoint == "cli",      // sdk-cli: a script, nobody answers it
                      kill(pid_t(s.pid), 0) == 0 else { continue }
                s.account = account
                now.append(s)
            }
        }
        now = LiveSession.merged(now.sorted { $0.pid < $1.pid })
        let events = transitions.events(from: sessions, to: now, now: Date().timeIntervalSince1970)
        if now != sessions { sessions = now }
        if announce { events.forEach(onEvent) }
    }
}

/// FSEvents on a few folders, delivered on the main queue.
final class FolderWatch {
    let paths: [String]
    private var ref: FSEventStreamRef?
    private let fire: () -> Void

    init(_ paths: [String], _ fire: @escaping () -> Void) {
        self.paths = paths
        self.fire = fire
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        ref = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue().fire()
        }, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))
        if let ref { FSEventStreamSetDispatchQueue(ref, .main); FSEventStreamStart(ref) }
    }

    deinit {
        if let ref { FSEventStreamStop(ref); FSEventStreamInvalidate(ref); FSEventStreamRelease(ref) }
    }
}

/// The app (Warp, Terminal, VS Code…) a session runs in: walk up its parents. Needs no permission.
/// Only Warp can be asked for the exact tab (terminalTab); with the others the app comes to the front.
func hostApp(of pid: Int) -> NSRunningApplication? {
    var p = pid_t(pid)
    for _ in 0..<12 where p > 1 {
        if let a = NSRunningApplication(processIdentifier: p), a.activationPolicy == .regular { return a }
        var i = proc_bsdinfo()
        guard proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
        p = pid_t(i.pbi_ppid)
    }
    return nil
}

/// The address of the Warp tab a session runs in: Warp leaves it in the environment of its shells.
/// Only that variable is read; the rest of the environment may hold secrets.
func terminalTab(of pid: Int) -> URL? {
    guard let v = environmentValue("WARP_FOCUS_URL", of: pid),
          v.range(of: "^warp://session/[0-9a-fA-F-]{32,36}$", options: .regularExpression) != nil else { return nil }
    return URL(string: v)
}

/// One variable of another process of this user, as it was when the process started.
func environmentValue(_ name: String, of pid: Int) -> String? {
    var mib = [CTL_KERN, KERN_PROCARGS2, Int32(pid)], size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
    // argc, the executable's path, padding, argc arguments, then the environment; all end in 0
    let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
    let path = buf[4..<size].firstIndex(of: 0) ?? size
    let args = buf[path..<size].firstIndex { $0 != 0 } ?? size
    let wanted = Array((name + "=").utf8)
    return buf[args..<size].split(separator: 0, omittingEmptySubsequences: false).dropFirst(argc)
        .first { $0.starts(with: wanted) }.map { String(decoding: $0.dropFirst(wanted.count), as: UTF8.self) }
}
