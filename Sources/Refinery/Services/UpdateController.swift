import AppKit
import Sparkle

@MainActor final class UpdateController {
    static let shared = UpdateController()

    private var controller: SPUStandardUpdaterController?

    private init() {}

    func start() {
        guard controller == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true,
                                                  updaterDelegate: nil,
                                                  userDriverDelegate: nil)
    }

    func checkForUpdates() {
        start()
        guard let controller else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var checksAutomatically: Bool {
        start()
        return controller?.updater.automaticallyChecksForUpdates ?? true
    }

    func setAutomaticChecks(_ enabled: Bool) {
        start()
        controller?.updater.automaticallyChecksForUpdates = enabled
    }
}
