import AppKit
import SwiftUI

/// A version found while nobody is looking at Macman is said on the island and in the menu bar, until the user sees it
/// (Updater.swift). The update itself: tests/app/update.sh.
@MainActor func updateTests() {
    let u = Updates.shared, island = IslandController.shared, prefs = island.model.prefs
    defer { u.seen(); island.model.prefs = prefs; island.model.peek = nil }
    check(!u.canCheck && u.controller == nil && u.waiting == nil, "una copia sin lista de versiones no busca nada")
    check(u.supportsGentleScheduledUpdateReminders, "el actualizador sabe que avisa Macman")
    island.model.prefs = IslandPrefs(); island.model.prefs.enabled = false
    var told: [IslandPeek] = []
    let was = island.unseen
    u.found("9.9.9")
    check(u.waiting == "9.9.9", "queda en la barra de menús")
    u.seen()
    check(u.waiting == nil, "y se va al mirarla")
    guard !IslandController.quiet(), !island.hushed else { return print("Aviso: son horas de silencio; no se prueba por dónde avisa una versión nueva") }
    island.unseen = { told.append($0) }
    u.found("9.9.9")
    island.unseen = was
    check(told.count == 1 && told[0].title == L("Macman \("9.9.9") está lista") && told[0].note == Updates.note && told[0].stillTrue(), "sin isla, una notificación")
    u.seen()
    check(told.first?.stillTrue() == false, "lo ya visto no se vuelve a enseñar")
}

@MainActor func updatePicture(_ dir: String) {
    Updates.shared.found("1.4.0")
    defer { Updates.shared.seen() }
    let v = NSHostingView(rootView: MenuBarView().environmentObject(Store.shared).background(Color(nsColor: .windowBackgroundColor)))
    v.frame.size = v.fittingSize
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    v.frame.size = v.fittingSize
    guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: r)
    try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/27-version-nueva.png"))
}
