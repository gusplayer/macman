import Foundation

// The home screen (Home.swift): each problem said once. And how the answers of the chat are laid out (ChatText.swift).

func homeTests() {
    func item(_ id: String, _ severity: String, _ action: String) -> AdviceItem { AdviceItem(id: id, severity: severity, title: id, text: "", impact: nil, action: action, args: nil) }
    let advice = [item("disk", "medium", "clean"), item("browser", "low", "setting"), item("sleeping", "low", "close-idle"), item("many-sessions", "low", "open"), item("crash", "high", "ask")]
    func ids(_ solved: String?, off: Bool = false, island: Bool = false, _ from: [AdviceItem]? = nil) -> [String] {
        HomeTasks.list(from ?? advice, solved: solved, notificationsOff: off, island: island).map(\.id)
    }
    check(ids("clean") == ["crash", "browser", "sleeping"], "lo del botón grande no se repite, y lo grave va primero: \(ids("clean"))")
    check(ids("close-idle") == ["crash", "disk", "browser"], "sin las sesiones si ya las cierra el botón: \(ids("close-idle"))")
    check(ids(nil) == ["crash", "disk", "browser", "sleeping"], "sin botón sale todo, menos lo que otra cosa ya resuelve: \(ids(nil))")
    check(ids("clean", [item("disk", "high", "open")]) == [], "el disco que solo se puede mirar tampoco se repite")
    check(ids(nil, [item("many-sessions", "low", "open")]) == ["many-sessions"], "muchas sesiones, si no hay dormidas")
    check(ids("clean", off: true) == ["crash", "notifications", "browser", "sleeping"], "sin notificaciones ni isla, es importante")
    check(ids("clean", off: true, island: true).last == "notifications", "con la isla, puede esperar")

    func status(disk: String = "ok", memory: String = "ok", cpu: String = "ok") -> Status? {
        let json = """
        {"memory":{"pressure":"normal","available_pct":40,"ram_gb":24,"compressor_mb":0,"used_mb":18432,"available_mb":6144},"swap_mb":{"total":0,"used":0},"disk_gb":{"free":21,"total":460},
         "cpu":{"load":["1","1","1"],"cores":10,"used_pct":10},"uptime_hours":5,"levels":{"disk":"\(disk)","memory":"\(memory)","cpu":"\(cpu)","swap":"ok"},"thresholds":{"disk_warn_gb":25,"disk_crit_gb":10}}
        """
        do { return Status(try JSONDecoder().decode(Health.self, from: Data(json.utf8))) } catch { check(false, "salud de prueba: \(error)"); return nil }
    }
    check(status()?.reasons == [], "sin problemas no hay motivos")
    if let one = status(disk: "busy"), let two = status(disk: "busy", memory: "busy"), let cpu = status(cpu: "busy") {
        check(one.title == L("El disco se está llenando") && one.reasons.count == 1 && one.reasons[0].contains("23 GB") && one.reasons[0].contains("11 GB"), "un solo problema: el título lo nombra y el motivo no lo repite: \(one)")
        check(two.title == L("Tu Mac está exigido") && two.reasons.count == 2, "con dos, el título es general: \(two)")
        check(cpu.title == L("El procesador está saturado"), "el procesador: \(cpu.title)")
    }

    let answer = "**Hola**\nsigue\n\n## Pasos\n1. Uno\n2) Dos\n   sigue dos\n- a\n  - b\n\nFin - no es lista\n```\nls -la\n\n# x\n```\n-5 grados"
    let want: [TextBlock] = [.text("**Hola**\nsigue"), .title("Pasos"), .item(mark: "1.", level: 0, "Uno"), .item(mark: "2)", level: 0, "Dos\nsigue dos"), .item(mark: "•", level: 0, "a"),
                             .item(mark: "•", level: 1, "b"), .text("Fin - no es lista"), .code("ls -la\n\n# x"), .text("-5 grados")]
    check(TextBlock.parse(answer) == want, "el texto del asistente: \(TextBlock.parse(answer))")
    check(TextBlock.parse("mira:\n```\ngit st") == [.text("mira:"), .code("git st")], "código a medio escribir")
    check(TextBlock.parse("") == [] && TextBlock.parse("- ") == [.text("-")], "vacío, y un guion que acaba de llegar")
}
