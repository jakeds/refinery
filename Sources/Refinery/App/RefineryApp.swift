import SwiftUI
import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusController: MenuBarStatusController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ResultNotifications.configure()
        let preview = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--preview-") }
        NSApp.setActivationPolicy(preview ? .regular : .accessory)
        if !preview {
            UpdateController.shared.start()
            statusController = MenuBarStatusController(state: AppState.shared)
        }
        Task { @MainActor in AppState.shared.start() }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--smoke-test-settings-window") {
            DispatchQueue.main.async { [weak self] in self?.statusController?.showSettings() }
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusController?.removeStatusItems()
        statusController = nil
        AppState.shared.cancel()
    }
}

@main struct RefineryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var state = AppState.shared

    var body: some Scene {
        Settings { SettingsView(state: state, preferences: state.preferences, appRules: state.appRules, cloudSync: state.cloudSync) }
    }
}
