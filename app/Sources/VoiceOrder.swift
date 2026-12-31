import Foundation

// What the user asks Macman with the order key. The everyday orders are understood here, on this Mac
// and at once; anything else is a question for the user's own assistant (VoiceReply.swift).
// Pure, so the phrases can be tested. When in doubt it is a question: an order must be plain.

enum VoiceOrder: Equatable {
    enum Topic: Equatable { case memory, cpu, disk, battery, sessions, all }
    case nothing, help, yes, undo
    case profile(IslandProfile)
    case awake(Double?), awakeOff              // seconds; nil: no end
    case awakeHowLong                          // a time was said and not understood: never guess it
    case session(String), waitingSession       // its id
    case page(IslandPage), section(Section)
    case pomodoro(PomodoroOrder)
    case ports, scan, clean, closeIdle, closeSession(String)
    case tell([String], String)                // sessions it may be for (none: not said), and the task
    case start(String?, String)                // a new one in a folder
    case noSuchPlace(String)
    case power(PowerAction)
    case quit(String)                          // the app's name as given in `apps`
    case status(Topic)
    case ask

    static func parse(_ said: String, sessions: [LiveSession] = [], apps: [String] = [], projects: [CodeProject] = [], language: String = "es", now: Date = Date()) -> VoiceOrder {
        if language == "en" { return english(said, sessions: sessions, apps: apps, projects: projects, now: now) }
        if let task = SpokenTask.parse(said, sessions: sessions, projects: projects) { return task }
        let t = plain(said), w = t.split(separator: " ").map(String.init)
        guard let first = w.first else { return .nothing }
        func has(_ p: String) -> Bool { t.range(of: "\\b(?:\(p))\\b", options: .regularExpression) != nil }
        func starts(_ p: String) -> Bool { t.range(of: "^(?:\(p))\\b", options: .regularExpression) != nil }
        /// Nothing else was said: "apaga el Mac", but not "apaga el servidor del Mac".
        func only(_ p: String) -> Bool { w.allSatisfy { $0.range(of: "^(?:\(p)|\(small))$", options: .regularExpression) != nil } }

        if only("cancela|cancelalo|olvidalo|nada|dejalo|no|gracias") { return .nothing }
        if only("si|confirm\\w+|dale|hazlo|adelante|claro|correcto") { return .yes }
        if only("deshacer|deshaz|deshazlo|quitalo|reviertelo|revierte") { return .undo }
        if only("ayuda|ayudame") || starts("que (?:puedes hacer|sabes hacer|te puedo (?:pedir|decir)|puedo (?:pedirte|decirte))") { return .help }

        let mac = "computadora?r?|compu|ordenador|equipo|sistema"
        if starts("(?:dime )?que (?:deberia|debo|puedo|podria|hay que|tengo que) (?:mejorar|arreglar|optimizar)") && only("dime|que|deberia|debo|puedo|podria|hay|tengo|mejorar|arreglar|optimizar|" + mac) { return .scan }

        // staying awake: before the questions, because "que no se duerma" starts like one
        if starts("(?:quita\\w*|desactiv\\w+|apag\\w+|deja de|termina) .*despiert[oa]|(?:ya )?no (?:lo |la |te |me |se )?(?:mant|qued|sigas|quier|necesit|hace falta)\\w*.*despiert[oa]")
            || starts("(?:que )?(?:ya )?(?:te |se )?(?:puede[ns]?|deja que se) (?:dorm|duerm)\\w+") { return .awakeOff }
        let noSleep = "no (?:se|te) (?:duerm\\w+|apag\\w+|suspend\\w+)"
        if starts("(?:(?:mant\\w+|dej\\w+|pon\\w*|qued\\w+|activ\\w+|sigue) .*)?despiert[oa]|mant\\w+ (?:.* )?(?:activ|encendid|prendid)[oa]|(?:que |no dejes que |evita que )?\(noSleep)|(?:no dejes|evita) que .*(?:duerma|apague|suspenda)")
            || (starts("que ") && has(noSleep) && !has("por que")) {
            if has("no (?:quiero|hace falta|necesito)") { return .awakeOff }
            switch span(t, now: now) {
            case .unsaid: return .awake(3600)
            case .unclear: return .awakeHowLong
            case .forever: return .awake(nil)
            case .seconds(let s): return .awake(s)
            }
        }

        if let p = PomodoroOrder.spanish(t) { return .pomodoro(p) }

        // a figure this Mac knows without asking anybody
        if starts("cuant[oa]s?|como|que tal|dime|cual es|estado") {
            let quantity = "cuant[oa]s?|como|que|tal|dime|cual|es|esta|estan|va|anda|hay|queda|quedan|tengo|tiene|libre|disponible|uso|estado|usa|usando|se|estoy|usad[oa]|ocupad[oa]|carga"
            for (topic, words) in [(Topic.memory, "memoria|ram"), (.disk, "disco|espacio|almacenamiento|ssd"), (.battery, "bateria"), (.cpu, "cpu|procesador")]
            where has(words) && only(quantity + "|" + words) { return .status(topic) }
            if starts("cuantas"), has("sesion|sesiones"), only(quantity + "|sesion|sesiones|abiertas|activas|trabajando|esperando|esperan|trabajan|ia|claude|agentes") { return .status(.sessions) }
            if starts("como|que tal|estado") && only(quantity + "|todo|sistema") && w.count > 1 { return .status(.all) }
        }
        if starts("por que|porque|que|cuant[oa]s?|como|cual\\w*|cuando|quien\\w*|donde|es|hay|esta|tengo|sabes|explica\\w*|dime|recomienda\\w*|aconseja\\w*") { return .ask }

        // profiles: "modo reunión", never "la reunión" alone in the middle of something else
        let profiles: [(IslandProfile, String)] = [(.meeting, "reunion|junta|meeting"), (.coding, "programar|programacion|codigo|desarrollo|trabajo"), (.battery, "bateria|ahorro"), (.normal, "normal")]
        if has("modo|perfil") {
            if starts("quita\\w*|sal|salir|desactiv\\w+|termina\\w*") {
                // of the island's, not "el modo oscuro"
                return only("quita\\w*|sal|salir|desactiv\\w+|termina\\w*|modo|perfil|" + profiles.map(\.1).joined(separator: "|")) ? .profile(.normal) : .ask
            }
            if starts("modo|perfil|pon\\w*|activ\\w+|cambia\\w*|usa\\w*|pasa\\w*|entra\\w*|vuelve|volver|regresa"), let p = profiles.first(where: { has("(?:modo|perfil)(?: de| en)? (?:\($0.1))") }) { return .profile(p.0) }
        }
        if starts("(?:estoy|entro|voy a entrar|voy) (?:en|a) (?:una |la )?(?:reunion|junta|meeting)$") { return .profile(.meeting) }
        if starts("(?:ya )?(?:sali de|termino|termine|acabo|acabe) (?:una |la )?(?:reunion|junta|meeting)$") { return .profile(.normal) }

        // the whole Mac and nothing but the Mac
        if starts("(?:(?:haz\\w*|hacer|hazme|inicia\\w*|empieza|corre) )?(?:un |el )?(?:escan\\w+|chequeo|diagnostico|analiza\\w*|analisis|revisa\\w*|revision|scan)")
            && only("haz\\w*|hacer|inicia\\w*|empieza|corre|escan\\w+|chequeo|diagnostico|analiza\\w*|analisis|revisa\\w*|revision|scan|todo|completo|completa|" + mac) { return .scan }
        if starts("apag\\w+") && only("apag\\w+|" + mac) { return .power(.shutDown) }
        if starts("reinici\\w+") && only("reinici\\w+|" + mac) { return .power(.restart) }
        if starts("suspend\\w+|duerm\\w+|dormir|reposo|pon\\w*|entra\\w*|manda\\w*") && has("suspend\\w+|duerm\\w+|dormir|reposo")
            && only("suspend\\w+|duerm\\w+|dormir|reposo|pon\\w*|entra\\w*|manda\\w*|modo|" + mac) { return .power(.sleep) }

        if starts("limpi\\w+|liber\\w+") && has("memoria|ram") && !has("cache") && only("limpi\\w+|liber\\w+|memoria|ram|" + mac) { return .page(.memory) }
        if starts("limpi\\w+|liber\\w+|(?:borr\\w+|elimin\\w+|vaci\\w+|quit\\w+) (?:la |el |los |las )?(?:cache\\w*|basura|temporal\\w*|archivos temporales)")
            && only("limpi\\w+|liber\\w+|borr\\w+|elimin\\w+|vaci\\w+|quit\\w+|cache\\w*|basura|temporal\\w*|archivos|espacio|disco|memoria cache|" + mac) { return .clean }

        if starts("cierr\\w+|cerrar\\w*|quita|sal de") {
            if has("sesiones") && has("dormid\\w+|inactiv\\w+") { return .closeIdle }
            let rest = squash(drop(t, "cierr\\w+|cerrar\\w*|quita|sal de|la app|app|aplicacion|programa|sesion|proyecto"))
            guard !rest.isEmpty else { return .ask }          // "ciérrala": which one, the conversation says
            if !has("sesion|sesiones"), let app = apps.first(where: { squash(plain($0)) == rest }) { return .quit(app) }
            // "Brave" for Brave Browser, if there is only one like that
            let like = apps.filter { rest.count >= 4 && squash(plain($0)).hasPrefix(rest) }
            if !has("sesion|sesiones"), like.count == 1, !sessions.contains(where: { squash(plain($0.project)) == rest }) { return .quit(like[0]) }
            // one with that name; if there are more, or it says "la más antigua", the assistant finds out which
            let named = starts("cierr\\w+|cerrar\\w*") ? sessions.filter { squash(plain($0.project)) == rest } : []
            return named.count == 1 ? .closeSession(named[0].id) : .ask
        }

        let go = "ve|vete|vamos|ir|llev\\w+|abr\\w+|muestr\\w+|mostrar\\w*|ensen\\w+|cambia\\w*|pasa\\w*|regres\\w+|vuelve|volver|ver|quiero ver|entra\\w*"
        let bare = drop(t, go + "|sesion|proyecto|pestana|ventana")
        let project = squash(bare)
        // "abre mac care": the small words may be part of the name
        let said = strip(t, go + "|sesion|proyecto|pestana|ventana").split(separator: " ")
        let names = Set((0...max(0, said.count - 1)).map { said.dropFirst($0).joined() }.filter { $0.count >= 2 && $0.hasSuffix(project) })
        if starts(go) || w.count <= 3 || first == "sesion" {
            // sessions come sorted by what matters most: the first of a project is the one to go to
            if let s = sessions.first(where: { names.contains(squash(plain($0.project))) }) { return .session(s.id) }
        }
        guard starts(go) || w.count <= 3 else { return .ask }
        if has("sesion|la que") && has("esper\\w+|pendiente|pregunt\\w+") { return .waitingSession }
        let places: [(String, VoiceOrder)] = [
            ("puertos?|servidores", .ports), ("memoria|ram", .page(.memory)), ("cpu|procesador", .page(.cpu)), ("disco|espacio", .page(.disk)),
            ("sesiones", .page(.sessions)), ("perfiles", .page(.profiles)), ("energia", .page(.power)), ("pomodoro", .page(.pomodoro)), ("ajustes|configuracion|preferencias", .section(.settings)),
            ("cuentas|limites", .section(.accounts)), ("proyectos|datos", .section(.projects)), ("proteccion|seguridad", .section(.protection)),
            ("rendimiento", .section(.performance)), ("inicio", .section(.home))]
        for (words, order) in places where bare.split(separator: " ").allSatisfy({ $0.range(of: "^(?:\(words)|abiert[oa]s|\(small))$", options: .regularExpression) != nil }) && has(words) { return order }
        // what the microphone made of a name: "yet admin" for netadmin
        if starts(go), project.count >= 4 {
            let near = sessions.map { ($0.id, distance(project, squash(plain($0.project)))) }.filter { $0.1 <= max(1, project.count / 4) }
            if let best = near.min(by: { $0.1 < $1.1 }) { return .session(best.0) }
        }
        return .ask
    }

    /// Words that change nothing.
    private static let small = "el|la|los|las|un|una|mi|mis|tu|a|al|de|del|en|lo|me|te|se|ya|ahora|mismo|por|favor|mac|macbook|este|esta|y|abierto|abierta"

    /// Lower case, no accents or punctuation, and without the courtesies at both ends.
    static func plain(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es")).lowercased()
        t = t.replacingOccurrences(of: "(\\d)[.,](\\d)", with: "$1 coma $2", options: .regularExpression)
        t = t.replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let opening = "^(?:oye|hola|hey|ok|okay|vale|bueno|mac ?man|por favor|porfa|porfavor|(?:me )?(?:puedes|podrias)|(?:quiero|necesito) que(?! no)|necesito|quiero)(?: |$)"
        while let r = t.range(of: opening, options: .regularExpression), !r.isEmpty { t.removeSubrange(r) }
        while let r = t.range(of: "(?:^| )(?:por favor|porfa|porfavor|gracias|mac ?man)$", options: .regularExpression), !r.isEmpty { t.removeSubrange(r) }
        return t
    }

    private static func drop(_ t: String, _ words: String) -> String {
        strip(t, words).split(separator: " ").drop { $0.range(of: "^(?:\(small))$", options: .regularExpression) != nil }.joined(separator: " ")
    }

    static func strip(_ t: String, _ words: String) -> String {
        t.replacingOccurrences(of: "\\b(?:\(words))\\b", with: " ", options: .regularExpression)
    }

    static func squash(_ s: String) -> String { s.replacingOccurrences(of: " ", with: "") }

    // MARK: how long

    enum Span: Equatable { case unsaid, unclear, forever, seconds(Double) }

    private static let numbers: [String: Double] = {
        let small = ["cero", "un", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez", "once", "doce", "trece", "catorce", "quince", "dieciseis",
                     "diecisiete", "dieciocho", "diecinueve", "veinte", "veintiun", "veintidos", "veintitres", "veinticuatro", "veinticinco", "veintiseis", "veintisiete",
                     "veintiocho", "veintinueve"]
        var d = Dictionary(uniqueKeysWithValues: small.enumerated().map { ($1, Double($0)) })
        for (w, n) in ["uno": 1.0, "una": 1, "veintiuno": 21, "veintiuna": 21, "treinta": 30, "cuarenta": 40, "cincuenta": 50, "sesenta": 60, "setenta": 70, "ochenta": 80,
                       "noventa": 90, "cien": 100, "ciento": 100, "doscientos": 200] { d[w] = n }
        return d
    }()
    private static func number(_ w: String) -> Double? { Double(w) ?? numbers[w] }

    /// The number that ends right before `i`: "treinta y cinco", "ciento veinte", "1 coma 5".
    private static func number(before i: Int, _ w: [String]) -> Double? {
        var j = i
        while j > 0, number(w[j - 1]) != nil || (j > 1 && j < i && ["y", "coma", "punto"].contains(w[j - 1]) && number(w[j - 2]) != nil) { j -= 1 }
        guard j < i else { return nil }
        let parts = w[j..<i].split(whereSeparator: { $0 == "coma" || $0 == "punto" })
        let sums = parts.map { $0.compactMap(number).reduce(0, +) }
        return sums.count == 2 ? Double("\(Int(sums[0])).\(Int(sums[1]))") : sums.first
    }

    static func span(_ t: String, now: Date = Date()) -> Span {
        func has(_ p: String) -> Bool { t.range(of: "\\b(?:\(p))\\b", options: .regularExpression) != nil }
        if has("sin limite|siempre|todo el dia|toda la noche|indefinidamente|hasta que .*(?:diga|avise|quite|apague)") { return .forever }
        let w = t.split(separator: " ").map(String.init)
        func at(_ i: Int) -> String { w.indices.contains(i) ? w[i] : "" }
        if let i = w.firstIndex(of: "hasta") { return clock(Array(w[(i + 1)...]), now: now).map { .seconds($0) } ?? .unclear }
        var total = 0.0, said = false
        for (i, x) in w.enumerated() {
            let unit = ["hora", "horas", "h"].contains(x) ? 3600.0 : (["minuto", "minutos", "min"].contains(x) ? 60 : 0)
            guard unit > 0 else { continue }
            said = true
            let more = at(i + 1) == "y" ? (at(i + 2) == "media" ? 0.5 : (at(i + 2) == "cuarto" ? 0.25 : 0)) : 0
            var n = number(before: i, w)
            if at(i - 1) == "media" { n = 0.5 }
            if at(i - 1) == "de", at(i - 2).hasPrefix("cuarto") { n = at(i - 3) == "tres" ? 0.75 : 0.25 }
            if at(i - 1) == "de", at(i - 2) == "par" { n = 2 }
            if n == nil, more > 0, x == "hora" { n = 1 }
            guard let n else { return .unclear }           // "unas horas"
            total += (n + more) * unit
        }
        return said ? (total > 0 ? .seconds(min(total, 86400)) : .unclear) : .unsaid
    }

    /// Seconds until "las cinco y media de la tarde". Without "de la…", the next time a clock shows it.
    private static func clock(_ words: [String], now: Date) -> Double? {
        var w = Array(words.drop { ["a", "el", "la", "las"].contains($0) })
        guard let first = w.first else { return nil }
        w.removeFirst()
        var minutes: Double
        var both = false
        if first == "mediodia" { minutes = 720 } else if first == "medianoche" { minutes = 1440 } else {
            guard let h = number(first), (1...23).contains(h), h == h.rounded() else { return nil }
            let sign = w.first == "menos" ? -1.0 : 1
            if let f = w.first, ["y", "menos", "coma", "punto"].contains(f) { w.removeFirst() }
            var extra = 0.0
            if w.first == "media" { extra = 30 } else if w.first == "cuarto" { extra = 15 } else {
                let n = w.prefix { number($0) != nil || $0 == "y" }
                extra = n.compactMap(number).reduce(0, +)
            }
            guard extra < 60 else { return nil }
            let rest = Set(w), late = !rest.isDisjoint(with: ["tarde", "noche", "pm", "p"]), early = !rest.isDisjoint(with: ["manana", "madrugada", "am"])
            let noon = h == 12 && !rest.contains("noche")
            var hour = h
            if late, h < 12 { hour += 12 } else if h == 12, early || (late && !noon) { hour = 24 }
            both = !late && !early && h <= 12
            minutes = hour * 60 + sign * extra
        }
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        let current = Double(c.hour! * 60 + c.minute!) + Double(c.second!) / 60
        return (both ? [minutes, minutes + 720] : [minutes]).map { m in
            let left = (m - current).truncatingRemainder(dividingBy: 1440)
            return (left > 0 ? left : left + 1440) * 60
        }.min()
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let b = Array(b)
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var last = row[0]; row[0] = i + 1
            for (j, y) in b.enumerated() { (last, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, last + (x == y ? 0 : 1))) }
        }
        return row[b.count]
    }
}
