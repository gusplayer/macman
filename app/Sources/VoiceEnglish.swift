import Foundation

// The same orders as VoiceOrder.swift and SpokenTask.swift, said in English. Used when the dictation
// language is English, whatever language the app shows. The same rule: in doubt it is a question.

extension VoiceOrder {
    static func english(_ said: String, sessions: [LiveSession] = [], apps: [String] = [], projects: [CodeProject] = [], now: Date = Date()) -> VoiceOrder {
        if let task = SpokenTask.english(said, sessions: sessions, projects: projects) { return task }
        let t = plainEnglish(said), w = t.split(separator: " ").map(String.init)
        guard !w.isEmpty else { return .nothing }
        func has(_ p: String) -> Bool { t.range(of: "\\b(?:\(p))\\b", options: .regularExpression) != nil }
        func starts(_ p: String) -> Bool { t.range(of: "^(?:\(p))\\b", options: .regularExpression) != nil }
        func only(_ p: String) -> Bool { w.allSatisfy { $0.range(of: "^(?:\(p)|\(small))$", options: .regularExpression) != nil } }

        if only("cancel|never|mind|nevermind|forget|nothing|no|nope|thanks|leave") { return .nothing }
        if only("yes|yeah|yep|sure|confirm\\w*|do|go|ahead|correct") && !only("go") { return .yes }
        if starts("undo|revert|take (?:that|it) back") && only("undo|revert|take|back|last|change") { return .undo }
        if only("help") || starts("what (?:can you do|can i (?:say|ask)|do you (?:do|understand))") { return .help }

        let mac = "computer|laptop|machine|system"
        if starts("what (?:should|can|could|must|do) i (?:need to |have to )?(?:improve|fix|optimi[sz]e)")
            && only("what|should|can|could|must|do|i|need|have|improve|fix|optimi[sz]e|" + mac) { return .scan }

        let it = "(?:(?:the|my|this) )?(?:mac|macbook|computer|laptop|screen|display|it)"
        if starts("(?:stop|quit|cancel|disable|turn off|end) .*(?:awake|keeping)|(?:you )?(?:dont|do not|no longer|no need to|can stop)(?: need to| have to)? (?:keep|stay)\\w* .*awake|(?:dont|do not) (?:keep|stay) awake|(?:let|allow) \(it) (?:to )?(?:go to )?sleep|(?:\(it)|you) (?:can|may) (?:go to )?sleep") { return .awakeOff }
        if starts("(?:keep|leave|make) (?:\(it) )?(?:stay )?(?:awake|on|running|up)|stay (?:awake|on|up)|awake|(?:dont|do not|never) let \(it) (?:go to sleep|fall asleep|sleep|turn off|shut down|suspend)|(?:dont|do not|never) (?:go to sleep|fall asleep|sleep|suspend)|(?:prevent|stop|keep) \(it) (?:from )?(?:sleeping|going to sleep|falling asleep|turning off)") {
            switch spanEnglish(t, now: now) {
            case .unsaid: return .awake(3600)
            case .unclear: return .awakeHowLong
            case .forever: return .awake(nil)
            case .seconds(let s): return .awake(s)
            }
        }

        if let p = PomodoroOrder.english(t) { return .pomodoro(p) }

        if starts("how\\w*|what|whats|status|tell me") {
            let quantity = "how|hows|much|many|what|whats|is|are|there|left|free|available|remaining|have|has|got|do|does|i|used|using|use|usage|being|level|status|full|charge|charged|percentage|load|busy|tell|doing"
            for (topic, words) in [(Topic.memory, "memory|ram"), (.disk, "disk|drive|space|storage|ssd"), (.battery, "battery"), (.cpu, "cpu|processor")]
            where has(words) && only(quantity + "|" + words) { return .status(topic) }
            if starts("how many"), has("sessions?|agents?"), only(quantity + "|sessions?|open|active|working|running|waiting|ai|claude|agents?") { return .status(.sessions) }
            if starts("hows|how (?:is|are)|status") && w.count > 1 && only(quantity + "|everything|things|going|" + mac) { return .status(.all) }
        }
        if starts("why|what\\w*|how\\w*|which|when|who\\w*|where\\w*|is|are|am|does|did|do (?:i|you|we)|have i|can i|should|explain|tell me|recommend|suggest|list") { return .ask }

        // profiles: "meeting mode", never "the meeting" alone in the middle of something else
        let profiles: [(IslandProfile, String)] = [(.meeting, "meeting|call"), (.coding, "coding|code|programming|development|dev|work"), (.battery, "battery|low power|power saving|saver"), (.normal, "normal|default")]
        let any = profiles.map(\.1).joined(separator: "|")
        if has("mode|profile") {
            if starts("exit|leave|quit|disable|turn off|end|stop") {
                return only("exit|leave|quit|disable|turn|off|end|stop|mode|profile|low|power|saving|" + any) ? .profile(.normal) : .ask
            }
            if starts("mode|profile|set|activate|enable|switch|change|use|turn on|go|enter|start|back|put|" + any),
               let p = profiles.first(where: { has("(?:\($0.1)) (?:mode|profile)|(?:mode|profile) (?:to |for )?(?:\($0.1))") }) { return .profile(p.0) }
        }
        if starts("(?:im|i am)(?: going| getting)? (?:in|into|to|on|joining|entering) (?:a |the |my )?(?:meeting|call)$") { return .profile(.meeting) }
        if starts("(?:(?:im|i am) (?:out of|done with)|i (?:just )?(?:left|finished)|finished) (?:a |the |my )?(?:meeting|call)$|(?:the |my )?(?:meeting|call) (?:is over|is done|ended|finished)$") { return .profile(.normal) }

        // the whole Mac and nothing but the Mac
        let look = "scan\\w*|check\\w*|diagnos\\w+|analy[sz]\\w+|review|inspect\\w*"
        if starts("(?:(?:do|run|start|perform|make|give) (?:me )?)?(?:(?:a|an|the|my) )?(?:(?:full|quick|complete) )?(?:\(look))")
            && only("do|run|start|perform|make|give|up|full|quick|complete|everything|\(look)|" + mac) { return .scan }
        if starts("shut (?:\\w+ ){0,2}down|(?:turn|power|switch) (?:\\w+ ){0,2}off") && only("shut|turn|power|switch|down|off|" + mac) { return .power(.shutDown) }
        if starts("restart|reboot") && only("restart|reboot|" + mac) { return .power(.restart) }
        if starts("sleep|go|put|send|suspend") && has("sleep|suspend") && only("sleep|go|put|send|suspend|mode|" + mac) { return .power(.sleep) }

        if starts("clean\\w*|clear\\w*|free|purge") && has("memory|ram") && !has("cache\\w*") && only("clean\\w*|clear\\w*|free|purge|up|memory|ram|" + mac) { return .page(.memory) }
        if starts("clean\\w*|clear\\w*|free|(?:delete|remove|empty|wipe) (?:the |my )?(?:cache\\w*|junk|temp|temporary files)")
            && only("clean\\w*|clear\\w*|free|up|delete|remove|empty|wipe|cache\\w*|junk|temp|temporary|files|space|disk|storage|memory cache|" + mac) { return .clean }

        if starts("close|quit|exit") {
            if has("sessions") && has("idle|sleeping|inactive|dormant|asleep") { return .closeIdle }
            let rest = squash(dropEnglish(t, "close|quit|exit|app|application|program|session|project"))
            guard !rest.isEmpty else { return .ask }          // "close it": which one, the conversation says
            if !has("sessions?"), let app = apps.first(where: { squash(plain($0)) == rest }) { return .quit(app) }
            let like = apps.filter { rest.count >= 4 && squash(plain($0)).hasPrefix(rest) }
            if !has("sessions?"), like.count == 1, !sessions.contains(where: { squash(plain($0.project)) == rest }) { return .quit(like[0]) }
            let named = sessions.filter { squash(plain($0.project)) == rest }
            return named.count == 1 ? .closeSession(named[0].id) : .ask
        }

        let go = "go|take|open|show|switch|jump|bring|see|view|return|move|lets", what = "|session|project|tab|window"
        let bare = dropEnglish(t, go + what), project = squash(bare)
        let words = strip(t, go + what).split(separator: " ")
        let names = Set((0...max(0, words.count - 1)).map { words.dropFirst($0).joined() }.filter { $0.count >= 2 && $0.hasSuffix(project) })
        if starts(go) || w.count <= 3 {
            if let s = sessions.first(where: { names.contains(squash(plain($0.project))) }) { return .session(s.id) }
        }
        guard starts(go) || w.count <= 3 else { return .ask }
        if has("session|one") && has("wait\\w*|pending|asking|needs") { return .waitingSession }
        let places: [(String, VoiceOrder)] = [
            ("ports?|servers?", .ports), ("memory|ram", .page(.memory)), ("cpu|processor", .page(.cpu)), ("disk|space|storage", .page(.disk)),
            ("sessions", .page(.sessions)), ("profiles", .page(.profiles)), ("power|energy", .page(.power)), ("pomodoro", .page(.pomodoro)), ("settings|preferences|configuration", .section(.settings)),
            ("accounts?|limits?", .section(.accounts)), ("projects|data|databases", .section(.projects)), ("protection|security", .section(.protection)),
            ("performance", .section(.performance)), ("home", .section(.home))]
        for (p, order) in places where bare.split(separator: " ").allSatisfy({ $0.range(of: "^(?:\(p)|open|\(small))$", options: .regularExpression) != nil }) && has(p) { return order }
        if starts(go), project.count >= 4 {
            let near = sessions.map { ($0.id, distance(project, squash(plain($0.project)))) }.filter { $0.1 <= max(1, project.count / 4) }
            if let best = near.min(by: { $0.1 < $1.1 }) { return .session(best.0) }
        }
        return .ask
    }

    private static let small = "the|a|an|my|your|this|that|me|to|it|of|on|in|into|at|for|now|please|just|right|and|some|mac|macbook"

    /// Lower case, "don't" as one word, no punctuation, and without the courtesies at both ends.
    static func plainEnglish(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")).lowercased()
        t = t.replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "(\\d)[.](\\d)", with: "$1 point $2", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\b([ap])\\.m\\b", with: "$1m", options: .regularExpression)
        t = t.replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let opening = "^(?:\(SpokenTask.courtesy))(?: |$)"
        while let r = t.range(of: opening, options: .regularExpression), !r.isEmpty { t.removeSubrange(r) }
        while let r = t.range(of: "(?:^| )(?:please|thanks|thank you|mac ?man)$", options: .regularExpression), !r.isEmpty { t.removeSubrange(r) }
        return t
    }

    private static func dropEnglish(_ t: String, _ words: String) -> String {
        strip(t, words).split(separator: " ").drop { $0.range(of: "^(?:\(small))$", options: .regularExpression) != nil }.joined(separator: " ")
    }

    // MARK: how long

    private static let englishNumbers: [String: Double] = {
        let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
                     "seventeen", "eighteen", "nineteen", "twenty"]
        var d = Dictionary(uniqueKeysWithValues: small.enumerated().map { ($1, Double($0)) })
        for (w, n) in ["thirty": 30.0, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90] { d[w] = n }
        return d
    }()

    /// "thirty five", "a hundred and twenty", "one point five". nil: not a number.
    private static func englishNumber(_ w: ArraySlice<String>) -> Double? {
        let parts = w.split(separator: "point", omittingEmptySubsequences: false)
        func whole(_ p: ArraySlice<String>) -> Double? {
            var total = 0.0, some = false
            for x in p {
                if x == "hundred" { total = max(1, total) * 100 } else if let n = Double(x) ?? englishNumbers[x] { total += n } else if x == "and" || x == "a" { continue } else { return nil }
                some = true
            }
            return some ? total : nil
        }
        if parts.count == 2, let a = whole(parts[0]), let b = whole(parts[1]) { return Double("\(Int(a)).\(Int(b))") }
        return parts.count == 1 ? whole(parts[0]) : nil
    }

    static func spanEnglish(_ t: String, now: Date = Date()) -> Span {
        func has(_ p: String) -> Bool { t.range(of: "\\b(?:\(p))\\b", options: .regularExpression) != nil }
        if has("forever|always|all (?:day|night)|indefinitely|no limit|without (?:a )?limit|until i .*|until further notice") { return .forever }
        let w = t.split(separator: " ").map(String.init)
        if let i = w.firstIndex(where: { ["until", "till", "til"].contains($0) }) { return clockEnglish(Array(w[(i + 1)...]), now: now).map { .seconds($0) } ?? .unclear }
        guard has("hours?|minutes?|mins?|hrs?") else { return .unsaid }
        // from the first word of the time on: "for", or the start of the number
        var total = 0.0, from = w.lastIndex(of: "for").map { $0 + 1 } ?? 0, last = 0.0
        for (i, x) in w.enumerated() where i >= from {
            let unit = x.range(of: "^(?:hours?|hrs?)$", options: .regularExpression) != nil ? 3600.0 : (x.range(of: "^(?:minutes?|mins?)$", options: .regularExpression) != nil ? 60 : 0)
            guard unit > 0 else { continue }
            let before = w[from..<i].joined(separator: " ")
            func ends(_ p: String) -> Bool { before.range(of: "(?:^| )(?:\(p))$", options: .regularExpression) != nil }
            let n: Double?
            if ends("three quarters of an") { n = 0.75 } else if ends("quarter (?:of )?an") { n = 0.25 } else if ends("half an|half a|half") && !ends("and a half") { n = 0.5 }
            else if ends("couple(?: of)?") { n = 2 } else if ends("and a half") {                       // "two and a half hours"
                n = numberEnding(w[from..<i].dropLast(3)).map { $0 + 0.5 }
            } else { n = numberEnding(w[from..<i]) ?? (ends("an|a|one") ? 1 : nil) }
            guard let n else { return .unclear }              // "a few hours"
            total += n * unit
            last = unit
            from = i + 1
        }
        let rest = w[from...].joined(separator: " ")           // "an hour and a half"
        if rest.hasPrefix("and a half") { total += last / 2 } else if rest.hasPrefix("and a quarter") { total += last / 4 }
        return total > 0 ? .seconds(min(total, 86400)) : .unclear
    }

    /// The longest number that ends where the words end.
    private static func numberEnding(_ w: ArraySlice<String>) -> Double? {
        for i in w.indices where !["and", "a", "point"].contains(w[i]) || (w[i] == "a" && w.indices.contains(i + 1) && w[i + 1] == "hundred") {
            if let n = englishNumber(w[i...]) { return n }
        }
        return nil
    }

    /// Seconds until "half past five", "five thirty pm", "a quarter to six", "noon".
    private static func clockEnglish(_ words: [String], now: Date) -> Double? {
        var w = words.filter { !["at", "around", "about", "oclock", "o", "clock", "the", "in", "this"].contains($0) }
        guard !w.isEmpty else { return nil }
        let late = !Set(w).isDisjoint(with: ["pm", "afternoon", "evening", "night", "tonight"]), early = !Set(w).isDisjoint(with: ["am", "morning"])
        w.removeAll { ["pm", "am", "afternoon", "evening", "night", "tonight", "morning", "tomorrow"].contains($0) }
        var minutes: Double, both = false
        if w == ["noon"] || w == ["midday"] { minutes = 720 } else if w == ["midnight"] { minutes = 1440 } else {
            var extra = 0.0
            if let i = w.firstIndex(where: { ["past", "to", "after"].contains($0) }) {
                let part = w[..<i].filter { $0 != "a" && $0 != "minutes" }
                guard let n = part == ["half"] ? 30 : (part == ["quarter"] ? 15 : englishNumber(part[...])) else { return nil }
                extra = w[i] == "to" ? -n : n
                w.removeFirst(i + 1)
            }
            guard let first = w.first, let h = Double(first) ?? englishNumbers[first], (1...23).contains(h), h == h.rounded() else { return nil }
            if w.count > 1 {
                guard extra == 0, let n = englishNumber(w[1...].filter { $0 != "oh" }[...]) else { return nil }
                extra = n
            }
            guard abs(extra) < 60 else { return nil }
            var hour = h
            if late, h < 12 { hour += 12 } else if h == 12, early || (late && words.contains(where: { $0.hasSuffix("night") })) { hour = 24 }
            both = !late && !early && h <= 12
            minutes = hour * 60 + extra
        }
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        let current = Double(c.hour! * 60 + c.minute!) + Double(c.second!) / 60
        return (both ? [minutes, minutes + 720] : [minutes]).map { m in
            let left = (m - current).truncatingRemainder(dividingBy: 1440)
            return (left > 0 ? left : left + 1440) * 60
        }.min()
    }
}

extension SpokenTask {
    static let courtesy = "hey|hi|hello|ok|okay|alright|please|mac ?man|(?:can|could|would|will) you|i (?:want|need) you to|i (?:want|need) to|i ?d like (?:you )?to|i want|i need"
    private static let place = "(?:session|terminal|tab|agent|chat|project|repo|repository|folder)"

    /// "Tell macman to run the tests", "open Claude in macman and review the errors". nil: some other order.
    static func english(_ said: String, sessions: [LiveSession], projects: [CodeProject]) -> VoiceOrder? {
        var r = Reader(said, stops: ["to", "that", "and"])
        r.pause()
        while r.take("(?:\(courtesy)|i['’]d like (?:you )?to)\\b") { r.pause() }

        if r.next("(?:tell|ask) (?:me|us|why|how|what|if|whether|when|where|who|which)\\b") { return nil }      // a question for the assistant
        let asks = r.next("ask\\b"), plain = r.next("(?:send|write|say|type)\\b")
        if r.take("(?:tell|ask|instruct)\\b(?= )") || r.take("(?:send|write|say|type)(?: (?:a |this )?message)? to\\b") {
            r.pause()
            if r.next("(?:the |my )?(?:mac|computer|laptop)\\b(?= (?:to|that|if)\\b)") { return nil }
            var named = !r.take("(?:it|him|her|them|that one)\\b")
            if named {
                _ = r.take("(?:the|my)\\b *")
                let claude = r.next("claude\\b(?! (?:in|on|at) )")      // "tell Claude": any of them
                if r.take("(?:\(place)|claude(?: code)?(?: session)?)\\b") {
                    named = !claude && !r.next("[,:]") && !r.next(" *(?:to|that|if|whether|why|how|what)\\b(?! is in)")
                    r.pause()
                    _ = r.take("(?:that is in|of|in|on|for|at|called|named)\\b *(?:the\\b *)?(?:project\\b *)?")
                }
            }
            if !named {
                let order = r.next(" *to\\b"), text = englishTask(&r)
                return asks && !order || text.isEmpty ? nil : .tell([], text)
            }
            guard let found = find(&r, sessions, projects) else { return plain ? nil : .noSuchPlace(guess(r)) }
            _ = r.take(" *\(place)\\b")                             // "the macman session"
            let text = englishTask(&r)
            guard !text.isEmpty else { return nil }
            switch found {
            case .sessions(let ids): return .tell(ids, text)
            case .project(let path): return .start(path, text)
            }
        }

        let one = "(?:(?:(?:a|another|new) )+session|(?:(?:a|another|new) )*claude(?: code)?(?: session)?)(?: with claude(?: code)?)?\\b"
        guard r.take("(?:open|start|create|launch|begin|run)(?: up)?(?: me)? \(one)") || r.take("(?:a )?new (?:claude(?: code)? )?session\\b") else { return nil }
        let opened = String(r.folded[..<r.at])
        r.pause()
        if r.take("(?:in|on|at|for|inside)\\b *(?:(?:the|my)\\b *)?(?:\(place)\\b *)?") {
            guard let found = find(&r, [], projects + sessions.map { CodeProject(path: $0.cwd) }), case .project(let path) = found else { return .noSuchPlace(guess(r)) }
            _ = r.take(" *\(place)\\b")
            return .start(path, englishTask(&r))
        }
        let text = englishTask(&r)
        return text.isEmpty && opened.contains("claude") && !opened.contains("session") ? nil : .start(nil, text)      // "open Claude": the app of that name, perhaps
    }

    /// "to run the tests" is already an order without its "to".
    private static func englishTask(_ r: inout Reader) -> String {
        r.pause()
        while r.take("(?:and|to|that|(?:tell|ask) it to|with (?:the |this )?(?:task|prompt|order)(?: of| to)?)\\b") { r.pause() }
        return clean(r.rest)
    }
}
