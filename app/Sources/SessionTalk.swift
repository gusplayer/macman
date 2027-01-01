import Foundation
import SwiftUI

// The conversation of a session, read in the island: what was asked, what Claude answered and, between both,
// how many steps it took. Only to read. Like the notices (SessionTail.swift), nothing of it is stored, logged
// or sent, and it is not shown during a call or with the text of the notices turned off.

struct SessionTalk: Equatable {
    enum Piece: Equatable {
        case user(String), claude(String)
        case steps(Int, last: String)
        case note(String)                 // it was stopped, or an error did it
    }
    private(set) var pieces: [Piece] = []
    static let most = 30, longest = 4000

    /// What it is doing, while it works.
    var doing: String? { if case .steps(_, let last)? = pieces.last { last } else { nil } }
    fileprivate var asked: Int { pieces.reduce(0) { if case .user = $1 { $0 + 1 } else { $0 } } }

    /// `whole`: the data starts where the file does. If not, its first line is cut.
    init(_ data: Data, whole: Bool) {
        var lines = data.split(separator: 10, omittingEmptySubsequences: true)
        if !whole, !lines.isEmpty { lines.removeFirst() }
        for line in lines {
            guard Self.marks.contains(where: { line.range(of: $0) != nil }), let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  d["isSidechain"] as? Bool != true, d["isMeta"] as? Bool != true, d["isCompactSummary"] as? Bool != true else { continue }
            let message = d["message"] as? [String: Any], blocks = message?["content"] as? [[String: Any]] ?? []
            switch d["type"] as? String {
            case "user":
                guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }), Self.byHand(d["origin"]) else { continue }
                said(message?["content"] as? String ?? blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"))
            case "attachment":                // written while it worked
                guard let a = d["attachment"] as? [String: Any], a["type"] as? String == "queued_command", Self.byHand(a["origin"] ?? d["origin"]) else { continue }
                said(a["prompt"] as? String ?? (a["prompt"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n"))
            case "assistant":
                if d["isApiErrorMessage"] as? Bool == true { let t = SessionTail.Failure(d).text(); pieces.append(.note(t.prefix(1).uppercased() + t.dropFirst())); continue }
                guard message?["model"] as? String != "<synthetic>" else { continue }
                for b in blocks {
                    switch b["type"] as? String {
                    case "text": if let t = (b["text"] as? String).map(Self.shown), !t.isEmpty { pieces.append(.claude(t)) }
                    case "tool_use":
                        let name = b["name"] as? String ?? "", input = b["input"] as? [String: Any] ?? [:]
                        if name == "AskUserQuestion", let q = SessionTail.Question(input) { pieces.append(.claude(q.text + q.options.map { "\n- " + $0 }.joined())); continue }
                        let step = Self.step(name, input)
                        if case .steps(let n, _)? = pieces.last { pieces[pieces.count - 1] = .steps(n + 1, last: step) } else { pieces.append(.steps(1, last: step)) }
                    default: break
                    }
                }
            default: continue
            }
        }
        pieces = Array(pieces.suffix(Self.most))
    }
    private static let marks = ["\"type\":\"assistant\"", "\"type\":\"user\"", "\"type\":\"queued_command\""].map { Data($0.utf8) }

    /// Claude Code also writes as the user: what its background tasks say, for one. Older versions do not say who it was.
    private static func byHand(_ origin: Any?) -> Bool {
        let kind = (origin as? [String: Any])?["kind"] as? String ?? origin as? String
        return kind == nil || kind == "human"
    }

    private mutating func said(_ raw: String) {
        if raw.hasPrefix("[Request interrupted") { pieces.append(.note(L("Lo paraste aquí"))); return }
        let own = raw.prefix(40_000).replacingOccurrences(of: "(?s)<system-reminder>.*?</system-reminder>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "</?pasted_content[^>]*>", with: "", options: .regularExpression)
        let t = Self.shown(own)
        guard !t.isEmpty, !t.hasPrefix("<") else { return }          // /model, what a background task said…
        pieces.append(.user(t))
    }

    /// What a step does, in a line: Claude's own words if it gave them.
    static func step(_ name: String, _ input: [String: Any]) -> String {
        func text(_ k: String) -> String? { (input[k] as? String).map { shownText($0) }.flatMap { $0.isEmpty ? nil : $0 } }
        let file = (text("file_path") ?? text("notebook_path")).map { ($0 as NSString).lastPathComponent }
        let what: String
        switch name {
        case "Read": what = file.map { L("Leer \($0)") } ?? name
        case "Edit", "NotebookEdit", "MultiEdit": what = file.map { L("Cambiar \($0)") } ?? name
        case "Write": what = file.map { L("Escribir \($0)") } ?? name
        case "WebSearch": what = text("query").map { L("Buscar en internet: \($0)") } ?? name
        case "Grep", "Glob": what = text("pattern").map { L("Buscar \($0)") } ?? name
        default: what = text("description") ?? text("command") ?? SessionTail.Call(name, input).what
        }
        return clipped(what, 110)
    }

    /// Text of others, ready to be shown with its paragraphs: no control or direction characters, not too long,
    /// and each row of a table as an item, which is what fits here.
    static func shown(_ s: String) -> String {
        let clean = String(String.UnicodeScalarView(s.prefix(longest * 2).unicodeScalars.filter { u in
            u == "\n" || u == "\t" || !(u.properties.generalCategory == .control || u.properties.isBidiControl)
        }))
        var out: [String] = [], code = false, head = true
        for l in clean.components(separatedBy: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { code.toggle() }
            guard !code, t.count > 1, t.hasPrefix("|") else { out.append(l); head = true; continue }
            if t.allSatisfy({ "|-: ".contains($0) }) { continue }
            let cells = t.split(separator: "|", omittingEmptySubsequences: false).dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let first = cells.first else { continue }
            out.append(head ? cells.joined(separator: " · ") : "- " + first + (cells.count > 1 ? ": " + cells.dropFirst().joined(separator: " · ") : ""))
            if head { out.append(""); head = false }
        }
        let whole = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return whole.count > longest ? whole.prefix(longest).trimmingCharacters(in: .whitespacesAndNewlines) + "…" : whole
    }

    /// The end of the file; more of it if the last thing the user wrote is further back.
    static let parts: [UInt64] = [512 << 10, 4 << 20]
    static func read(_ path: String) -> SessionTalk? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var best: SessionTalk?
        for n in parts {
            guard let size = try? h.seekToEnd(), size > 0 else { return nil }
            let from = size > n ? size - n : 0
            guard (try? h.seek(toOffset: from)) != nil, let d = try? h.read(upToCount: Int(size - from)) else { return best }
            let t = SessionTalk(d, whole: from == 0)
            if t.asked > 1 || from == 0 { return t }
            best = t
        }
        return best
    }
}

/// Off the main thread, and only when the file has grown.
actor TalkReader {
    static let shared = TalkReader()
    private var last: (path: String, size: UInt64, talk: SessionTalk?)?

    func talk(_ s: LiveSession) -> SessionTalk? {
        guard let path = SessionTail.file(s) else { return nil }
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if let l = last, l.path == path, l.size == size { return l.talk }
        let t = SessionTalk.read(path)
        last = (path, size, t)
        return t
    }
    func forget() { last = nil }
}

extension IslandModel {
    /// The one being read, as it is now; or as it was, if it was closed meanwhile.
    var talkSession: LiveSession? { talkOf.map { t in sessions.first { $0.sessionId == t.sessionId } ?? t } }
    func canRead(_ s: LiveSession) -> Bool { s.provider == .claude && quotes }
}

// MARK: - The page

struct TalkPage: View {
    let model: IslandModel
    let controller: IslandController
    static let height: CGFloat = 340
    static let foot: CGFloat = 28

    var body: some View {
        if let s = model.talkSession {
            header(s)
            content(s.isBusy).frame(maxWidth: .infinity, maxHeight: .infinity)
            foot(s).frame(height: Self.foot)
        } else { PageHeader(L("La conversación ya no está"), controller); Spacer(minLength: 0) }
    }

    private func header(_ s: LiveSession) -> some View {
        HStack(spacing: 8) {
            Button { controller.back() } label: { Label(s.label, systemImage: "chevron.left").lineLimit(1).frame(maxHeight: .infinity).contentShape(Rectangle()) }
                .buttonStyle(.island).accessibilityLabel(L("Volver. ") + s.label)
            if s.title != nil { Text(s.project).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
            Spacer(minLength: 8)
            IslandButton(L("Ir")) { controller.visit(s) }.help("Abrir su terminal").accessibilityLabel(L("Ir a \(s.label)"))
        }
        .frame(height: 30)
    }

    /// `busy`: its last step is said at the foot.
    @ViewBuilder private func content(_ busy: Bool) -> some View {
        if !model.quotes { hint(L("Oculta mientras dura la llamada")) }
        else if let t = model.talk, !t.pieces.isEmpty {
            let said = busy && t.doing != nil ? Array(t.pieces.dropLast()) : t.pieces
            #if TESTING
            Color.clear.overlay(alignment: .bottom) { TalkText(pieces: said).fixedSize(horizontal: false, vertical: true) }.clipped()      // the pictures of the tests cannot draw a ScrollView
            #else
            ScrollView { TalkText(pieces: said).padding(.vertical, 6) }.defaultScrollAnchor(.bottom)
            #endif
        } else { hint(model.talkMissing || model.talk != nil ? L("Todavía no hay nada que leer aquí") : L("Leyendo…")) }
    }
    private func hint(_ t: String) -> some View { Text(t).foregroundStyle(.white.opacity(0.5)) }

    /// What it is doing now, and the button if it asks for something.
    private func foot(_ s: LiveSession) -> some View {
        let ask = AskCenter.shared.pending(s), lost = model.lost == s.sessionId, failed = model.failure(s) != nil, open = model.sessions.contains { $0.sessionId == s.sessionId }
        let doing = s.isBusy && model.quotes ? model.talk?.doing : nil
        return HStack(spacing: 8) {
            if s.isBusy, open { PixelRunner(pixel: 1.5, seed: s.pid) } else if s.isWaiting, open { Image(systemName: "bubble.left.fill").font(.system(size: 11)).foregroundStyle(Color.waits).accessibilityHidden(true) }
            Text(lost ? L("No encuentro su ventana") : (open ? sessionText(s, done: true, failed: failed) : L("La sesión se cerró"))).fixedSize()
                .foregroundStyle(lost || failed ? Color.orange : (s.isWaiting ? .waits : .white.opacity(s.isBusy ? 0.9 : 0.6)))
            if let doing { Text(verbatim: doing).foregroundStyle(.white.opacity(0.55)).lineLimit(1).truncationMode(.tail) }
            Spacer(minLength: 8)
            if let ask { IslandButton(L("Contestar"), tint: .waits, main: true) { AskCenter.shared.open(ask) } }
        }
        .font(.system(size: 11, weight: .medium))
    }
}

/// What the user wrote, to the right; what Claude did, as it wrote it.
struct TalkText: View, Equatable {
    private static func short(_ t: String) -> String { t.count > 900 ? t.prefix(900) + "…" : t }
    let pieces: [SessionTalk.Piece]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, p in
                switch p {
                case .user(let t):
                    Text(verbatim: Self.short(t)).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 7).background(.white.opacity(0.14), in: .rect(cornerRadius: 12))
                        .padding(.leading, 70).frame(maxWidth: .infinity, alignment: .trailing).accessibilityLabel(L("Tú: ") + t)
                case .claude(let t): AnswerText(text: t, selectable: false).foregroundStyle(.white.opacity(0.92))
                case .steps(let n, let last):
                    HStack(spacing: 6) {
                        Image(systemName: "hammer").font(.system(size: 9)).accessibilityHidden(true)
                        Text(verbatim: (n > 1 ? L("\(n) pasos") + " · " : "") + last).lineLimit(1)
                    }
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                case .note(let t): Text(verbatim: t).font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
                }
            }
        }
        .font(.system(size: 12)).multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
