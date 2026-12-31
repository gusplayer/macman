import Foundation

// The pomodoro by voice, in both languages. Same rule as the other orders: every word must be one of those
// expected, or it is a question ("haz un pomodoro en React"). A time that is said and not clear is asked, never guessed.

enum PomodoroOrder: Equatable {
    case start(focus: Int?, rest: Int?)        // minutes; nil: not said
    case howLong                               // a time was said, and it is not clear or it is out of range
    case pause, resume, skip, stop, today
    case left(named: Bool)                     // "¿cuánto queda?" alone may be about something else

    /// `t` as VoiceOrder.plain leaves it.
    static func spanish(_ t: String) -> PomodoroOrder? {
        let p = Phrase(t, small: "el|la|los|las|un|una|mi|mis|tu|a|al|de|del|en|lo|me|te|le|se|nos|ya|ahora|mismo|este|y|con|para|que|es|temporizador", heard: "(?:pomo|promo|palmo) ?dor[oa]?(s?)")
        let it = p.has("pomodoro"), rest = "descanso|descansar|pausa"

        if p.starts("(?:dime )?cuant[oa]s? (?:tiempo |minutos )?(?:me |le |nos )?(?:queda|quedan|falta|faltan)")
            && p.only("dime|cuant[oa]s?|tiempo|minutos|quedan?|faltan?|pomodoro|trabajo|terminar|acabar|termine|acabe|final|fin|largo|\(rest)")
            || p.starts("(?:como (?:va|voy)|cuando (?:es|toca|termina|acaba|empieza)|que hora (?:termina|acaba|empieza)|a que hora (?:es|toca|termina|acaba|empieza))") && (it || p.has(rest))
            && p.only("como|va|voy|cuando|hora|toca|termina|acaba|empieza|pomodoro|siguiente|proximo|largo|\(rest)") { return .left(named: it || p.has(rest)) }
        if p.starts("(?:dime )?cuantos pomodoros?") && p.only("dime|cuantos|pomodoros?|llevo|he|hecho|hechos|hice|van|hoy|tengo|termine|terminado|terminados|complete|completado|completados") { return .today }

        let next = p.has("siguiente|proximo")
        if p.starts("salta\\w*|omit\\w+|quita\\w*|termina\\w*|acaba\\w*|corta\\w*|pasa\\w*") && p.has("descanso") && p.only("salta\\w*|omit\\w+|quita\\w*|termina\\w*|acaba\\w*|corta\\w*|pasa\\w*|descanso|largo|pomodoro")
            || it && next && p.only("(?:empiez|empez|inici|comienz|comenz|arranc|pasa|pon|vamos)\\w*|siguiente|proximo|pomodoro") { return .skip }
        guard it else { return nil }

        let pause = "pausa\\w*|para|parar|paralo|deten\\w*|congela\\w*"
        if p.starts(pause) && p.only(pause + "|pomodoro") || p.starts("(?:pon|deja)\\w*") && p.has("en pausa") && p.only("(?:pon|deja)\\w*|pausa|pomodoro") { return .pause }
        if p.starts("(?:continu|sigue|segui|sigamos|reanud|retom|vuelv|volver)\\w*|quita\\w* la pausa") && p.only("(?:continu|sigue|segui|sigamos|reanud|retom|vuelv|volver)\\w*|quita\\w*|pausa|pomodoro") { return .resume }
        if p.starts("(?:termin|acab|quit|cancel|cierr|cerr|elimin|borr|apag|finaliz|olvid)\\w*") && p.only("(?:termin|acab|quit|cancel|cierr|cerr|elimin|borr|apag|finaliz|olvid)\\w*|pomodoro") { return .stop }

        // "un pomodoro", "empieza un pomodoro de 40 minutos con 10 de descanso"
        guard var tail = p.after("^(?:(?:me |te )?(?:empiez|empez|inici|comienz|comenz|arranc|lanz|pon|haz|hac|hag|activ|cre|vamos|prepar)\\w* )?(?:(?:me|te|con|a|hacer|un|el|mi|otro|nuevo) )*pomodoro(?: |$)"),
              tail != "" || p.t != "pomodoro" && p.t != "el pomodoro" else { return nil }
        // what it is for, if it says so; "para mañana a las 9" is not now
        if let r = tail.range(of: "\\b(?:para|mientras) (?:\\w+(?:ar|er|ir|arlo|erlo|irlo))\\b", options: .regularExpression), tail.range(of: "\\b(?:manana|luego|cuando|despues|las|hasta)\\b", options: .regularExpression) == nil { tail.removeSubrange(r.lowerBound...) }
        return started(tail, by: ["con|mas", "y"], breaks: "descansos?|pausas?", filler: "de|del|por|durante|que|dure|un|una|unos|unas|con|y|mas|ya|ahora|mismo|a|nuevo|cada|uno",
                       time: "coma|punto|media|cuartos?|par|horas?|h|minutos?|min", vague: "larg[oa]s?|cort[oa]s?|rato|ratito|poco|buen|hasta|la|las|normal|tarde|noche|siempre") { VoiceOrder.span($0) } minutes: { $0 + " minutos" }
    }

    /// `t` as VoiceOrder.plainEnglish leaves it.
    static func english(_ t: String) -> PomodoroOrder? {
        let p = Phrase(t, small: "the|a|an|my|your|this|that|me|to|it|of|on|in|at|for|now|just|right|with|timer|session", heard: "(?:pomo|promo|palmo|pomme|pom a) ?dor[oa]?(s?)")
        let it = p.has("pomodoro"), rest = "breaks?|rest"

        if p.starts("how (?:much|long|many)|whats left|what is left|when (?:is|does)") && p.has("left|remaining|until|till|longer|ends?|over|break|finish|remains?")
            && p.only("how|much|many|long|longer|time|minutes?|is|are|does|do|i|have|got|there|left|remaining|remains?|until|till|before|next|ends?|over|finish\\w*|whats|what|when|pomodoro|\(rest)")
            || p.starts("hows|how is") && it && p.only("hows|how|is|going|doing|pomodoro") { return .left(named: it || p.has(rest)) }
        if p.starts("how many pomodoros?") && p.only("how|many|pomodoros?|have|ive|did|i|done|do|finish\\w*|complete\\w*|today|so|far|got") { return .today }

        if p.starts("skip|end|finish|cut|stop|over") && p.has("break|rest") && p.only("skip|end|finish|cut|stop|break|rest|short|long|pomodoro")
            || it && p.has("next") && p.only("start|begin|go|next|pomodoro|lets") { return .skip }
        guard it else { return nil }

        if p.starts("pause|stop|hold|freeze|put") && p.only("pause|stop|hold|freeze|put|pomodoro") { return .pause }
        if p.starts("resume|continue|unpause|carry on|go on|keep|go back") && p.only("resume|continue|unpause|carry|go|keep|going|back|pomodoro") { return .resume }
        if p.starts("end|finish|cancel|quit|close|remove|delete|turn off|kill|exit|clear|forget") && p.only("end|finish|cancel|quit|close|remove|delete|turn|off|kill|exit|clear|forget|pomodoro") { return .stop }

        // "start a 40 minute pomodoro with a 10 minute break": the time goes before or after
        let named = "pomodoro(?: timer| session)?"
        guard p.t.range(of: "^\(named)$|^the \(named)$", options: .regularExpression) == nil,
              let tail = p.after("^(?:(?:start|begin|set|set up|launch|run|do|make|create|give me|put|lets do|lets start|kick off|activate|turn on|time for) )?(?:(?:a|the|another|new|my|me|up) )*(?=.*\\bpomodoro\\b)") else { return nil }
        let text = tail.replacingOccurrences(of: "\\b\(named)\\b", with: " ", options: .regularExpression).replacingOccurrences(of: "\\b(hour|minute)s? long\\b", with: "$1", options: .regularExpression)
        return started(text, by: ["with", "and|plus"], breaks: rest, filler: "a|an|of|for|with|and|plus|that|lasts|lasting|now|right|just|please|one|to|each",
                       time: "point|half|quarters?|couple|hundred|hours?|hrs?|minutes?|mins?", vague: "long|short|quick|big|few|some|while|bit|until|till|normal|pm|am|noon|midnight|past") { VoiceOrder.spanEnglish($0) } minutes: { $0 + " minutes" }
    }

    /// What is left of the order is its time, and perhaps the one of the break. nil: there is something else in it.
    private static func started(_ tail: String, by: [String], breaks: String, filler: String, time: String, vague: String, span: (String) -> VoiceOrder.Span, minutes unit: (String) -> String) -> PomodoroOrder? {
        func matches(_ s: String, _ p: String) -> Bool { s.range(of: "^(?:\(p))$", options: .regularExpression) != nil }
        let words = tail.split(separator: " ").map(String.init)
        func number(_ w: String) -> Bool { if case .seconds = span(unit(w)) { return true }; return Double(w) != nil }
        guard words.allSatisfy({ matches($0, "\(filler)|\(time)|\(vague)|\(breaks)") || number($0) }) else { return nil }
        /// nil: not said. Without a unit, minutes: what else could it be.
        func read(_ s: Substring) -> VoiceOrder.Span {
            let l = s.split(separator: " ").map(String.init)
            if l.contains(where: { matches($0, vague) }) { return .unclear }
            if l.allSatisfy({ matches($0, filler + "|" + breaks) }) { return .unsaid }
            let t = l.filter { !matches($0, breaks) }, got = span(t.joined(separator: " "))
            guard got == .unsaid else { return got }
            let bare = t.drop { matches($0, filler) }.reversed().drop { matches($0, filler) }.reversed()      // "10 de" descanso
            return span(unit(bare.joined(separator: " ")))
        }
        var work = tail[...], pause: Substring?
        if words.contains(where: { matches($0, breaks) }) {
            for b in by where pause == nil {
                if let r = tail.range(of: "^.*\\b(?:\(b))\\b(?=.*\\b(?:\(breaks))\\b)", options: .regularExpression),
                   let cut = tail[..<r.upperBound].range(of: "\\b(?:\(b))$", options: .regularExpression) { (work, pause) = (tail[..<cut.lowerBound], tail[r.upperBound...]) }
            }
            if pause == nil { return .howLong }
        }
        func whole(_ s: VoiceOrder.Span, _ range: ClosedRange<Int>) -> Int?? {
            if s == .unsaid { return .some(nil) }
            guard case .seconds(let n) = s, range.contains(Int((n / 60).rounded())) else { return nil }
            return Int((n / 60).rounded())
        }
        guard let focus = whole(read(work), Pomodoro.focusRange), let rest = whole(pause.map(read) ?? .unsaid, Pomodoro.restRange) else { return .howLong }
        return focus == nil && rest != nil ? .howLong : .start(focus: focus, rest: rest)
    }

    /// The text with the name written as it is, however it was heard.
    private struct Phrase {
        let t: String, w: [String], small: String
        init(_ said: String, small: String, heard: String) {
            t = said.replacingOccurrences(of: "\\b\(heard)\\b", with: "pomodoro$1", options: .regularExpression)
            w = t.split(separator: " ").map(String.init)
            self.small = small
        }
        func has(_ p: String) -> Bool { t.range(of: "\\b(?:\(p))\\b", options: .regularExpression) != nil }
        func starts(_ p: String) -> Bool { t.range(of: "^(?:\(p))\\b", options: .regularExpression) != nil }
        func only(_ p: String) -> Bool { w.allSatisfy { $0.range(of: "^(?:\(p)|\(small))$", options: .regularExpression) != nil } }
        func after(_ p: String) -> String? { t.range(of: p, options: .regularExpression).map { String(t[$0.upperBound...]) } }
    }
}
