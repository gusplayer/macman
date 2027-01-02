import Foundation

// A notice in one line (IslandNotice.swift): what it says, how wide it is, and how it unfolds and goes.

@MainActor func noticeTests(_ spin: (Double) -> Void) {
    let c = IslandController.shared, m = c.model, before = m.prefs
    defer { m.prefs = before; (m.peek, m.unfolded) = (nil, false) }
    func peek(_ title: String, _ detail: String, text: PeekText? = nil, acts: Bool = false) -> IslandPeek { IslandPeek(icon: "bell", color: .blue, title: title, detail: detail, button: "Ver", acts: acts, text: text) {} }
    let short = peek("Disco casi lleno", "Quedan 12 GB"), long = peek("Disco casi lleno", String(repeating: "una carpeta muy grande ", count: 9))
    check(short.gist == "Quedan 12 GB" && !short.unfolds && PeekLine.width(short) < 300, "lo corto cabe entero: \(PeekLine.width(short))")
    check(peek("a espera tu respuesta", "b", text: PeekText(title: "a pregunta", body: ["x"])).head == "a pregunta", "con el título corto")
    check(long.unfolds && PeekLine.width(long) == PeekLine.widest, "lo largo se corta y se puede desplegar")
    check(peek("a", "b", text: PeekText(title: "a", body: ["**Listo.**\nTodo `pasa`."])).gist == "Listo. Todo pasa.", "el texto, en una línea y sin marcas")
    check(peek("a", "b", text: PeekText(title: "a", aside: "1 te espera", body: ["x", "y"])).gist == "1 te espera", "de varios, la cuenta")
    check(PeekLine.width(peek("Te pueden oír", "x", acts: true)) > PeekLine.width(peek("Te pueden oír", "x")), "con sitio para su botón")

    m.prefs = IslandPrefs(); m.prefs.enabled = true; c.update(); spin(0.3)
    guard !c.surfaces.isEmpty else { return }
    func up() -> IslandSurface? { c.surfaces.first { $0.mode == .peek } }
    c.show(long, seconds: 20); spin(0.5)
    guard let s = up() else { return check(false, "el aviso no salió") }
    let line = s.size.height
    c.swipe(.down, on: s); check(m.unfolded && s.size.height > line, "dos dedos hacia abajo lo despliegan")
    if !s.pointerInside { c.fold(s); spin(0.1); check(!m.unfolded && s.size.height == line && m.peek != nil, "sin el puntero vuelve a ser una línea") }
    c.unfold(); c.show(short, seconds: 20); c.dismissPeek(); spin(0.1)
    check(m.peek?.title == short.title && m.peek?.detail == short.detail && !m.unfolded, "el siguiente llega plegado")
    c.unfold(); check(!m.unfolded, "lo que ya se ve entero no se despliega")
    if let s = up() { c.swipe(.right, on: s); check(m.peek == nil, "hacia un lado se quita") }
    spin(0.6)
}
