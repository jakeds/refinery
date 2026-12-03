import SwiftUI
import ApplicationServices
import Combine
import AVFoundation

struct OnboardingView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject private var parakeet = ParakeetService.shared
    let finish: () -> Void
    let checkShortcuts: () -> Bool

    @State private var step = 0
    @State private var status = ""
    @State private var microphoneReady = false
    @State private var microphoneDenied = false
    @State private var accessibilityReady = false
    @State private var shortcutsReady = false
    @State private var appleSpeechStatus = "Checking…"
    @State private var keyDraft = ""
    @State private var hasSavedKey = false
    @State private var showingPromptGuide = false

    private let titles = ["Get started with Refinery", "Turn speech into text", "Choose how it writes", "Allow access", "Ready to use"]
    private var isPreview: Bool { ProcessInfo.processInfo.arguments.contains("--preview-onboarding") }
    static let windowHeight: CGFloat = 450
    private var provider: WritingProvider { preferences.writingProvider }
    private var writingReady: Bool {
        provider == .apple ? OnDeviceWritingClient.isAvailable : hasSavedKey
    }
    private var canContinue: Bool {
        if isPreview { return true }
        switch step {
        case 1: return microphoneReady
        case 2: return writingReady
        case 3: return accessibilityReady && shortcutsReady
        case 4: return microphoneReady && writingReady && accessibilityReady && shortcutsReady
        default: return true
        }
    }
    private var requirementHint: String? {
        guard !isPreview else { return nil }
        switch step {
        case 1 where !microphoneReady: return "Allow microphone access to continue."
        case 2 where !writingReady:
            return provider == .apple
                ? "Enable Apple Intelligence, or choose a service with an API key."
                : "Save an API key, or choose Apple Intelligence."
        case 3 where !accessibilityReady:
            return "Already enabled? Check that macOS lists the copy you opened, then quit and reopen Refinery."
        case 3 where !shortcutsReady:
            return "Quit and reopen Refinery, then retry the shortcut check."
        case 4 where !canContinue: return "Complete the missing setup before finishing."
        default: return nil
        }
    }
    private var providerSelection: Binding<WritingProvider> {
        Binding(get: { preferences.writingProvider }, set: { preferences.selectWritingProvider($0) })
    }
    private var keyURL: URL {
        URL(string: provider == .openAI
            ? "https://platform.openai.com/api-keys"
            : "https://platform.claude.com/settings/keys")!
    }
    private var billingURL: URL {
        URL(string: provider == .openAI
            ? "https://platform.openai.com/settings/organization/limits"
            : "https://platform.claude.com/settings/billing")!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(titles[step])
                .font(.title.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.bottom, step == 0 ? 12 : 22)

            if step == 0 {
                shortcutIllustration.padding(.bottom, 16)
                Text("Speak in any app. Refinery transcribes on this Mac, then can tidy the text before inserting it. Next we’ll set up speech, writing, and permissions.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 390)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 16)
            }

            stepContent
                .id(step)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.opacity)
                .clipped()

            if !status.isEmpty || requirementHint != nil {
                Text(status.isEmpty ? requirementHint ?? "" : status)
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 10)
            }
            ZStack {
                Text("\(step + 1) of \(titles.count)")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    if step > 0 { Button("Back") { move(to: step - 1) } }
                    Spacer()
                    Button(step == titles.count - 1 ? "Finish" : "Continue") {
                        if step == titles.count - 1 { finish() }
                        else { move(to: step + 1) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canContinue)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 42)
        .padding(.bottom, 20)
        .frame(width: 480, height: Self.windowHeight)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { refreshPermissions(); refreshKey() }
        .onChange(of: provider) { _, _ in keyDraft = ""; refreshKey(); status = "" }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            if step == 3 { refreshPermissions() }
        }
        .sheet(isPresented: $showingPromptGuide) { WritingPromptGuideView() }
    }

    private var shortcutIllustration: some View {
        HStack(spacing: 12) {
            Text(preferences.functionKeyRecordingEnabled ? "fn" : preferences.recordShortcut.label)
                .font(.system(.body, design: .rounded, weight: .medium))
                .frame(width: preferences.functionKeyRecordingEnabled ? 40 : 78, height: 30)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Image(systemName: "record.circle")
                .font(.title3)
                .foregroundStyle(.red)
            Text(preferences.recordingMode == .hold ? "Hold to record" : "Press to start or stop")
                .font(.callout)
        }
        .frame(maxWidth: .infinity)
    }

    private var stepContent: some View {
        Form {
            switch step {
            case 0:
                Section {
                    Toggle("Use Fn to record", isOn: $preferences.functionKeyRecordingEnabled)
                    if preferences.functionKeyRecordingEnabled {
                        Picker("Fn behaviour", selection: $preferences.recordingMode) {
                            ForEach(RecordingMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }
                    }
                    if !preferences.functionKeyRecordingEnabled {
                        ShortcutEditor(title: "Recording shortcut", icon: "keyboard",
                                       shortcut: $preferences.recordShortcut, compact: true)
                    }
                } footer: {
                    Text(preferences.functionKeyRecordingEnabled
                         ? (preferences.recordingMode == .hold
                            ? "Release Fn to finish. Add another shortcut in Settings if you like."
                            : "Press Fn again to finish. Add another shortcut in Settings if you like.")
                         : "Use the chosen shortcut to record. You can change it in Settings.")
                }
            case 1:
                Section {
                    Picker(selection: $preferences.transcriptionModel) {
                        Label("Parakeet V3", systemImage: "bolt.fill").tag("parakeet-v3")
                        Label("Apple Speech", systemImage: "waveform").tag("apple")
                    } label: {
                        Label("Transcription", systemImage: "waveform")
                    }
                    SettingsStatusRow("Microphone", icon: "mic",
                                      status: microphoneReady ? "Allowed" : "Needed",
                                      action: microphoneReady ? nil : microphoneDenied ? "Settings" : "Allow",
                                      showsIcon: false) {
                        if microphoneDenied { openPrivacy("Microphone") }
                        else {
                            Task {
                                microphoneReady = await SpeechService.requestMicrophone()
                                refreshPermissions()
                            }
                        }
                    }
                    if preferences.transcriptionModel == "parakeet-v3" && !parakeet.isReady {
                        SettingsStatusRow("Parakeet V3", icon: "waveform", status: parakeet.status,
                                          action: "Prepare", showsIcon: false) { parakeet.prepare() }
                    }
                    if preferences.transcriptionModel == "apple" {
                        SettingsStatusRow("Apple Speech", icon: "waveform", status: appleSpeechStatus,
                                          action: "Prepare", showsIcon: false) { prepareAppleSpeech() }
                    }
                } footer: {
                    Text("Parakeet transcribes quickly on this Mac. Choose how to refine the text next.")
                }
            case 2:
                Section {
                    Picker(selection: providerSelection) {
                        ForEach(WritingProvider.allCases) { choice in
                            Label(choice.title, systemImage: choice.symbolName).tag(choice)
                        }
                    } label: {
                        Label("Writing service", systemImage: "sparkles")
                    }
                    if provider == .apple {
                        LabeledContent("On-device model", value: OnDeviceWritingClient.isAvailable ? "Ready" : "Not ready")
                    } else if hasSavedKey {
                        LabeledContent("API key", value: "Saved")
                    } else {
                        HStack {
                            SecureField("Paste API key", text: $keyDraft)
                            Button("Save") { saveKey() }
                                .disabled(isPreview || keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    if provider != .apple && !hasSavedKey {
                        Link("Get a \(provider.title) API key", destination: keyURL)
                        Link("Set a spending limit", destination: billingURL)
                    }
                } footer: {
                    Text("Apple Intelligence has no API cost. OpenAI and Claude can make more nuanced edits, but use paid APIs.")
                }
            case 3:
                Section {
                    SettingsStatusRow("Accessibility", icon: "text.cursor",
                                      status: accessibilityReady ? "Allowed" : "Needed",
                                      action: accessibilityReady ? nil : "Settings", showsIcon: false) {
                        AccessibilityBridge.requestAccess()
                        openPrivacy("Accessibility")
                    }
                    SettingsStatusRow("Global shortcuts", icon: "keyboard",
                                      status: !accessibilityReady ? "Waiting for Accessibility" : shortcutsReady ? "Ready" : "Unavailable",
                                      action: accessibilityReady && !shortcutsReady ? "Retry" : nil, showsIcon: false) {
                        refreshPermissions()
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Accessibility lets Refinery insert text and use Fn and other shortcuts.")
                        if !accessibilityReady {
                            Button("Show this copy in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
            default:
                Section {
                    LabeledContent("Record", value: preferences.functionKeyRecordingEnabled
                                   ? (preferences.recordingMode == .hold ? "Hold Fn" : "Fn · press to start/stop")
                                   : preferences.recordShortcut.label)
                    ShortcutEditor(title: "Rewrite selected text", icon: "text.alignleft",
                                   shortcut: $preferences.rewriteShortcut, compact: true)
                    if !hasSavedKey {
                        Text(provider == .apple
                             ? "Apple Intelligence isn't ready. You can still record raw dictation."
                             : "Add an API key in Settings → Model to refine writing.")
                            .foregroundStyle(.secondary)
                    }
                    Button("Personalize writing…") { showingPromptGuide = true }
                } footer: {
                    Text("Results replace the selection when possible, or go to the clipboard.")
                }
            }
        }
        .formStyle(.grouped)
        .contentMargins(.top, 0, for: .scrollContent)
    }

    private func move(to newStep: Int) {
        withAnimation(.easeInOut(duration: 0.18)) { step = newStep }
        status = ""
        refreshPermissions()
        if newStep == 1 {
            if preferences.transcriptionModel == "parakeet-v3" { parakeet.prepare() }
            Task { appleSpeechStatus = await SpeechService.assetStatus(localeIdentifier: preferences.localeIdentifier) }
        }
        if newStep == 2 { refreshKey() }
    }

    private func refreshPermissions() {
        microphoneReady = SpeechService.microphoneAuthorized()
        microphoneDenied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied
        accessibilityReady = AccessibilityBridge.isTrusted
        shortcutsReady = accessibilityReady && checkShortcuts()
    }

    private func refreshKey() {
        if provider == .apple { hasSavedKey = OnDeviceWritingClient.isAvailable; return }
        guard !isPreview else { hasSavedKey = false; return }
        hasSavedKey = !KeychainStore.read(for: provider).isEmpty
    }

    private func saveKey() {
        guard !isPreview else { return }
        KeychainStore.write(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: provider)
        refreshKey()
        if hasSavedKey { keyDraft = ""; status = "Key saved in this Mac’s Keychain." }
        else { status = "Couldn’t save the key. Try again or add it later in Settings." }
    }

    private func prepareAppleSpeech() {
        appleSpeechStatus = "Preparing…"
        Task {
            do {
                try await SpeechService.prepareAssets(localeIdentifier: preferences.localeIdentifier)
                appleSpeechStatus = "Ready on device"
            } catch { appleSpeechStatus = error.localizedDescription }
        }
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
