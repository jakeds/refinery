import AppKit
import Combine
import CoreGraphics
import SwiftUI
import os

struct RecentResult: Codable, Identifiable {
    var id: UUID = UUID()
    var date: Date = Date()
    var input: String
    var output: String
}

@MainActor final class AppState: ObservableObject {
    static let shared = AppState()
    enum Phase: Equatable { case hidden, preparing, recording, finalizing, rewriting, complete, copied, transcriptFallback, noAudio, failed }
    enum RecordingInput { case shortcut, functionKey, menuBar }

    @Published var phase: Phase = .hidden
    @Published var transcript = ""
    @Published var context: [String] = []
    @Published var screenContextStatus = ""
    @Published var message = ""
    @Published var audioLevels = Array(repeating: 0.0, count: 9)
    @Published private(set) var statusFrame = 0
    @Published var recent: [RecentResult] = []
    @Published var latestOutput = ""
    @Published var lengthAdjustment = -0.5
    @Published var shortcutStatus = "Checking shortcuts…"
    @Published private(set) var activeAppRule: AppWritingRule?
    private(set) var activeAppBundleID: String?
    let preferences = Preferences()
    let appRules = AppRuleStore()
    lazy var cloudSync = CloudWritingSync(preferences: preferences, appRules: appRules)
    let speech = SpeechService()
    private let outputMuter = OutputAudioMuter()
    private let hotkeys = HotkeyService()
    private var onboarding: OnboardingWindow?
    #if DEBUG
    private var settingsPreviewWindow: NSWindow?
    #endif
    private var operationID: UUID?
    private var target: TextTarget?
    private var recordingFocusedTarget: TextTarget?
    private var releasePending = false
    private var speechReady = false
    private var recordingInput: RecordingInput?
    private var activeRecordingMode: RecordingMode?
    private var functionStopPending = false
    var selectionWillCopy: Bool { target?.isEditable != true }
    private var functionSelectionPending = false
    private var functionProbeActive = false
    private var functionProbeReleased = false
    private var outputMuteAvailable = true
    private var recordingCuePlayed = false
    private var pendingOutputMute: Task<Void, Never>?
    private var processingTask: Task<Void, Never>?
    private var processingBeganAt: TimeInterval?
    private var statusAnimationTask: Task<Void, Never>?
    private var lastInput: RewriteInput?
    var canRetry: Bool { phase == .failed && lastInput != nil }
    var canCopyAvailableText: Bool { phase == .failed && lastInput != nil && !(latestOutput.isEmpty && transcript.isEmpty) }
    private var lastIntent: TextInserter.Intent = .dictation
    private var watchdog: Task<Void, Never>?
    private var screenContextTask: Task<Void, Never>?
    private var screenContextRequestID: UUID?
    private var subscriptions = Set<AnyCancellable>()
    private let recorderLogger = Logger(subsystem: "app.refinery.macos", category: "recorder-action")

    private init() {
        if let data = UserDefaults.standard.data(forKey: "recentResults"),
           let records = try? JSONDecoder().decode([RecentResult].self, from: data) { recent = records }
        preferences.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncHotkeys() }
        }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.cancel() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--preview-") }) else { return }
                self?.refreshShortcuts()
                self?.cloudSync.refreshNow()
            }
        }
    }

    func start() {
        startStatusAnimation()
        let isPreview = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--preview-") }
        if !isPreview && preferences.soundEnabled {
            RecordingStartSound.prepare()
            RecordingStopSound.prepare()
        }
        if !isPreview { cloudSync.start() }
        if !isPreview && preferences.transcriptionModel == "parakeet-v3" { ParakeetService.shared.prepare() }
        preferences.$transcriptionModel.dropFirst().sink { model in
            if model == "parakeet-v3" { ParakeetService.shared.prepare() }
        }.store(in: &subscriptions)
        if !isPreview {
            hotkeys.onAction = { [weak self] action in
                Task { @MainActor in self?.handle(action) }
            }
            syncHotkeys()
            refreshShortcuts()
        }
        if (!isPreview && !UserDefaults.standard.bool(forKey: "onboardingFinished")) ||
            ProcessInfo.processInfo.arguments.contains("--preview-onboarding") {
            onboarding = OnboardingWindow(preferences: preferences, checkShortcuts: { [weak self] in
                if isPreview { return CGPreflightListenEventAccess() }
                guard let self else { return false }
                self.refreshShortcuts()
                return self.shortcutStatus == "Ready"
            }) { [weak self] in self?.finishOnboarding() }
            onboarding?.show()
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--preview-settings") ||
            ProcessInfo.processInfo.arguments.contains("--preview-settings-light") {
            let preview = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                                   styleMask: [.titled, .closable, .resizable],
                                   backing: .buffered, defer: false)
            preview.title = "Refinery Settings"
            preview.center()
            if ProcessInfo.processInfo.arguments.contains("--preview-settings-light") {
                preview.appearance = NSAppearance(named: .aqua)
            }
            preview.contentView = NSHostingView(rootView: SettingsView(state: self, preferences: preferences, appRules: appRules, cloudSync: cloudSync))
            preview.isReleasedWhenClosed = false
            settingsPreviewWindow = preview
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            preview.makeKeyAndOrderFront(nil)
        }
        if ProcessInfo.processInfo.arguments.contains("--smoke-test-api") {
            Task {
                let sample = RewriteInput(
                    text: "Please, um, thank Alex for helping with the proposal yesterday.",
                    context: [], prompt: preferences.prompt, vocabulary: preferences.vocabulary,
                    model: preferences.model)
                do {
                    let result = try await WritingClient.rewrite(sample)
                    Logger(subsystem: "app.refinery.macos", category: "smoke-test")
                        .info("Sample rewrite succeeded: \(result, privacy: .public)")
                } catch {
                    Logger(subsystem: "app.refinery.macos", category: "smoke-test")
                        .error("Sample rewrite failed: \(error.localizedDescription, privacy: .public)")
                }
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--smoke-test-parakeet") ||
            ProcessInfo.processInfo.arguments.contains("--smoke-test-parakeet-file") {
            ParakeetService.shared.prepare()
            Task {
                for _ in 0..<600 {
                    let service = ParakeetService.shared
                    if service.isReady {
                        Logger(subsystem: "app.refinery.macos", category: "smoke-test")
                            .info("Parakeet V3 ready")
                        if ProcessInfo.processInfo.arguments.contains("--smoke-test-parakeet-file") {
                            do {
                                let started = Date()
                                let file = URL(fileURLWithPath: "/private/tmp/refinery-parakeet-sample.aiff")
                                let result = try await service.transcribeFile(file)
                                Logger(subsystem: "app.refinery.macos", category: "smoke-test")
                                    .info("Parakeet file transcription in \(Date().timeIntervalSince(started), privacy: .public)s: \(result, privacy: .public)")
                            } catch {
                                Logger(subsystem: "app.refinery.macos", category: "smoke-test")
                                    .error("Parakeet file transcription failed: \(error.localizedDescription, privacy: .public)")
                            }
                        }
                        NSApp.terminate(nil)
                        return
                    }
                    if service.status.hasPrefix("Unavailable:") {
                        Logger(subsystem: "app.refinery.macos", category: "smoke-test")
                            .error("Parakeet V3 setup failed: \(service.status, privacy: .public)")
                        NSApp.terminate(nil)
                        return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--smoke-test-selection") {
            Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                rewriteSelection()
                Logger(subsystem: "app.refinery.macos", category: "smoke-test")
                    .info("Selection capture phase: \(String(describing: self.phase), privacy: .public); characters: \(self.transcript.count); frontmost: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none", privacy: .public); message: \(self.message, privacy: .public)")
            }
        }
        #endif
    }

    private func startStatusAnimation() {
        guard statusAnimationTask == nil else { return }
        statusAnimationTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                switch self.phase {
                case .preparing, .recording, .finalizing, .rewriting, .transcriptFallback:
                    self.statusFrame += 1
                    try? await Task.sleep(for: .milliseconds(32))
                default:
                    try? await Task.sleep(for: .milliseconds(160))
                }
            }
        }
    }

    private func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "onboardingFinished")
        onboarding?.close()
        onboarding = nil
        refreshShortcuts()
    }

    func refreshShortcuts() {
        if hotkeys.start() { shortcutStatus = "Ready" }
        else if !CGPreflightListenEventAccess() { shortcutStatus = "Input Monitoring needs a fresh grant or app restart" }
        else if !AccessibilityBridge.isTrusted { shortcutStatus = "Enable Accessibility for global shortcuts" }
        else { shortcutStatus = "Shortcut listener unavailable; quit and reopen Refinery" }
    }

    private func syncHotkeys() {
        hotkeys.shortcuts = (preferences.recordShortcut, preferences.rewriteShortcut)
        hotkeys.functionKeyEnabled = preferences.functionKeyRecordingEnabled
    }

    private func handle(_ action: HotkeyService.Action) {
        switch action {
        case .recordDown:
            if recordingInput == .shortcut && activeRecordingMode == .toggle &&
                (phase == .preparing || phase == .recording) {
                releaseRecording(for: .shortcut)
            } else {
                beginRecording(input: .shortcut)
            }
        case .recordUp:
            if activeRecordingMode == .hold { releaseRecording(for: .shortcut) }
        case .functionDown:
            if recordingInput == .functionKey && activeRecordingMode == .toggle &&
                (phase == .preparing || phase == .recording) {
                functionStopPending = true
                return
            }
            if [.complete, .copied, .noAudio, .failed].contains(phase) { cancel() }
            guard phase == .hidden, !functionProbeActive else { return }
            if let selected = AccessibilityBridge.capture(requireSelection: true) {
                rewriteSelection(using: selected)
                functionSelectionPending = false
            } else {
                let focused = AccessibilityBridge.capture()
                if let focused, !focused.isEditable {
                    let requestID = UUID()
                    operationID = requestID
                    functionProbeActive = true
                    functionProbeReleased = false
                    functionSelectionPending = true
                    processingTask = Task { [weak self] in
                        let selected = await AccessibilityBridge.captureSelectionByCopy()
                        guard let self, self.operationID == requestID, !Task.isCancelled else { return }
                        let released = self.functionProbeReleased
                        self.functionProbeActive = false
                        if let selected {
                            self.startSelectionRewrite(selected)
                            self.functionSelectionPending = false
                        } else {
                            self.functionSelectionPending = false
                            self.beginRecording(input: .functionKey, focused: focused)
                            if released && self.activeRecordingMode == .hold {
                                self.releaseRecording(for: .functionKey)
                            }
                        }
                    }
                } else {
                    beginRecording(input: .functionKey, focused: focused)
                }
            }
        case .functionUp:
            if functionProbeActive {
                functionProbeReleased = true
                return
            }
            functionSelectionPending = false
            if functionStopPending {
                functionStopPending = false
                releaseRecording(for: .functionKey)
            } else if activeRecordingMode == .hold {
                releaseRecording(for: .functionKey)
            }
        case .functionAborted:
            if functionStopPending {
                functionStopPending = false
            } else if (recordingInput == .functionKey && !releasePending) || functionSelectionPending {
                cancel()
            }
            functionSelectionPending = false
        case .rewrite: rewriteSelection()
        case .cancel: cancel()
        }
    }

    func beginRecording(input: RecordingInput = .shortcut, focused: TextTarget? = nil) {
        guard phase == .hidden else { return }
        guard !preferences.shortcutConflict else { showFailure("Resolve duplicate shortcuts in Settings first."); return }
        recorderLogger.info("record requested")
        cancel()
        lastInput = nil
        let id = UUID()
        operationID = id
        let focused = focused ?? AccessibilityBridge.capture()
        target = focused?.isEditable == true ? focused : nil
        recordingFocusedTarget = focused
        activeAppBundleID = appBundleID(for: target)
        activeAppRule = appRules.rule(for: activeAppBundleID)
        lengthAdjustment = activeAppRule?.lengthBias ?? preferences.defaultLengthBias
        context = []
        screenContextStatus = ""
        transcript = ""
        latestOutput = ""
        releasePending = false
        speechReady = false
        recordingInput = input
        activeRecordingMode = input == .menuBar ? .toggle : preferences.recordingMode
        outputMuteAvailable = true
        recordingCuePlayed = false
        phase = .preparing
        audioLevels = Array(repeating: 0, count: audioLevels.count)
        message = "Starting microphone…"
        if preferences.captureScreenAtStart { captureScreenContext() }
        processingTask = Task { [self] in
            do {
                try await speech.start(localeIdentifier: preferences.localeIdentifier, microphoneID: preferences.microphoneID,
                    useParakeet: preferences.transcriptionModel == "parakeet-v3", onCaptureStarted: { [weak self] in
                    guard let self, self.operationID == id else { return }
                    if self.releasePending {
                        if self.speech.stopCapture() { self.captureStopped(id: id) }
                        return
                    }
                    self.phase = .recording
                    switch input {
                    case .shortcut:
                        self.message = self.activeRecordingMode == .hold ? "Release shortcut to finish" : "Press shortcut again to finish"
                    case .functionKey:
                        self.message = self.activeRecordingMode == .hold ? "Release Fn to finish" : "Press Fn again to finish"
                    case .menuBar: self.message = "Choose Finish when you’re done"
                    }
                    let cueDuration = self.preferences.soundEnabled ? RecordingStartSound.play() : 0
                    self.recordingCuePlayed = cueDuration > 0
                    guard self.preferences.muteOutputWhileRecording else { return }
                    self.pendingOutputMute = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(cueDuration)) }
                        catch { return }
                        guard let self, self.operationID == id,
                              self.phase == .preparing || self.phase == .recording else { return }
                        self.outputMuteAvailable = self.outputMuter.begin()
                        if !self.outputMuteAvailable { self.message += " · Mac output could not be muted" }
                    }
                }, onText: { [weak self] text in
                    guard let self, self.operationID == id else { return }
                    self.transcript = text
                }, onLevel: { [weak self] value in
                    guard let self, self.operationID == id else { return }
                    self.audioLevels.removeFirst()
                    self.audioLevels.append(value)
                })
                guard operationID == id else { speech.cancel(); return }
                speechReady = true
                if releasePending { await finishRecording(id: id) }
                else {
                    recorderLogger.info("recording ready")
                    if preferences.muteOutputWhileRecording && !outputMuteAvailable {
                        message += " · Mac output could not be muted"
                    }
                    beginWatchdog(id: id)
                }
            } catch {
                guard operationID == id else { return }
                speech.cancel()
                let partial = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !partial.isEmpty {
                    await deliverTranscriptFallback(partial, id: id, reason: .unavailable)
                } else {
                    showFailure(error.localizedDescription)
                }
            }
        }
    }

    private func releaseRecording(for input: RecordingInput? = nil) {
        if let input, recordingInput != input { return }
        guard let id = operationID else { return }
        if phase == .preparing || (phase == .recording && !speechReady) {
            releasePending = true
            if speech.stopCapture() { captureStopped(id: id) }
            if phase == .recording {
                beginProcessing(.finalizing)
                message = "Finishing transcription…"
            }
            return
        }
        guard phase == .recording else { return }
        recorderLogger.info("stop requested")
        if speech.stopCapture() { captureStopped(id: id) }
        processingTask = Task { await finishRecording(id: id) }
    }

    private func captureStopped(id: UUID) {
        pendingOutputMute?.cancel()
        pendingOutputMute = nil
        let wasMuted = outputMuter.isActive
        outputMuter.end()
        guard recordingCuePlayed, preferences.soundEnabled else { return }
        if wasMuted {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.operationID == id, !Task.isCancelled else { return }
                RecordingStopSound.play()
            }
        } else {
            RecordingStopSound.play()
        }
    }

    func startMenuBarRecording() { beginRecording(input: .menuBar) }

    func finishRecordingFromControls() {
        guard phase == .recording || phase == .preparing else { return }
        releaseRecording()
    }

    private func beginProcessing(_ nextPhase: Phase) {
        if processingBeganAt == nil { processingBeganAt = ProcessInfo.processInfo.systemUptime }
        phase = nextPhase
    }

    private func minimumProcessingElapsed(id: UUID) async -> Bool {
        guard operationID == id, !Task.isCancelled else { return false }
        if let processingBeganAt {
            let remaining = max(0, 1 - (ProcessInfo.processInfo.systemUptime - processingBeganAt))
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) }
                catch { return false }
            }
        }
        return operationID == id && !Task.isCancelled
    }

    private func showNoAudio(id: UUID) async {
        guard await minimumProcessingElapsed(id: id) else { return }
        processingBeganAt = nil
        phase = .noAudio
        message = "Nothing recorded"
        try? await Task.sleep(for: .seconds(1.3))
        guard operationID == id, phase == .noAudio, !Task.isCancelled else { return }
        cancel()
    }

    private func finishRecording(id: UUID) async {
        guard operationID == id else { return }
        pendingOutputMute?.cancel()
        pendingOutputMute = nil
        watchdog?.cancel()
        recordingInput = nil
        activeRecordingMode = nil
        functionStopPending = false
        beginProcessing(.finalizing)
        recorderLogger.info("capture stopping")
        message = "Finishing transcription…"
        do {
            let transcriptionStart = Date()
            let final = try await speech.stop()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            Logger(subsystem: "app.refinery.macos", category: "timing")
                .info("Transcription finished in \(Date().timeIntervalSince(transcriptionStart), privacy: .public)s")
            guard operationID == id else { return }
            let usableTranscript = final.isEmpty ? transcript.trimmingCharacters(in: .whitespacesAndNewlines) : final
            transcript = usableTranscript
            guard !usableTranscript.isEmpty else { await showNoAudio(id: id); return }
            // Preserve the raw words before any network request or further processing.
            TextInserter.copy(usableTranscript)
            if screenContextTask != nil {
                for _ in 0..<8 where screenContextTask != nil {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard operationID == id, !Task.isCancelled else { return }
                }
                if screenContextTask != nil {
                    screenContextTask?.cancel()
                    screenContextTask = nil
                    screenContextRequestID = nil
                    screenContextStatus = "Screen context was not ready in time"
                }
            }
            let input = RewriteInput(text: usableTranscript, context: context,
                                     prompt: preferences.instructions(for: activeAppRule?.effectiveStyleID),
                                     vocabulary: preferences.vocabulary, model: preferences.model,
                                     appInstructions: activeAppRule?.instructions ?? "",
                                     lengthDirective: lengthDirective(for: usableTranscript, adjustment: lengthAdjustment))
            lastInput = input
            lastIntent = .dictation
            await rewrite(input, target: target, intent: .dictation, id: id)
        } catch {
            guard operationID == id else { return }
            recorderLogger.info("capture ended with \(String(describing: type(of: error)), privacy: .public)")
            let partial = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !partial.isEmpty {
                await deliverTranscriptFallback(partial, id: id, reason: .unavailable)
            } else if case SpeechFailure.noAudio = error {
                await showNoAudio(id: id)
            } else if await minimumProcessingElapsed(id: id) { showFailure(error.localizedDescription) }
        }
    }

    func rewriteSelection(using captured: TextTarget? = nil) {
        guard phase == .hidden else { return }
        cancel()
        lastInput = nil
        transcript = ""
        latestOutput = ""
        guard AccessibilityBridge.isTrusted else {
            showFailure("Enable Accessibility in Settings before rewriting a selection.")
            return
        }
        if let selected = captured ?? AccessibilityBridge.capture(requireSelection: true) {
            startSelectionRewrite(selected)
        } else {
            let requestID = UUID()
            operationID = requestID
            processingTask = Task { [weak self] in
                let selected = await AccessibilityBridge.captureSelectionByCopy()
                guard let self, self.operationID == requestID, !Task.isCancelled else { return }
                if let selected { self.startSelectionRewrite(selected) }
                else { self.showFailure("Select text to rewrite, then try again.") }
            }
        }
    }

    private func startSelectionRewrite(_ selected: TextTarget) {
        let id = UUID()
        operationID = id
        target = selected
        activeAppBundleID = appBundleID(for: selected)
        activeAppRule = appRules.rule(for: activeAppBundleID)
        transcript = selected.selectedText
        context = []
        lengthAdjustment = activeAppRule?.lengthBias ?? preferences.defaultLengthBias
        guard let id = operationID else { return }
        let lengthRequest = lengthDirective(for: transcript, adjustment: lengthAdjustment)
        let input = RewriteInput(text: transcript, context: [],
                                 prompt: preferences.instructions(for: activeAppRule?.effectiveStyleID),
                                 vocabulary: preferences.vocabulary, model: preferences.model,
                                 appInstructions: activeAppRule?.instructions ?? "",
                                 lengthDirective: lengthRequest)
        lastInput = input
        lastIntent = .replaceSelection
        beginProcessing(.rewriting)
        message = "Rewriting selection…"
        processingTask = Task { await rewrite(input, target: selected, intent: .replaceSelection, id: id) }
    }

    private func rewrite(_ input: RewriteInput, target: TextTarget?, intent: TextInserter.Intent, id: UUID) async {
        guard operationID == id else { return }
        beginProcessing(.rewriting)
        message = "Polishing writing…"
        do {
            let rewriteStart = Date()
            let output = try await WritingClient.rewrite(input)
            Logger(subsystem: "app.refinery.macos", category: "timing")
                .info("Rewrite finished in \(Date().timeIntervalSince(rewriteStart), privacy: .public)s")
            try Task.checkCancellation()
            guard operationID == id else { return }
            latestOutput = output
            guard await minimumProcessingElapsed(id: id) else { return }
            let delivery = await TextInserter.deliver(output, to: target, intent: intent)
            guard operationID == id else { return }
            processingBeganAt = nil
            phase = delivery.wasInserted ? .complete : .copied
            switch delivery {
            case .inserted:
                message = "Inserted"
            case .copied(reason: .accessibilityUnavailable):
                message = "Accessibility needed · copied to clipboard"
            case .copied:
                message = "Copied to clipboard"
            }
            if preferences.soundEnabled { CompletionSound.play() }
            if !delivery.wasInserted && preferences.resultNotificationsEnabled { ResultNotifications.copiedToClipboard() }
            if preferences.retainResults {
                recent.insert(RecentResult(input: input.text, output: output), at: 0)
                recent = Array(recent.prefix(20))
                saveRecent()
            }
            try? await Task.sleep(for: delivery.wasInserted ? .seconds(1.3) : .seconds(2))
            guard operationID == id, !Task.isCancelled else { return }
            phase = .hidden
            operationID = nil
        } catch {
            guard operationID == id, !Task.isCancelled else { return }
            if intent == .dictation {
                await deliverTranscriptFallback(input.text, id: id,
                                                reason: WritingFailureReason(error: error))
            } else {
                let reason = WritingFailureReason(error: error)
                TextInserter.copy(input.text)
                guard await minimumProcessingElapsed(id: id), operationID == id else { return }
                processingBeganAt = nil
                latestOutput = input.text
                phase = .copied
                message = "\(reason.label) · original selection copied"
                ResultNotifications.originalSelectionCopied(reason: reason.label)
                try? await Task.sleep(for: .seconds(2))
                guard operationID == id, !Task.isCancelled else { return }
                phase = .hidden
                operationID = nil
            }
        }
    }

    private func deliverTranscriptFallback(_ text: String, id: UUID,
                                           reason: WritingFailureReason) async {
        guard operationID == id, !text.isEmpty else { return }
        pendingOutputMute?.cancel()
        pendingOutputMute = nil
        outputMuter.end()
        latestOutput = text
        beginProcessing(.transcriptFallback)
        message = "\(reason.label) · using transcript"
        TextInserter.copy(text)
        guard await minimumProcessingElapsed(id: id) else { return }
        guard operationID == id, !Task.isCancelled else { return }
        processingBeganAt = nil
        phase = .copied
        message = "\(reason.label) · raw transcript copied"
        if preferences.soundEnabled { CompletionSound.play() }
        ResultNotifications.rawTranscriptCopied(reason: reason.label)
        if preferences.retainResults {
            recent.insert(RecentResult(input: text, output: text), at: 0)
            recent = Array(recent.prefix(20))
            saveRecent()
        }
        try? await Task.sleep(for: .seconds(2))
        guard operationID == id, !Task.isCancelled else { return }
        phase = .hidden
        operationID = nil
    }

    private func captureScreenContext() {
        guard phase == .recording || phase == .preparing else { return }
        guard CGPreflightScreenCaptureAccess() else {
            screenContextStatus = "Allow Screen Recording in Settings to use screen context"
            return
        }
        screenContextTask?.cancel()
        let requestID = UUID()
        screenContextRequestID = requestID
        screenContextStatus = "Reading screen…"
        let displayID = ScreenContextService.displayUnderPointer()
        let focused = recordingFocusedTarget
        screenContextTask = Task { [weak self] in
            do {
                let snapshot = try await ScreenContextService.captureContext(on: displayID)
                guard let self, self.screenContextRequestID == requestID, !Task.isCancelled else { return }
                self.context = snapshot.references(destination: AccessibilityBridge.destinationContext(for: focused))
                self.screenContextStatus = self.context.isEmpty ? "No readable context on screen" : "Screen context ready"
                self.screenContextTask = nil
            } catch {
                guard let self, self.screenContextRequestID == requestID, !Task.isCancelled else { return }
                self.screenContextStatus = "Screen capture unavailable; recording continues"
                self.screenContextTask = nil
            }
        }
    }

    func clearContext() {
        guard phase == .recording || phase == .preparing else { return }
        screenContextTask?.cancel()
        screenContextTask = nil
        screenContextRequestID = nil
        context.removeAll()
        screenContextStatus = "Screen context removed"
    }

    func retry() {
        guard canRetry, let input = lastInput else { return }
        let id = UUID()
        operationID = id
        processingTask?.cancel()
        processingTask = Task { await rewrite(input, target: target, intent: lastIntent, id: id) }
    }

    func copyAvailableText() {
        let text = latestOutput.isEmpty ? transcript : latestOutput
        guard !text.isEmpty else { return }
        TextInserter.copy(text)
        message = "Copied to clipboard"
        if preferences.soundEnabled { CompletionSound.play() }
    }

    func cancel() {
        pendingOutputMute?.cancel()
        pendingOutputMute = nil
        outputMuter.end()
        watchdog?.cancel()
        screenContextTask?.cancel()
        screenContextTask = nil
        screenContextRequestID = nil
        screenContextStatus = ""
        processingTask?.cancel()
        processingTask = nil
        processingBeganAt = nil
        operationID = nil
        recordingInput = nil
        activeRecordingMode = nil
        functionStopPending = false
        functionSelectionPending = false
        functionProbeActive = false
        functionProbeReleased = false
        activeAppRule = nil
        activeAppBundleID = nil
        recordingFocusedTarget = nil
        recordingCuePlayed = false
        speechReady = false
        phase = .hidden
        audioLevels = Array(repeating: 0, count: audioLevels.count)
        speech.cancel()
    }

    private func beginWatchdog(id: UUID) {
        watchdog?.cancel()
        watchdog = Task {
            for _ in 0..<240 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard operationID == id, phase == .recording else { return }
            }
            if operationID == id { showFailure("Recording stopped after two minutes. Try again."); speech.cancel() }
        }
    }

    private func showFailure(_ text: String) {
        pendingOutputMute?.cancel()
        pendingOutputMute = nil
        outputMuter.end()
        watchdog?.cancel()
        screenContextTask?.cancel()
        screenContextTask = nil
        screenContextRequestID = nil
        phase = .failed
        processingBeganAt = nil
        message = text
        if preferences.resultNotificationsEnabled { ResultNotifications.needsAttention(text) }
        let id = operationID
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, self.operationID == id, self.phase == .failed else { return }
            self.cancel()
        }
    }

    private func appBundleID(for target: TextTarget?) -> String? {
        let ownID = Bundle.main.bundleIdentifier
        let targetID = target.flatMap { NSRunningApplication(processIdentifier: $0.appPID)?.bundleIdentifier }
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return [targetID, frontID].compactMap { $0 }.first { $0 != ownID }
    }

    func chooseLength(_ adjustment: Double) {
        lengthAdjustment = adjustment
    }

    func chooseStyle(_ id: String?, for appBundleID: String?) {
        if let appBundleID,
           let index = appRules.rules.firstIndex(where: { $0.bundleID == appBundleID }) {
            appRules.rules[index].styleID = id
            appRules.rules[index].template = nil
            if activeAppRule?.bundleID == appBundleID {
                activeAppRule = appRules.rules[index]
            }
        } else if let id {
            preferences.selectWritingStyle(id)
        }
    }

    private func lengthDirective(for text: String, adjustment: Double) -> String {
        guard abs(adjustment) >= 0.08 else {
            return "Keep approximately the same length as the transcript."
        }
        let wordCount = max(1, text.split(whereSeparator: \.isWhitespace).count)
        let factor = adjustment < 0 ? 1 + adjustment * 0.6 : 1 + adjustment
        let targetCount = max(1, Int((Double(wordCount) * factor).rounded()))
        return "Aim for about \(targetCount) words. \(adjustment < 0 ? "Keep the shortest clear version that preserves the speaker's essential meaning and details. Do not restate a point in different words." : "Expand with helpful detail, but invent no facts.")"
    }

    func clearHistory() {
        recent.removeAll()
        saveRecent()
    }

    private func saveRecent() {
        UserDefaults.standard.set(try? JSONEncoder().encode(recent), forKey: "recentResults")
    }
}
