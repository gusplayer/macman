import Sparkle
import SwiftUI
import UserNotifications

// Updates without a backend: Sparkle reads a static appcast.xml (hosted with the landing page), checks that
// the feed and the new version are signed with the key in Info.plist (EdDSA) and replaces the app.
// Only the published builds have a feed (app/build.sh): the rest never look for updates.

@MainActor
final class Updates: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    static let shared = Updates()
    private(set) var controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false
    @Published private(set) var waiting: String?       // a version that was found and the user has not looked at yet
    static let note = "update"

    private override init() {
        super.init()
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        guard !feed.isEmpty else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        canCheck = true
    }

    func check() { controller?.checkForUpdates(nil) }

    var automatic: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    // MARK: telling the user

    // Sparkle keeps its window until the user comes back to the app, and Macman spends weeks in the menu bar without
    // anybody opening it: it also says so where its other notices go. A click there brings Sparkle's window.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let version = update.displayVersionString, asked = state.userInitiated
        MainActor.assumeIsolated { if !asked { found(version) } }
    }
    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { MainActor.assumeIsolated { seen() } }
    nonisolated func standardUserDriverWillFinishUpdateSession() { MainActor.assumeIsolated { seen() } }

    func found(_ version: String) {
        waiting = version
        let island = IslandController.shared
        let p = IslandPeek(icon: "arrow.down.circle.fill", color: .blue, title: L("Macman \(version) está lista"), detail: L("Mira qué trae y actualiza con un clic"), button: L("Ver"),
                           note: Self.note, stillTrue: { Updates.shared.waiting != nil }) { Updates.shared.check() }
        if IslandController.quiet() || island.hushed { if island.unseen != nil { AlertCenter.shared.tell(p, quietly: true) } }
        else if island.showsAlerts { island.show(p, seconds: 12) } else { island.unseen?(p) }
    }

    func seen() {
        guard waiting != nil else { return }
        waiting = nil
        if IslandController.shared.unseen != nil { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["mac-care." + Self.note]) }
    }
}
