import Sparkle
import SwiftUI

// Updates without a backend: Sparkle reads a static appcast.xml (hosted with the landing page), checks that
// the feed and the new version are signed with the key in Info.plist (EdDSA) and replaces the app.
// Only the published builds have a feed (app/build.sh): the rest never look for updates.

@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    let controller: SPUStandardUpdaterController?
    @Published var canCheck = false

    private init() {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        if !feed.isEmpty {
            controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            canCheck = true
        } else {
            controller = nil
        }
    }

    func check() { controller?.checkForUpdates(nil) }

    var automatic: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }
}
