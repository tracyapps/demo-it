import SwiftUI

// Automatic updates, with Sparkle. The app reads the update list at demoit.app/appcast.xml (SUFeedURL in Info.plist)
// and installs only downloads signed with the owner's update key (SUPublicEDKey). See docs/RELEASING.md.
//
// `app/build.sh` compiles without Sparkle, so there the menu item is there but stays disabled.

#if canImport(Sparkle)
import Sparkle

@MainActor
final class Updater: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = Updater()
    @Published private(set) var canCheck = false
    private var controller: SPUStandardUpdaterController?

    /// Starts Sparkle. It asks on the second launch before it ever checks by itself: SUEnableAutomaticChecks
    /// is left out of Info.plist on purpose.
    func start() {
        // A testing build must never replace itself with a published version.
        guard controller == nil, Bundle.main.bundleIdentifier?.hasSuffix(".debug") != true else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        self.controller = controller
    }

    func check() { controller?.checkForUpdates(nil) }

    /// No update window may appear in the middle of a recording.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard CaptureCoordinator.shared.model.isCapturing else { return }
        throw NSError(domain: "app.expdesign.demo-it.updates", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "demo it is recording.",
            NSLocalizedRecoverySuggestionErrorKey: "Stop the recording, then check for updates again."
        ])
    }
}
#else
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    @Published private(set) var canCheck = false
    func start() {}
    func check() {}
}
#endif

struct CheckForUpdatesButton: View {
    @ObservedObject private var updater = Updater.shared
    var body: some View {
        Button("Check for Updates…") { updater.check() }.disabled(!updater.canCheck)
    }
}
