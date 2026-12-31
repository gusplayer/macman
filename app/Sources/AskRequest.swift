import Foundation

// What Claude Code asks through its hook, read for certain or not at all. Pure: tested without files.
// Only what is known in every detail can be answered here; the rest is shown, and answered in the terminal.

struct AskOption: Equatable { let label: String, detail: String }

struct AskQuestion: Equatable {
    let header: String, text: String, multi: Bool, options: [AskOption]
}

struct AskPermission: Equatable {
    /// A piece of what will be done, whole and as it is.
    struct Part: Equatable { let name: String?, text: String; var kind = AskText.Kind.text }
    let tool: String
    let parts: [Part]
    let notes: [String]          // what changes how it runs
    let claim: String?           // the description Claude wrote: it may not match what it does
}

/// Why it is not answered (or not approved) from here.
enum AskBlock: Equatable {
    case hidden, lookalike, unknown, preview, ambiguous, long
    var text: String {
        switch self {
        case .hidden: return L("Trae caracteres invisibles: míralo en la terminal.")
        case .lookalike: return L("Trae letras que pueden parecer otras: míralo en la terminal.")
        case .unknown: return L("Trae algo que Macman no conoce: míralo en la terminal.")
        case .preview: return L("Las opciones traen una vista previa que aquí no cabe: contesta en la terminal.")
        case .ambiguous: return L("Esta pregunta solo se puede contestar en la terminal.")
        case .long: return L("No cabe entero aquí: míralo en la terminal.")
        }
    }
}

struct AskRequest {
    enum Body: Equatable { case questions([AskQuestion]), permission(AskPermission) }
    let session: String
    let cwd: String
    let agent: String?           // set: a subagent asks, and its terminal shows nothing meanwhile
    let agentKind: String?
    let body: Body
    let block: AskBlock?

    /// nil: nothing the island can show. The terminal asks as always.
    init?(_ input: Data) {
        guard let d = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any], d["hook_event_name"] as? String == "PermissionRequest",
              let id = d["session_id"] as? String, let tool = d["tool_name"] as? String, let i = d["tool_input"] as? [String: Any] else { return nil }
        session = id
        cwd = d["cwd"] as? String ?? ""
        agent = d["agent_id"] as? String
        agentKind = d["agent_type"] as? String
        if tool == AskLink.questions {
            guard let q = Self.questions(i) else { return nil }
            (body, block) = (.questions(q.list), q.block)
        } else if AskLink.permissions.contains(tool) {
            guard let p = Self.permission(tool, i) else { return nil }
            (body, block) = (.permission(p.what), p.block ?? (AskText.hidden(cwd) ? .hidden : AskText.lookalike(cwd, .path) ? .lookalike : nil))
        } else { return nil }
    }

    private static func questions(_ i: [String: Any]) -> (list: [AskQuestion], block: AskBlock?)? {
        guard let raw = i["questions"] as? [[String: Any]], !raw.isEmpty else { return nil }
        // too much to read here, and to lay out: the terminal
        let texts = raw.flatMap { q in [q["question"], q["header"]] + ((q["options"] as? [[String: Any]]) ?? []).flatMap { [$0["label"], $0["description"]] } }
        guard texts.reduce(0, { $0 + (($1 as? String)?.utf8.count ?? 0) }) <= AskText.most else { return nil }
        var list: [AskQuestion] = [], block: AskBlock?
        func stop(_ b: AskBlock) { block = block ?? b }
        if Set(i.keys) != ["questions"] { stop(.unknown) }
        for q in raw {
            guard let text = q["question"] as? String, let options = q["options"] as? [[String: Any]], !options.isEmpty else { return nil }
            if !Set(q.keys).isSubset(of: ["question", "header", "options", "multiSelect"]) || q["multiSelect"] != nil && q["multiSelect"] as? Bool == nil { stop(.unknown) }
            for o in options {
                if (o["preview"] as? String)?.isEmpty == false { stop(.preview) }
                if o["label"] as? String == nil || !Set(o.keys).isSubset(of: ["label", "description", "preview"]) { stop(.unknown) }
            }
            list.append(AskQuestion(header: q["header"] as? String ?? "", text: text, multi: q["multiSelect"] as? Bool ?? false,
                                    options: options.map { AskOption(label: $0["label"] as? String ?? "", detail: $0["description"] as? String ?? "") }))
        }
        if list.flatMap({ q in [q.text, q.header] + q.options.flatMap { [$0.label, $0.detail] } }).contains(where: AskText.hidden) { stop(.hidden) }
        // the answer goes by the text of its question, and several labels travel joined by commas
        if Set(list.map(\.text)).count < list.count || list.contains(where: { q in Set(q.options.map(\.label)).count < q.options.count || q.multi && q.options.contains { $0.label.contains(",") } }) { stop(.ambiguous) }
        return (list, block)
    }

    private static func permission(_ tool: String, _ i: [String: Any]) -> (what: AskPermission, block: AskBlock?)? {
        var known: Set<String> = [], strange = false
        func text(_ k: String) -> String? {
            known.insert(k)
            if let v = i[k], !(v is String) { strange = true }
            return i[k] as? String
        }
        func flag(_ k: String) -> Bool {
            known.insert(k)
            guard let v = i[k] else { return false }
            if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            strange = true
            return false
        }
        func number(_ k: String) -> Int? {
            known.insert(k)
            if let v = i[k], !(v is NSNumber) { strange = true }
            return (i[k] as? NSNumber)?.intValue
        }
        var parts: [AskPermission.Part] = [], notes: [String] = []
        let claim: String?
        switch tool {
        case "Bash", "Monitor":
            guard let c = text("command") else { return nil }
            parts = [.init(name: nil, text: c, kind: .command)]
            claim = text("description")
            if tool == "Bash" {
                _ = number("timeout")
                if flag("run_in_background") { notes.append(L("en segundo plano")) }
                if flag("dangerouslyDisableSandbox") { notes.append(L("fuera del entorno aislado")) }
            } else {
                _ = number("timeout_ms")
                notes.append(flag("persistent") ? L("en segundo plano, sin límite de tiempo") : L("en segundo plano"))
            }
        case "Edit":
            guard let f = text("file_path"), let old = text("old_string"), let new = text("new_string") else { return nil }
            parts = [.init(name: nil, text: f, kind: .path), .init(name: L("Quita"), text: old), .init(name: L("Pone"), text: new)]
            if flag("replace_all") { notes.append(L("todas las veces que aparezca")) }
            claim = text("description")
        case "Write":
            guard let f = text("file_path"), let c = text("content") else { return nil }
            parts = [.init(name: nil, text: f, kind: .path), .init(name: L("Contenido"), text: c)]
            claim = text("description")
        case "NotebookEdit":
            guard let f = text("notebook_path"), let c = text("new_source") else { return nil }
            parts = [.init(name: nil, text: f, kind: .path), .init(name: L("Contenido"), text: c)]
            notes = [text("edit_mode"), text("cell_type"), text("cell_id")].compactMap { $0 }
            claim = nil
        case "WebFetch":
            guard let u = text("url") else { return nil }
            parts = [.init(name: nil, text: u, kind: .path)] + (text("prompt").map { [.init(name: L("Para"), text: $0)] } ?? [])
            _ = number("offset")
            claim = nil
        default: return nil
        }
        let shown = parts.map(\.text) + notes
        if (shown + [claim ?? ""]).reduce(0, { $0 + $1.utf8.count }) > AskText.most {
            func start(_ s: String) -> String { String(s.prefix(AskText.start)) }
            return (AskPermission(tool: tool, parts: parts.map { .init(name: $0.name, text: start($0.text)) }, notes: notes.map(start), claim: claim.map(start)), .long)
        }
        var block: AskBlock?
        if shown.contains(where: AskText.hidden) || claim.map(AskText.hidden) == true { block = .hidden }
        else if parts.contains(where: { AskText.lookalike($0.text, $0.kind) }) || notes.contains(where: { AskText.lookalike($0, .text) }) { block = .lookalike }
        else if strange || !Set(i.keys).isSubset(of: known) { block = .unknown }
        return (AskPermission(tool: tool, parts: parts, notes: notes, claim: claim), block)
    }
}

/// Text written by a model, on its way to a button that approves it.
enum AskText {
    /// Something in it is not seen: control, direction or zero-width characters, unassigned ones…
    static func hidden(_ s: String) -> Bool { s.contains { !isEmoji($0) && $0.unicodeScalars.contains(where: invisible) } }

    /// More than this does not fit on any screen: it is not measured, only its beginning is shown and the terminal has the rest.
    static let most = 8_000, start = 1_500

    enum Kind { case command, path, text }

    /// Where one sign for another is another thing: only what nobody would take for something else. What is not on
    /// the list is seen in the terminal, however harmless it may be. Dashes, dots and the like are punctuation in a
    /// text, and in a command or a path another file: `bash post—install.sh`. In a command they are taken only
    /// inside a message, which for the shell is one word and for everybody else, prose.
    static func lookalike(_ s: String, _ kind: Kind = .command) -> Bool {
        let c = Array(s), text = kind == .text ? [0..<c.count] : (kind == .path ? [] : messages(s)), last = c.lastIndex(of: "!") ?? -1
        for i in c.indices where !plain(c[i]) {
            guard text.contains(where: { $0.contains(i) }), punctuation(c[i], i > 0 ? c[i - 1] : nil, i + 1 < c.count ? c[i + 1] : nil) || c[i].unicodeScalars.first?.value == 0xA1 && i < last else { return true }
        }
        return !quotesMatch(c)
    }

    /// The messages of a command, by the place of their characters: what follows -m, --title… in quotes and without
    /// anything the shell would run, or in the heredoc Claude Code writes its commits with.
    private static let message = try! NSRegularExpression(pattern: #"(?<=\s)(?:-m|-am|--message|--title|--body|--notes)[ =](?:"([^"`$\\]*)"|'([^']*)'|"\$\(cat <<'EOF'\n(?!EOF\n)((?:(?!\nEOF\n)[^"])*)\nEOF\n\s*\)")"#)
    /// What may come before one: whole words and whole quotes. With anything that could make a quote that opens look
    /// like one that closes (a comment, an escape, another heredoc), it is not taken for a message.
    private static let lead = try! NSRegularExpression(pattern: ##"^(?:[^"'`\\#<$]|"[^"`$\\]*"|'[^']*')*$"##)
    /// The command it belongs to is one that keeps it as text: `bash -m "…"` and `python3 -m "…"` run it.
    private static func writes(_ before: Substring) -> Bool {
        let bare = before.replacingOccurrences(of: #""[^"]*"|'[^']*'"#, with: "q", options: .regularExpression)
        // before it, whole commands of plain words: a "!", a bracket or a ">" would make "git" a word of another one
        guard bare.range(of: #"^(?:[A-Za-z0-9_./~+=:,@%\s-]|;|&&)*$"#, options: .regularExpression) != nil else { return false }
        let last = bare.split(omittingEmptySubsequences: false, whereSeparator: { ";&\n".contains($0) }).last ?? ""
        return last.range(of: #"^\s*(git( -C \S+)? (commit|tag|merge)|gh (pr|issue|release))(\s|$)"#, options: .regularExpression) != nil
    }
    private static func messages(_ s: String) -> [Range<Int>] {
        message.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            guard lead.firstMatch(in: s, range: NSRange(location: 0, length: m.range.location)) != nil, let start = Range(NSRange(location: 0, length: m.range.location), in: s), writes(s[start]) else { return nil }
            // bash 3.2 takes the first ")" of the heredoc for the end of $( and runs what comes after it
            if let r = Range(m.range(at: 3), in: s), case let b = Set(s[r].utf8), b.contains(UInt8(ascii: ")")), b.contains(UInt8(ascii: "$")) || b.contains(UInt8(ascii: "`")) { return nil }
            return (1...3).lazy.compactMap { Range(m.range(at: $0), in: s) }.first.map { r in
                let from = s.distance(from: s.startIndex, to: r.lowerBound)
                return from..<from + s.distance(from: r.lowerBound, to: r.upperBound)
            }
        }
    }

    /// With what is not seen written out.
    static func shown(_ s: String) -> String {
        guard hidden(s) else { return s }
        return s.map { c in
            isEmoji(c) ? String(c) : c.unicodeScalars.map { invisible($0) ? "‹U+" + String(format: "%04X", $0.value) + "›" : String($0) }.joined()
        }.joined()
    }

    private static func invisible(_ u: Unicode.Scalar) -> Bool {
        if u == "\n" || u == "\t" { return false }
        if u.properties.isDefaultIgnorableCodePoint || u.value == 0x2800 { return true }
        switch u.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return true
        default: return false
        }
    }

    /// Letters that pass for an ASCII one, for two of them, or for one with a quote after it.
    private static let odd: Set<UInt32> = [0x10F, 0x131, 0x132, 0x133, 0x138, 0x13E, 0x149, 0x165, 0x17F]
    private static let signs: Set<UInt32> = [
        0xBF, 0xBA, 0xAA, 0xB0, 0xA7, 0xA9, 0xAE, 0x2122, 0x20AC, 0xA3, 0xA5, 0xBD, 0xBC, 0xBE, 0xB2, 0xB3, 0xB9, 0xB1, 0x2265, 0x2264, 0x2260, 0x2248,      // ¿ºª°§©®™€£¥½¼¾²³¹±≥≤≠≈
        0x221E, 0x2192, 0x2190, 0x2191, 0x2193, 0x2194, 0x21D2, 0x2713, 0x2714, 0x2717, 0x2718, 0x2605, 0x2606, 0x25CF, 0x25A0, 0x25A1, 0x25B6, 0x251C, 0x2514, 0x250C, 0x2510, 0x2518, 0x2524, 0x252C, 0x2534, 0x253C,      // ∞→←↑↓↔⇒✓✔✗✘★☆●■□▶├└┌┐┘┤┬┴┼
    ]
    private static let emojiSigns: Set<UInt32> = [0x2755, 0x2757, 0x2753, 0x2754, 0x2795, 0x2796, 0x3030, 0x1F4B2, 0x2733, 0x2734, 0x2747, 0x2716, 0x25AA, 0x25AB, 0x25FD, 0x25FE]          // ! ? + - ~ $ * x .

    private static func plain(_ c: Character) -> Bool {
        let raw = Array(c.unicodeScalars)
        if raw.count == 1, raw[0].isASCII { return c == "\n" || c == "\t" || (0x20..<0x7F).contains(raw[0].value) }
        if isEmoji(c) { return raw[0].isASCII ? (0x30...0x39).contains(raw[0].value) : !emojiSigns.contains(raw[0].value) }          // a key with # or * is still one for the shell
        // As it came, before joining anything: U+037E is a ";" to whoever normalises it, and not to the shell.
        // Two are a letter and its accent, as macOS writes file names.
        let one = Array(String(c).precomposedStringWithCanonicalMapping.unicodeScalars)
        guard one.count == 1, let u = one.first, raw.count == 1 ? raw[0] == u : raw.count == 2 && raw[0].isASCII && raw[0].properties.isAlphabetic else { return false }
        if signs.contains(u.value) { return true }
        switch u.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter: return (u.value <= 0x17F || (0x218...0x21B).contains(u.value)) && !odd.contains(u.value)
        default: return false
        }
    }

    /// Between words, not stuck to one as part of it.
    private static func punctuation(_ c: Character, _ before: Character?, _ after: Character?) -> Bool {
        func gap(_ x: Character?) -> Bool { x.map { $0.isWhitespace || $0 == "\"" || $0 == "'" } ?? true }
        func word(_ x: Character?) -> Bool { x.map { $0.isLetter || $0.isNumber } ?? false }
        func box(_ x: Character?) -> Bool { x?.unicodeScalars.first.map { (0x2500...0x257F).contains($0.value) } ?? false }
        let numbers = before?.isNumber == true && after?.isNumber == true
        guard c.unicodeScalars.count == 1, let u = c.unicodeScalars.first?.value else { return false }
        switch u {
        case 0x2014: return gap(after) || word(before) && word(after)                        // —
        case 0x2013: return gap(before) && gap(after) || numbers                             // –
        case 0xB7, 0x2022, 0x25CB: return gap(before) && gap(after)                          // · • ○
        case 0xD7: return gap(before) && gap(after) || before?.isNumber == true              // ×
        case 0x2019: return word(before) && word(after)                                      // ’
        case 0x2026: return (word(before) || before == "(") && !word(after) && after != "/" && after != "."          // …
        case 0x2500, 0x2550: return (gap(before) || box(before)) && (gap(after) || box(after))                    // ─ ═
        case 0xAB, 0xBB: return true                                                         // «» in pairs: below
        default: return false
        }
    }

    /// One of «» alone passes for << or >>.
    private static func quotesMatch(_ s: [Character]) -> Bool {
        var open = false
        for c in s where c == "«" || c == "»" {
            if (c == "«") == open { return false }
            open.toggle()
        }
        return !open
    }

    /// One emoji and what makes it up, joiners included: "👩‍💻", "⚠️", "1️⃣".
    private static func isEmoji(_ c: Character) -> Bool {
        let u = Array(c.unicodeScalars)
        if u.count == 3, u[1].value == 0xFE0F, u[2].value == 0x20E3 { return "0123456789#*".unicodeScalars.contains(u[0]) }
        func picture(_ s: Unicode.Scalar) -> Bool { s.properties.isEmoji && s.value > 0x238C }
        guard let first = u.first, picture(first), u.count <= 12 else { return false }
        for (i, s) in u.enumerated().dropFirst() where !picture(s) {
            let before = u[i - 1].value
            switch s.value {
            case 0xFE0F: if !picture(u[i - 1]) { return false }
            case 0x200D: if !picture(u[i - 1]) && before != 0xFE0F || i == u.count - 1 { return false }
            default: return false
            }
        }
        return true
    }
}
