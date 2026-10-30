import AppKit
import SwiftUI

@MainActor final class OnboardingWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let finish: () -> Void
    private var finishing = false

    init(preferences: Preferences, checkShortcuts: @escaping () -> Bool, finish: @escaping () -> Void) {
        self.finish = finish
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: OnboardingView.windowHeight),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = ""
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        super.init()
        window.delegate = self
        window.center()
        window.contentView = NSHostingView(rootView: OnboardingView(preferences: preferences,
                                                                  finish: finish,
                                                                  checkShortcuts: checkShortcuts))
        window.isReleasedWhenClosed = false
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        finishing = true
        window.close()
        NSApp.setActivationPolicy(.accessory)
    }

    func windowWillClose(_ notification: Notification) {
        guard !finishing else { return }
        finishing = true
        // Closing setup never marks the required permissions as complete.
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
