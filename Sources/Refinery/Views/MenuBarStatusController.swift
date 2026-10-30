import AppKit
import Combine
import CoreText
import SwiftUI

private final class PassthroughStatusImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PassthroughStatusTimer: NSView {
    var text = "00:00" { didSet { if text != oldValue { needsDisplay = true } } }
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor.labelColor
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: (bounds.width - lineWidth) / 2,
                                       y: bounds.midY - font.capHeight / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PassthroughStatusDot: NSView {
    var level: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let radius = 3.7 + 2.1 * sqrt(max(0, min(1, level)))
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.systemRed.cgColor)
        context.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius,
                       startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        context.fillPath()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// AppKit owns only the status item and its menu. AppState remains the source of truth.
@MainActor final class MenuBarStatusController: NSObject, NSMenuDelegate {
    private enum Action: Int {
        case start = 1, finish, discard, clearContext, rewriteSelection
        case retry, copyOriginal, dismiss
        case retryShortcuts, settings, checkForUpdates, quit
    }

    private let state: AppState
    private let statusBaseWidth = max(24, NSStatusBar.system.thickness)
    private lazy var statusItem = NSStatusBar.system.statusItem(withLength: statusBaseWidth)
    // Keep the icon in a fixed-width item. Its frame must not depend on the timer's width.
    // AppKit inserts the second item immediately to its left.
    private lazy var timerStatusItem = NSStatusBar.system.statusItem(withLength: 0)
    private let iconView = PassthroughStatusImageView()
    private let previousIconView = PassthroughStatusImageView()
    private let recordDotView = PassthroughStatusDot()
    private let timerLabel = PassthroughStatusTimer()
    private var timerWidthConstraint: NSLayoutConstraint?
    private let timerTextTrailingOffset: CGFloat = -2
    private let primaryMenu = NSMenu(title: "Refinery")
    private let contextMenu = NSMenu(title: "Refinery")
    private var subscriptions = Set<AnyCancellable>()
    private var phase: AppState.Phase = .hidden
    private var frame = 0
    private var recordingFrameOrigin = 0
    private var smoothedRecordLevel = 0.0
    private var lastLevelUpdate: TimeInterval?
    private var transitionFromPhase: AppState.Phase?
    private var transitionStartedAt: TimeInterval = 0
    private var transitionTask: Task<Void, Never>?
    private var recordingStartedAt: TimeInterval?
    private var displayedTimerText = "00:00"
    private enum TimerMotion { case closed, opening, open, closing }
    private var timerMotion: TimerMotion = .closed
    private var timerMotionStart: TimeInterval = 0
    private var timerStartWidth: CGFloat = 0
    private var timerStartOpacity: CGFloat = 0
    private var timerRevealTask: Task<Void, Never>?
    private var timerAnimationTask: Task<Void, Never>?
    private var lastAppliedTimerLength: CGFloat = 0
    private var lastStatusDescription = ""
    private var settingsWindow: NSWindow?
    private var menuSelection: TextTarget?
    private var menuAppBundleID: String?
    private var menuAppName: String?
    private var lastExternalAppBundleID: String?
    private var lastExternalAppName: String?
    private var appActivationObserver: NSObjectProtocol?

    init(state: AppState) {
        self.state = state
        super.init()
        guard let button = statusItem.button else { return }
        statusItem.autosaveName = NSStatusItem.AutosaveName("Refinery")
        configureVisuals(in: button)
        guard let timerButton = timerStatusItem.button else { return }
        configureTimer(in: timerButton)
        timerStatusItem.isVisible = false
        button.target = self
        button.action = #selector(clicked(_:))
        timerButton.target = self
        timerButton.action = #selector(clicked(_:))
        primaryMenu.delegate = self
        contextMenu.delegate = self
        rememberExternalApp(NSWorkspace.shared.frontmostApplication)
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication else { return }
            Task { @MainActor [weak self] in self?.rememberExternalApp(application) }
        }

        state.$phase.removeDuplicates().sink { [weak self] newPhase in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if self.phase != .recording && newPhase == .recording {
                self.recordingFrameOrigin = self.frame
                self.recordingStartedAt = now
                self.displayedTimerText = "00:00"
                self.timerRevealTask?.cancel()
                self.timerRevealTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { return }
                    guard let self, self.phase == .recording, self.recordingStartedAt == now else { return }
                    self.timerRevealTask = nil
                    self.transitionTimer(open: true, at: ProcessInfo.processInfo.systemUptime)
                }
            } else if self.phase == .recording && newPhase != .recording {
                self.timerRevealTask?.cancel()
                self.timerRevealTask = nil
                self.recordingStartedAt = nil
                if self.timerMotion != .closed { self.transitionTimer(open: false, at: now) }
            }
            if self.iconKind(for: self.phase) != self.iconKind(for: newPhase) {
                self.transitionFromPhase = self.phase
                self.transitionStartedAt = now
                self.animateTransition()
            }
            self.phase = newPhase
            self.updateMenuMode()
            self.render()
        }.store(in: &subscriptions)
        state.$statusFrame.sink { [weak self] newFrame in
            guard let self else { return }
            self.frame = newFrame
            if self.timerAnimationTask == nil { self.render() }
        }.store(in: &subscriptions)
        render()
    }

    private func configureVisuals(in button: NSStatusBarButton) {
        button.image = nil
        button.title = ""
        for view in [previousIconView, iconView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.imageScaling = .scaleNone
            view.imageAlignment = .alignCenter
            view.contentTintColor = .labelColor
            button.addSubview(view)
            NSLayoutConstraint.activate([
                view.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                view.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                view.widthAnchor.constraint(equalToConstant: 24),
                view.heightAnchor.constraint(equalToConstant: 20)
            ])
        }
        previousIconView.alphaValue = 0
        recordDotView.translatesAutoresizingMaskIntoConstraints = false
        recordDotView.alphaValue = 0
        button.addSubview(recordDotView)
        NSLayoutConstraint.activate([
            recordDotView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            recordDotView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            recordDotView.widthAnchor.constraint(equalToConstant: 24),
            recordDotView.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    private func configureTimer(in button: NSStatusBarButton) {
        button.image = nil
        button.title = ""
        timerLabel.translatesAutoresizingMaskIntoConstraints = false
        timerLabel.alphaValue = 0
        button.addSubview(timerLabel)
        let width = timerLabel.widthAnchor.constraint(equalToConstant: 36)
        timerWidthConstraint = width
        NSLayoutConstraint.activate([
            timerLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor,
                                                 constant: timerTextTrailingOffset),
            timerLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            timerLabel.heightAnchor.constraint(equalToConstant: 20),
            width
        ])
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        switch state.phase {
        case .preparing, .recording: state.finishRecordingFromControls()
        case .finalizing, .rewriting, .transcriptFallback: break
        case .hidden, .failed, .complete, .copied, .noAudio: break
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === primaryMenu && state.phase == .hidden {
            menuSelection = AccessibilityBridge.capture(requireSelection: true)
        }
        let isRecording = state.phase == .preparing || state.phase == .recording
        let focusedApp = menuSelection.flatMap { NSRunningApplication(processIdentifier: $0.appPID) }
        let currentApp = NSWorkspace.shared.frontmostApplication
        rememberExternalApp(currentApp)
        rememberExternalApp(focusedApp)
        menuAppBundleID = isRecording ? state.activeAppBundleID : lastExternalAppBundleID
        menuAppName = isRecording
            ? state.activeAppRule?.name ?? appName(for: state.activeAppBundleID)
            : lastExternalAppName
        menu.removeAllItems()
        populateMenu(menu)
    }

    private func rememberExternalApp(_ application: NSRunningApplication?) {
        guard let application, let bundleID = application.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else { return }
        lastExternalAppBundleID = bundleID
        lastExternalAppName = application.localizedName
    }

    private func appName(for bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        return state.appRules.rule(for: bundleID)?.name
            ?? NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID })?.localizedName
    }

    private func updateMenuMode() {
        guard let button = statusItem.button else { return }
        switch phase {
        case .preparing, .recording, .finalizing, .rewriting, .transcriptFallback:
            statusItem.menu = nil
            button.menu = contextMenu
        case .hidden, .failed, .complete, .copied, .noAudio:
            button.menu = nil
            statusItem.menu = primaryMenu
        }
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.autoenablesItems = false
        switch state.phase {
        case .hidden:
            add("Start recording", icon: "record.circle", action: .start, to: menu)
            add("Rewrite selected text", icon: "text.alignleft", action: .rewriteSelection, to: menu)
        case .preparing, .recording:
            add("Finish recording", icon: "stop.fill", action: .finish, to: menu)
            add("Discard recording", icon: "trash", action: .discard, to: menu)
            if !state.screenContextStatus.isEmpty {
                add(state.screenContextStatus, enabled: false, to: menu)
            }
            if !state.context.isEmpty {
                add("Remove screen context", icon: "trash", action: .clearContext, to: menu)
            }
        case .failed:
            add("Needs attention", enabled: false, to: menu)
            add("Retry", icon: "arrow.clockwise", action: .retry, enabled: state.canRetry, to: menu)
            add("Copy original text", action: .copyOriginal, enabled: state.canCopyAvailableText, to: menu)
            add("Dismiss", action: .dismiss, to: menu)
        case .complete: add("Inserted", enabled: false, to: menu)
        case .copied: add("Copied to clipboard", enabled: false, to: menu)
        case .noAudio: add("Nothing recorded", enabled: false, to: menu)
        case .finalizing, .rewriting, .transcriptFallback:
            add("Processing…", enabled: false, to: menu)
        }

        if [.hidden, .preparing, .recording].contains(state.phase) {
            menu.addItem(.separator())
            addStyleChoices(to: menu)
            if [.preparing, .recording].contains(state.phase) { addLengthChoices(to: menu) }
        }

        if state.shortcutStatus != "Ready" {
            menu.addItem(.separator())
            add("Shortcuts need attention", enabled: false, to: menu)
            add("Retry shortcuts", action: .retryShortcuts, to: menu)
        }
        if !state.recent.isEmpty {
            let recentMenu = NSMenu(title: "Recent results")
            for (index, result) in state.recent.prefix(8).enumerated() {
                let preview = result.output.replacingOccurrences(of: "\n", with: " ")
                let title = preview.count > 28 ? String(preview.prefix(27)) + "…" : preview
                let item = NSMenuItem(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
                item.target = self
                item.tag = 300 + index
                recentMenu.addItem(item)
            }
            let item = NSMenuItem(title: "Recent results", action: nil, keyEquivalent: "")
            item.submenu = recentMenu
            menu.addItem(item)
        }
        menu.addItem(.separator())
        add("Settings…", icon: "gearshape", action: .settings, to: menu)
        add("Check for Updates…", action: .checkForUpdates, to: menu)
        add("Quit Refinery", action: .quit, to: menu)
    }

    private func addLengthChoices(to menu: NSMenu) {
        let lengths = ["Much shorter", "Shorter", "Original", "Longer", "Much longer"]
        let lengthMenu = NSMenu(title: "Length")
        for (index, title) in lengths.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = 200 + index
            item.state = Int((state.lengthAdjustment * 2).rounded()) == index - 2 ? .on : .off
            lengthMenu.addItem(item)
        }
        let length = NSMenuItem(title: "Length", action: nil, keyEquivalent: "")
        length.submenu = lengthMenu
        menu.addItem(length)
    }

    private func addStyleChoices(to menu: NSMenu) {
        let rule = state.phase == .hidden
            ? state.appRules.rule(for: menuAppBundleID) : state.activeAppRule
        let styles = state.preferences.styleLibrary.styles
        let currentID = rule?.effectiveStyleID.flatMap { state.preferences.styleLibrary.style(for: $0)?.id }
            ?? state.preferences.styleLibrary.selectedID
        let styleMenu = NSMenu(title: "Style")
        if let rule {
            let name = String((menuAppName ?? rule.name).prefix(16))
            let source = rule.effectiveStyleID == nil
                ? "\(name) uses default" : "\(name) app setting"
            let heading = NSMenuItem(title: source, action: nil, keyEquivalent: "")
            heading.isEnabled = false
            styleMenu.addItem(heading)
            styleMenu.addItem(.separator())
            let defaultItem = NSMenuItem(title: "Use default style", action: #selector(chosen(_:)), keyEquivalent: "")
            defaultItem.target = self
            defaultItem.tag = 399
            defaultItem.state = rule.effectiveStyleID == nil ? .on : .off
            styleMenu.addItem(defaultItem)
            styleMenu.addItem(.separator())
        }
        for (index, style) in styles.enumerated() {
            let item = NSMenuItem(title: style.title, action: #selector(chosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = 400 + index
            item.state = currentID == style.id && (rule == nil || rule?.effectiveStyleID != nil) ? .on : .off
            styleMenu.addItem(item)
        }
        let currentTitle = state.preferences.styleLibrary.style(for: currentID)?.title ?? "Default"
        let title = "Style: \(String(currentTitle.prefix(22)))"
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = styleMenu
        menu.addItem(item)
    }

    private func add(_ title: String, icon: String? = nil, action: Action? = nil,
                     enabled: Bool = true, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action == nil ? nil : #selector(chosen(_:)), keyEquivalent: "")
        item.target = self
        item.tag = action?.rawValue ?? 0
        item.isEnabled = enabled && action != nil
        if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        menu.addItem(item)
    }

    @objc private func chosen(_ item: NSMenuItem) {
        if item.tag == 399 {
            state.chooseStyle(nil, for: menuAppBundleID)
            return
        }
        if (400..<400 + state.preferences.styleLibrary.styles.count).contains(item.tag) {
            let id = state.preferences.styleLibrary.styles[item.tag - 400].id
            state.chooseStyle(id, for: menuAppBundleID)
            return
        }
        if (200..<205).contains(item.tag) {
            state.chooseLength(Double(item.tag - 202) / 2)
            return
        }
        if (300..<308).contains(item.tag) {
            let index = item.tag - 300
            if state.recent.indices.contains(index) { TextInserter.copy(state.recent[index].output) }
            return
        }
        guard let action = Action(rawValue: item.tag) else { return }
        switch action {
        case .start: state.startMenuBarRecording()
        case .finish: state.finishRecordingFromControls()
        case .discard, .dismiss: state.cancel()
        case .clearContext: state.clearContext()
        case .rewriteSelection:
            let selected = menuSelection
            menuSelection = nil
            // Menu tracking has ended before the Accessibility target is used.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.state.rewriteSelection(using: selected)
            }
        case .retry: state.retry()
        case .copyOriginal: state.copyAvailableText()
        case .retryShortcuts: state.refreshShortcuts()
        case .settings:
            // Open after menu tracking ends so the settings window becomes frontmost.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.showSettings() }
        case .checkForUpdates:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                UpdateController.shared.checkForUpdates()
            }
        case .quit: NSApp.terminate(nil)
        }
    }

    func showSettings() {
        let window: NSWindow
        if let settingsWindow {
            window = settingsWindow
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
            window.title = "Refinery Settings"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.contentView = NSHostingView(rootView: SettingsView(
                state: state, preferences: state.preferences,
                appRules: state.appRules, cloudSync: state.cloudSync))
            window.isReleasedWhenClosed = false
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.center()
            settingsWindow = window
        }
        NotificationCenter.default.post(name: Notification.Name("RefinerySettingsOpenGeneral"), object: nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func removeStatusItems() {
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
            self.appActivationObserver = nil
        }
        timerRevealTask?.cancel()
        timerAnimationTask?.cancel()
        transitionTask?.cancel()
        NSStatusBar.system.removeStatusItem(timerStatusItem)
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func iconKind(for phase: AppState.Phase) -> Int {
        switch phase {
        case .hidden, .preparing: 0
        case .recording: 1
        case .finalizing, .rewriting, .transcriptFallback: 2
        case .complete, .copied: 3
        case .failed: 4
        case .noAudio: 6
        }
    }

    private func animateTransition() {
        transitionTask?.cancel()
        transitionTask = Task { [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                self?.render()
            }
            self?.transitionFromPhase = nil
            self?.render()
        }
    }

    private func transitionTimer(open: Bool, at now: TimeInterval) {
        let current = timerVisuals(at: now)
        timerStartWidth = current.width
        timerStartOpacity = current.opacity
        timerMotionStart = now
        timerMotion = open ? .opening : .closing
        timerAnimationTask?.cancel()
        timerAnimationTask = Task { [weak self] in
            for _ in 0..<26 {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                self?.render()
            }
            self?.timerMotion = open ? .open : .closed
            self?.timerAnimationTask = nil
            self?.render()
        }
    }

    private func timerVisuals(at now: TimeInterval) -> (width: CGFloat, opacity: CGFloat) {
        let elapsed = max(0, now - timerMotionStart)
        func eased(_ value: TimeInterval) -> CGFloat {
            let fraction = min(1, max(0, value))
            return CGFloat(fraction * fraction * (3 - 2 * fraction))
        }
        switch timerMotion {
        case .closed: return (0, 0)
        case .open: return (1, 1)
        case .opening:
            // Make the space first; reveal complete digits only after it has opened.
            let width = timerStartWidth + (1 - timerStartWidth) * eased(elapsed / 0.26)
            let opacity = timerStartOpacity + (1 - timerStartOpacity) * eased((elapsed - 0.22) / 0.10)
            return (width, opacity)
        case .closing:
            // Hide the digits before shrinking, so they are never cropped mid-transition.
            let opacity = timerStartOpacity * (1 - eased(elapsed / 0.08))
            let width = timerStartWidth * (1 - eased((elapsed - 0.08) / 0.26))
            return (width, opacity)
        }
    }

    private func timerText(at now: TimeInterval) -> String {
        guard let recordingStartedAt else { return displayedTimerText }
        let duration = max(0, now - recordingStartedAt)
        let seconds = Int(duration)
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func render() {
        guard let button = statusItem.button else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let timerVisuals = timerVisuals(at: now)
        let timer = timerText(at: now)
        if phase == .recording { displayedTimerText = timer }
        let timerWidth: CGFloat = timer.count > 5 ? 52 : 36
        timerWidthConstraint?.constant = timerWidth
        let desiredTimerLength = (timerWidth + 3) * timerVisuals.width
        let timerShouldBeVisible = timerMotion != .closed
        if timerStatusItem.isVisible != timerShouldBeVisible {
            timerStatusItem.isVisible = timerShouldBeVisible
        }
        if abs(desiredTimerLength - lastAppliedTimerLength) > 0.05 {
            timerStatusItem.length = desiredTimerLength
            lastAppliedTimerLength = desiredTimerLength
        }
        timerLabel.text = timer
        timerLabel.alphaValue = timerVisuals.opacity
        let rawLevel = phase == .recording ? min(1, max(0, state.audioLevels.last ?? 0)) : 0
        let targetLevel = max(0, (rawLevel - 0.035) / 0.75)
        let delta = min(0.1, max(0, now - (lastLevelUpdate ?? now)))
        lastLevelUpdate = now
        let timeConstant = targetLevel > smoothedRecordLevel ? 0.055 : 0.14
        smoothedRecordLevel += (targetLevel - smoothedRecordLevel) * (1 - exp(-delta / timeConstant))
        recordDotView.level = CGFloat(smoothedRecordLevel)
        let recordingFrame = max(0, frame - recordingFrameOrigin)
        let iconFrame = phase == .recording ? recordingFrame : frame
        iconView.image = MenuBarStatusIcon.image(phase: phase, frame: iconFrame, level: smoothedRecordLevel)
        var transitionEase: CGFloat = 1
        if let transitionFromPhase {
            let fraction = min(1, max(0, (now - transitionStartedAt) / 0.18))
            let eased = fraction * fraction * (3 - 2 * fraction)
            transitionEase = eased
            let previousFrame = transitionFromPhase == .recording ? recordingFrame : frame
            previousIconView.image = MenuBarStatusIcon.image(phase: transitionFromPhase,
                                                              frame: previousFrame, level: smoothedRecordLevel)
            previousIconView.alphaValue = 1 - eased
            iconView.alphaValue = eased
        } else {
            previousIconView.alphaValue = 0
            iconView.alphaValue = 1
        }
        if phase == .recording {
            recordDotView.alphaValue = transitionFromPhase == nil ? 1 : transitionEase
        } else {
            recordDotView.alphaValue = transitionFromPhase == .recording ? 1 - transitionEase : 0
        }
        let action: String = switch phase {
        case .hidden: "Click for menu"
        case .preparing, .recording: "Click to stop recording"
        case .finalizing, .rewriting, .transcriptFallback: "Processing"
        case .complete: "Inserted"
        case .copied: "Copied to clipboard"
        case .noAudio: "Nothing recorded"
        case .failed: "Needs attention"
        }
        let recordingTime = phase == .recording ? " · \(timer)" : ""
        let description = "\(action)\(recordingTime)"
        if description != lastStatusDescription {
            button.toolTip = "Refinery · \(description) · Secondary-click for menu"
            button.setAccessibilityLabel("Refinery, \(description). Secondary-click for menu.")
            lastStatusDescription = description
        }
    }
}
