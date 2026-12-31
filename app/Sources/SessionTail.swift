import Foundation

// The end of a session's transcript: what it asks, what it says it did, whether an error stopped it and how
// full its context is. Read when something happens or the open island shows the session, never on a timer.
// The format is Claude Code's own and is not documented: every field is optional, and what is not understood
// is nil, which leaves the notice as it was. Nothing of what is read here is stored, logged or sent.

struct SessionTail: Equatable {
    struct Question: Equatable { let header: String?, text: String, options: [String], count: Int }
    /// A tool call without its result.
    struct Call: Equatable { let name: String, what: String, note: String? }
    enum Ask: Equatable { case question(Question), plan(String?), permission([Call]) }
    enum Failure: Equatable { case limit(resets: Date?), server, login, other }

    private(set) var question: Question?
    private(set) var plan: String?            // how the plan begins; "" if it came without text
    private(set) var calls: [Call] = []       // open and, as far as is known, not started; the oldest first
    private(set) var said: String?            // how the last text of Claude begins, if the turn ended with it
    private(set) var failure: Failure?
    private(set) var interrupted = false      // the user stopped it
    private(set) var context: Int?            // tokens of the last request, the same sum as agents.py
    private(set) var model: String?

    /// What it waits for. `reason`: Claude Code's own word for it, "permission prompt" or "input needed".
    func ask(_ reason: String?) -> Ask? {
        if let question { return .question(question) }
        if let plan { return .plan(plan.isEmpty ? nil : plan) }
        // a call that simply runs is open too: only when it says that it wants permission
        guard let reason, asksPermission(reason), !calls.isEmpty else { return nil }
        let named = calls.filter { reason.contains($0.name) }
        return .permission(named.isEmpty ? calls : named)
    }

    /// `whole`: the data starts where the file does. If not, its first line is cut. nil: nothing in it is understood.
    init?(_ data: Data, whole: Bool) {
        var answered: Set<String> = [], started: Set<String> = [], open: [(id: String, name: String, input: [String: Any])] = []
        var known = false, ended = false, inTurn = true
        var lines = data.split(separator: 10, omittingEmptySubsequences: true)
        if !whole, !lines.isEmpty { lines.removeFirst() }
        for line in lines.reversed() {
            guard Self.marks.contains(where: { line.range(of: $0) != nil }), let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let type = d["type"] as? String, d["isSidechain"] as? Bool != true else { continue }
            let message = d["message"] as? [String: Any], blocks = message?["content"] as? [[String: Any]] ?? []
            switch type {
            case "call-started":
                if let id = d["toolUseId"] as? String { started.insert(id) }
            case "system":
                if d["subtype"] as? String == "compact_boundary", context == nil { context = 0 }     // what came before no longer counts
            case "user":
                let results = blocks.filter { $0["type"] as? String == "tool_result" }.compactMap { $0["tool_use_id"] as? String }
                if !results.isEmpty { answered.formUnion(results); known = true; continue }
                if d["isMeta"] as? Bool == true || d["isCompactSummary"] as? Bool == true { continue }
                guard let text = message?["content"] as? String ?? blocks.lazy.compactMap({ $0["text"] as? String }).first else { continue }
                if text.hasPrefix("[Request interrupted") { if !ended, inTurn { interrupted = true; ended = true }; continue }
                if text.hasPrefix("<local-command") || text.hasPrefix("<command-name>") { continue }      // /model and the like
                known = true
                inTurn = false                // what the user wrote: here the turn starts
            case "assistant":
                guard message != nil else { continue }
                if d["isApiErrorMessage"] as? Bool == true {
                    known = true
                    if !ended, inTurn { failure = Failure(d); ended = true }
                    continue
                }
                guard message?["model"] as? String != "<synthetic>" else { continue }
                known = true
                if let u = message?["usage"] as? [String: Any], context == nil {
                    context = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) }
                    model = message?["model"] as? String
                }
                guard inTurn else { continue }
                for b in blocks.reversed() {
                    if b["type"] as? String == "tool_use" {
                        ended = true          // a text before a call is not the answer
                        if let id = b["id"] as? String, let name = b["name"] as? String { open.append((id, name, b["input"] as? [String: Any] ?? [:])) }
                    } else if !ended, b["type"] as? String == "text", let t = b["text"] as? String, !t.isEmpty { said = t; ended = true }
                }
            default: continue
            }
            if !inTurn, context != nil { break }
        }
        guard known else { return nil }
        if context == 0 { context = nil }
        said = said.map { firstWords(plainText($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        for c in open.reversed() where !answered.contains(c.id) {
            switch c.name {
            case "AskUserQuestion": if question == nil { question = Question(c.input) }
            case "ExitPlanMode": plan = firstWords(plainText(c.input["plan"] as? String ?? ""))
            case "Agent", "Task", "Workflow": continue      // it runs; what one of its own asks is in another file
            default: if !started.contains(c.id) { calls.append(Call(c.name, c.input)) }
            }
        }
    }
    /// Only these lines are worth parsing: the rest are Claude Code's own, some of 18 MB.
    private static let marks = ["\"type\":\"assistant\"", "\"type\":\"user\"", "\"type\":\"call-started\"", "\"subtype\":\"compact_boundary\""].map { Data($0.utf8) }

    // MARK: the file

    /// `<config>/projects/<folder>/<session>.jsonl`. The folder is the one the session started in, with dashes.
    #if TESTING
    static var home = NSHomeDirectory()
    #else
    static let home = NSHomeDirectory()
    #endif
    static func file(_ s: LiveSession, home: String = SessionTail.home) -> String? {
        let id = s.logId ?? s.sessionId
        guard s.provider == .claude, UUID(uuidString: id) != nil else { return nil }      // it becomes part of a path
        let root = home + "/.claude" + (s.account == "personal" ? "" : "-" + s.account) + "/projects/", fm = FileManager.default
        let folder = String(decoding: s.cwd.utf16.map { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ? UInt8($0) : 45 }, as: UTF8.self)
        let usual = root + folder + "/" + id + ".jsonl"
        if fm.fileExists(atPath: usual) { return usual }
        // it moved to another folder, or a very long name that was cut
        return ((try? fm.contentsOfDirectory(atPath: root)) ?? []).lazy.map { root + $0 + "/" + id + ".jsonl" }.first { fm.fileExists(atPath: $0) }
    }

    /// Transcripts reach 150 MB: only their end is read, and a longer piece if a huge line fills the first one.
    static let pieces: [UInt64] = [256 << 10, 2 << 20]
    static func read(_ path: String) -> SessionTail? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        for n in pieces {
            guard let size = try? h.seekToEnd(), size > 0 else { return nil }
            let from = size > n ? size - n : 0
            guard (try? h.seek(toOffset: from)) != nil, let d = try? h.read(upToCount: Int(size - from)) else { return nil }
            if let t = SessionTail(d, whole: from == 0) { return t }
            if from == 0 { return nil }
        }
        return nil
    }
}

extension SessionTail.Question {
    init?(_ input: [String: Any]) {
        let all = input["questions"] as? [[String: Any]] ?? []
        guard let q = all.first, let t = (q["question"] as? String).map({ plainText($0) }), !t.isEmpty else { return nil }
        let head = (q["header"] as? String).map { shownText($0) }
        self.init(header: head?.isEmpty == false ? head : nil, text: t,
                  options: (q["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }.map { shownText($0) }.filter { !$0.isEmpty }, count: all.count)
    }
}

extension SessionTail.Call {
    init(_ name: String, _ input: [String: Any]) {
        func text(_ k: String) -> String? { (input[k] as? String).map { shownText($0, lines: true) }.flatMap { $0.isEmpty ? nil : $0 } }
        self.name = name
        if let c = text("command") { what = c; note = text("description"); return }
        if let f = text("file_path") ?? text("notebook_path") {
            what = f.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
            note = name == "Read" ? L("Quiere leer este archivo") : (name == "Write" ? L("Quiere escribir este archivo") : L("Quiere cambiar este archivo"))
            return
        }
        if let u = text("url") { what = u; note = L("Quiere abrir esta página"); return }
        // "mcp__server__tool"
        what = name.hasPrefix("mcp__") ? name.dropFirst(5).replacingOccurrences(of: "__", with: ": ") : name
        note = nil
    }
}

extension SessionTail.Failure {
    init(_ d: [String: Any]) {
        let status = (d["apiErrorStatus"] as? NSNumber)?.intValue ?? 0
        switch d["error"] as? String ?? "" {
        case "rate_limit": self = .limit(resets: Self.reset(d))
        case "authentication_failed", "oauth_org_not_allowed": self = .login
        case "server_error", "overloaded": self = .server
        default: self = status == 429 ? .limit(resets: Self.reset(d)) : (status == 401 || status == 403 ? .login : (status >= 500 ? .server : .other))
        }
    }
    private static func reset(_ d: [String: Any]) -> Date? {
        let q = d["quotaLimits"] as? [String: Any] ?? (d["apiErrorParams"] as? [String: Any])?["rate_limit_info"] as? [String: Any]
        return (q?["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    }

    /// When the usage limit starts again, if it is what stopped it and Claude Code said so.
    var resets: Date? { if case .limit(let at) = self { return at } else { return nil } }

    /// "límite de uso alcanzado, se reanuda a las 18:00"
    func text(now: Date = Date()) -> String {
        switch self {
        case .limit(let at):
            guard let at, at > now else { return L("límite de uso alcanzado") }
            let time = fmtTime(at.timeIntervalSince1970), one = time.hasPrefix("1:") || time.hasPrefix("01:")
            let clock = one ? L("a la \(time)") : L("a las \(time)")
            if Calendar.current.isDate(at, inSameDayAs: now) { return L("límite de uso alcanzado, se reanuda \(clock)") }
            return L("límite de uso alcanzado, se reanuda el \(at.formatted(Date.FormatStyle(locale: L10n.locale).weekday(.wide))) \(clock)")
        case .server: return L("fallo del servidor de Claude")
        case .login: return L("hay que iniciar sesión")
        case .other: return L("Claude dio un error")
        }
    }
}

func asksPermission(_ reason: String?) -> Bool {
    guard let reason else { return false }
    return reason.localizedCaseInsensitiveContains("permission") || reason.localizedCaseInsensitiveContains("approve")
}

// MARK: - Words

/// Text of others, ready to be shown: no control or direction characters (they can make a command read as another one).
func shownText(_ s: String, lines: Bool = false) -> String {
    let clean = String(String.UnicodeScalarView(s.prefix(4000).unicodeScalars.map { u in
        if u == "\n" { return lines ? u : " " }
        return u == "\t" ? " " : u
    }.filter { u in u == "\n" || !(u.properties.generalCategory == .control || u.properties.isBidiControl) }))
    return clean.split(separator: "\n").map { $0.split(separator: " ").joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: "\n")
}

/// Markdown as plain prose, in one line: no code blocks, tables or titles (unless there is nothing else).
func plainText(_ md: String) -> String {
    var prose: [String] = [], titles: [String] = [], code = false
    for raw in md.prefix(8000).split(separator: "\n") {
        var l = raw.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("```") || l.hasPrefix("~~~") { code.toggle(); continue }
        if code || l.isEmpty || l.hasPrefix("|") || l.allSatisfy({ "-=*_ ".contains($0) }) { continue }
        let title = l.hasPrefix("#")
        l = l.replacingOccurrences(of: "^(#+|>+|[-*+•]|[0-9]+[.)]) +(\\[[ xX]\\] +)?", with: "", options: .regularExpression)
        l = shownText(String(inlineMarkdown(l).characters))
        if l.isEmpty { continue }
        if title { titles.append(l); continue }
        if let end = l.last, !".:;,!?…".contains(end) { l += "." }
        prose.append(l)
    }
    return (prose.isEmpty ? titles : prose).joined(separator: " ")
}

/// The first sentence or two: enough to know what it did.
func firstWords(_ text: String, max: Int = 230) -> String {
    var out = "", n = 0
    text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { s, _, _, stop in
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return }
        if n > 0, out.count + s.count > max || n >= 2 && out.count >= 60 { stop = true; return }
        out += (n > 0 ? " " : "") + s
        n += 1
        if out.count >= 120 { stop = true }
    }
    return clipped(out, max)
}

/// A long question keeps its beginning and what it really asks, which comes last.
func essence(_ q: String, max: Int = 280) -> String {
    guard q.count > max else { return q }
    var last = ""
    q.enumerateSubstrings(in: q.startIndex..., options: .bySentences) { s, _, _, _ in
        if let s = s?.trimmingCharacters(in: .whitespaces), s.hasSuffix("?") { last = s }
    }
    guard !last.isEmpty, last.count <= max - 40 else { return clipped(q, max) }
    if q.hasPrefix(last) { return clipped(q, max) }
    return clipped(q, max - last.count - 1) + " " + last
}

func clipped(_ s: String, _ max: Int) -> String {
    guard s.count > max else { return s }
    let cut = s.prefix(max - 1)
    return (cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.")) + "…"
}

// MARK: - Reading, off the main thread

/// What is known of a session: true while its state is the one it had.
struct SessionNote: Equatable {
    let since: Double?            // statusUpdatedAt when it was read
    let tail: SessionTail
    var limit: Int?               // the tokens at which Claude Code compacts, as seen on this Mac
    var full: Double? { limit.flatMap { l in tail.context.map { Double($0) / Double(l) } } }
    static let nearlyFull = 0.85
}

actor SessionReader {
    static let shared = SessionReader()
    private var known: [String: (size: UInt64, tail: SessionTail?)] = [:]
    private var compactions: [String: [Int]] = [:], searched: Set<String> = []

    /// `ready`: what must be there already. Claude Code can write its state a moment before the line that explains
    /// it: then once more, and only once.
    func note(_ s: LiveSession, ready: @Sendable (SessionTail) -> Bool = { _ in true }) async -> SessionNote? {
        guard let path = SessionTail.file(s) else { return nil }
        var tail = read(path)
        if tail.map(ready) != true { try? await Task.sleep(for: .milliseconds(700)); tail = read(path) }
        return tail.map { SessionNote(since: s.statusUpdatedAt, tail: $0, limit: limit($0, path)) }
    }

    private func read(_ path: String) -> SessionTail? {
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if let k = known[path], k.size == size { return k.tail }
        let t = SessionTail.read(path)
        if known.count > 60 { known = [:] }
        known[path] = (size, t)
        return t
    }

    // The size of the context is not written anywhere, and Claude Code compacts well before the model's maximum.
    // What it does leave is at how many tokens it compacted each time. Those of the open sessions with a large
    // context are looked up once; three make a figure, and with fewer there is no percentage.
    private func limit(_ t: SessionTail, _ path: String) -> Int? {
        guard let model = t.model, let context = t.context, context > 120_000 else { return nil }
        if (compactions[model]?.count ?? 0) < 12, searched.insert(path).inserted { compactions[model, default: []] += Self.compactions(path) }
        return Self.limit(compactions[model] ?? [], context: context)
    }

    /// The middle one: some compactions come early. Past it by much, this session follows another rule.
    static func limit(_ seen: [Int], context: Int) -> Int? {
        guard seen.count >= 3 else { return nil }
        let l = seen.sorted()[seen.count / 2]
        return Double(context) <= Double(l) * 1.1 ? l : nil
    }

    /// The last automatic compactions of a transcript, without loading it: the file is mapped and searched.
    static func compactions(_ path: String, last bytes: Int = 64 << 20) -> [Int] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return [] }
        let mark = Array("\"subtype\":\"compact_boundary\"".utf8)
        return d.withUnsafeBytes { (all: UnsafeRawBufferPointer) -> [Int] in
            guard let base = all.baseAddress else { return [] }
            var out: [Int] = [], at = max(0, all.count - bytes)
            while at < all.count, let hit = memmem(base + at, all.count - at, mark, mark.count) {
                let i = base.distance(to: UnsafeRawPointer(hit))
                var from = i, to = i
                while from > 0, all[from - 1] != 10 { from -= 1 }
                while to < all.count, all[to] != 10 { to += 1 }
                if let j = (try? JSONSerialization.jsonObject(with: Data(all[from..<to]))) as? [String: Any], j["isSidechain"] as? Bool != true,
                   let c = j["compactMetadata"] as? [String: Any], c["trigger"] as? String == "auto", let n = (c["preTokens"] as? NSNumber)?.intValue, n > 0 { out.append(n) }
                at = to + 1
            }
            return Array(out.suffix(12))
        }
    }
}
