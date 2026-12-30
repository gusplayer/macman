import Sparkle
import SwiftUI

// Updates without a backend: Sparkle reads a static appcast.xml (hosted with the landing page),
// downloads the new version, checks its EdDSA signature against the public key in Info.plist and
// replaces the app. Disabled while release.conf still has the placeholder domain.

@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    let controller: SPUStandardUpdaterController?
    @Published var canCheck = false

    var configured: Bool {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        return !feed.isEmpty && !feed.contains("REPLACE-WITH-DOMAIN")
    }

    private init() {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        if !feed.isEmpty && !feed.contains("REPLACE-WITH-DOMAIN") {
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
