import SwiftUI
import AVFoundation
import ApplicationServices
import CoreGraphics
import Speech
import Carbon
import ServiceManagement
import Combine

private enum SettingsPage: String, CaseIterable, Identifiable {
    case general, recording, shortcuts, model, writing, apps, permissions, history

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .recording: "mic"
        case .shortcuts: "keyboard"
        case .model: "cpu"
        case .writing: "text.alignleft"
        case .apps: "square.grid.2x2"
        case .permissions: "hand.raised"
        case .history: "clock.arrow.circlepath"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var preferences: Preferences
    @ObservedObject var appRules: AppRuleStore
    @ObservedObject var cloudSync: CloudWritingSync
    @ObservedObject private var parakeet = ParakeetService.shared
    @State private var assetStatus = "Checking…"
    @State private var preparingAssets = false
    @State private var microphoneStatus = "Checking…"
    @State private var accessibilityStatus = "Checking…"
    @State private var screenStatus = "Checking…"
    @State private var microphones: [AudioInputDevice] = []
    @StateObject private var meter = MicrophoneMeter()
    @State private var launchAtLogin = false
    @State private var loginMessage = ""
    @State private var notificationMessage = ""
    @State private var syncKeys = false
    @State private var syncKeyMessage = ""
    @State private var selectedPage: SettingsPage = .general

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: $selectedPage) { page in
                Label(page.title, systemImage: page.symbol)
                    .tag(page)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 210)
        } detail: {
            Group {
                switch selectedPage {
                case .general: general
                case .recording: recording
                case .shortcuts: shortcuts
                case .model: ModelSettingsView(preferences: preferences)
                case .writing: WritingSettingsView(preferences: preferences, appRules: appRules, mode: .writing)
                case .apps: WritingSettingsView(preferences: preferences, appRules: appRules, mode: .apps)
                case .permissions: permissions
                case .history: HistorySettingsView(state: state, preferences: preferences)
                }
            }
            .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .toolbar(removing: .sidebarToggle)
        .toolbarVisibility(.hidden, for: .windowToolbar)
        .frame(minWidth: 780, minHeight: 560)
        .onAppear {
            selectedPage = .general
            microphones = AudioDevices.availableInputs()
            launchAtLogin = SMAppService.mainApp.status == .enabled
            syncKeys = KeychainStore.syncEnabled
            refreshPermissions()
        }
        .onDisappear { meter.stop() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("RefinerySettingsOpenGeneral"))) { _ in
            selectedPage = .general
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
            state.refreshShortcuts()
        }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            guard selectedPage == .permissions else { return }
            let wasTrusted = accessibilityStatus == "Allowed"
            refreshSystemPermissions()
            if accessibilityStatus == "Allowed" && (!wasTrusted || state.shortcutStatus != "Ready") {
                state.refreshShortcuts()
            }
        }
    }

    private var shortcuts: some View {
        Form {
            Section {
                Toggle("Use Fn key", isOn: $preferences.functionKeyRecordingEnabled)
                Picker("Recording mode", selection: $preferences.recordingMode) {
                    ForEach(RecordingMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                ShortcutEditor(title: preferences.functionKeyRecordingEnabled ? "Other recording shortcut" : "Recording shortcut",
                               icon: "mic", shortcut: $preferences.recordShortcut, compact: true)
            } header: {
                Text("Recording")
            } footer: {
                Text(recordingShortcutHelp)
            }
            Section {
                ShortcutEditor(title: "Rewrite selection", icon: "text.alignleft",
                               shortcut: $preferences.rewriteShortcut, compact: true)
                if preferences.shortcutConflict { Label("Shortcuts must be different.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } header: {
                Text("Rewriting")
            } footer: {
                Text(preferences.functionKeyRecordingEnabled
                     ? "Select text and press Fn, or use the shortcut above."
                     : "Select text and use the shortcut above.")
            }
        }
        .modifier(SettingsFormSurface())
    }

    private var recording: some View {
        Form {
            Section {
                Picker(selection: $preferences.transcriptionModel) {
                    Label("Parakeet V3", systemImage: "bolt.fill").tag("parakeet-v3")
                    Label("Apple Speech", systemImage: "waveform").tag("apple")
                } label: {
                    Label("Transcription", systemImage: "waveform")
                }
                if preferences.transcriptionModel == "parakeet-v3" && !parakeet.isReady {
                    SettingsStatusRow("Parakeet V3", icon: "waveform", status: parakeet.status,
                                      action: parakeet.isReady ? nil : "Prepare") { parakeet.prepare() }
                }
                TextField("Speech language", text: $preferences.localeIdentifier)
                    .help("For example, en_GB or en_US")
                LabeledContent("Microphone") {
                    Picker("Microphone", selection: $preferences.microphoneID) {
                        Text("System Default").tag("")
                        ForEach(microphones) { device in Text(device.name).tag(device.uid) }
                    }
                    .labelsHidden()
                    Button {
                        microphones = AudioDevices.availableInputs()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh microphones")
                }
                Toggle("Mute Mac output while recording", isOn: $preferences.muteOutputWhileRecording)
                HStack {
                    Button(meter.running ? "Stop test" : "Test microphone") {
                        if meter.running { meter.stop() }
                        else { Task { await meter.start(microphoneID: preferences.microphoneID) } }
                    }
                    ProgressView(value: meter.level).frame(width: 150)
                    Text(meter.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            } header: {
                Text("Speech")
            } footer: {
                Text("Transcription runs on this Mac. Muting restores the previous volume when recording ends.")
            }
            Section {
                Toggle("Use screen context when recording", isOn: Binding(
                    get: { preferences.captureScreenAtStart },
                    set: { enabled in
                        preferences.captureScreenAtStart = enabled
                        if enabled && !CGPreflightScreenCaptureAccess() {
                            _ = CGRequestScreenCaptureAccess()
                            refreshPermissions()
                        }
                    }
                ))
            } header: {
                Text("Screen context")
            } footer: {
                Text("At the start of each recording, Refinery reads the display under your pointer. Only relevant text and app details go to the writing service; the image stays on this Mac.")
            }
        }
        .modifier(SettingsFormSurface())
    }

    private var general: some View {
        Form {
            Section {
                HStack {
                    Text("Play recording and completion sounds")
                    Spacer()
                    Button("Preview") {
                        RecordingStartSound.play()
                        Task {
                            try? await Task.sleep(for: .milliseconds(850))
                            RecordingStopSound.play()
                            try? await Task.sleep(for: .milliseconds(650))
                            CompletionSound.play()
                        }
                    }
                        .controlSize(.small)
                        .help("Play the start, stop, and completion sounds")
                    Toggle("Play recording and completion sounds", isOn: $preferences.soundEnabled)
                        .labelsHidden()
                }
                Toggle("Notify about routine results", isOn: Binding(
                    get: { preferences.resultNotificationsEnabled },
                    set: { enabled in
                        if enabled {
                            Task {
                                let allowed = await ResultNotifications.requestPermission()
                                preferences.resultNotificationsEnabled = allowed
                                notificationMessage = allowed ? "" : "Allow notifications for Refinery in System Settings."
                            }
                        } else {
                            preferences.resultNotificationsEnabled = false
                            notificationMessage = ""
                        }
                    }
                ))
                if !notificationMessage.isEmpty {
                    Text(notificationMessage).foregroundStyle(.secondary)
                }
            } header: {
                Text("Feedback")
            } footer: {
                Text("If rewriting fails, Refinery copies your raw dictation. Result notifications are optional.")
            }
            Section {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: { newValue in
                    do {
                        if newValue { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                        launchAtLogin = newValue
                        loginMessage = ""
                    } catch { loginMessage = error.localizedDescription }
                }))
                if !loginMessage.isEmpty { Text(loginMessage).font(.caption).foregroundStyle(.orange) }
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { UpdateController.shared.checksAutomatically },
                    set: { UpdateController.shared.setAutomaticChecks($0) }
                ))
            } header: {
                Text("Startup and updates")
            }
            if cloudSync.available {
                Section {
                    Toggle("Sync writing settings with iCloud", isOn: Binding(
                        get: { cloudSync.enabled }, set: { cloudSync.setEnabled($0) }))
                    if cloudSync.enabled {
                        HStack {
                            Text(cloudSync.status).foregroundStyle(.secondary)
                            Spacer()
                            Button("Sync now") { cloudSync.refreshNow() }
                        }
                    }
                    if KeychainStore.canSyncKeys {
                        Toggle("Sync API keys with iCloud Keychain", isOn: $syncKeys)
                            .onChange(of: syncKeys) { _, value in
                                if !KeychainStore.setSyncEnabled(value) {
                                    syncKeys = false
                                    syncKeyMessage = "API key sharing is unavailable in this copy of Refinery."
                                } else {
                                    syncKeyMessage = ""
                                }
                            }
                        if !syncKeyMessage.isEmpty {
                            Text(syncKeyMessage).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("iCloud")
                } footer: {
                    Text("Writing settings use your private iCloud database. API keys use iCloud Keychain only if you turn on key syncing. Recordings and history stay on this Mac.")
                }
            }
        }
        .modifier(SettingsFormSurface())
    }

    private var recordingShortcutHelp: String {
        if preferences.functionKeyRecordingEnabled {
            return preferences.recordingMode == .hold
                ? "Hold Fn to record; release to finish. Pressing Fn with another key keeps its usual action."
                : "Press Fn to start or stop recording. Pressing Fn with another key keeps its usual action."
        }
        return preferences.recordingMode == .hold
            ? "Hold \(preferences.recordShortcut.label) to record; release to finish."
            : "Press \(preferences.recordShortcut.label) to start or stop recording."
    }

    private var permissions: some View {
        Form {
            Section("Recording") {
                SettingsStatusRow("Microphone", icon: "mic", status: microphoneStatus,
                                  action: microphoneStatus == "Allowed" ? nil : "Settings") {
                    Task { _ = await SpeechService.requestMicrophone(); openPrivacy("Microphone"); refreshPermissions() }
                }
                SettingsStatusRow("On-device speech", icon: "waveform", status: assetDisplayStatus,
                                  action: assetStatus == "Ready on device" ? nil : "Prepare") {
                    Task { try? await SpeechService.prepareAssets(localeIdentifier: preferences.localeIdentifier); refreshPermissions() }
                }
                SettingsStatusRow("Screen Recording", icon: "rectangle.dashed", status: screenStatus,
                                  action: screenStatus == "Allowed" ? nil : "Settings") {
                    _ = CGRequestScreenCaptureAccess()
                    openPrivacy("ScreenCapture")
                    refreshPermissions()
                }
            }
            Section {
                SettingsStatusRow("Accessibility", icon: "text.cursor", status: accessibilityStatus,
                                  action: accessibilityStatus == "Allowed" ? nil : "Settings") {
                    AccessibilityBridge.requestAccess()
                    openPrivacy("Accessibility")
                    refreshPermissions()
                }
                SettingsStatusRow("Global shortcuts", icon: "keyboard.badge.ellipsis",
                                  status: accessibilityStatus != "Allowed" ? "Waiting for Accessibility"
                                      : state.shortcutStatus == "Ready" ? "Ready" : "Listener unavailable",
                                  action: accessibilityStatus == "Allowed" && state.shortcutStatus != "Ready" ? "Retry" : nil) {
                        state.refreshShortcuts()
                }
            } header: {
                Text("Text and shortcuts")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Accessibility enables selected text and global shortcuts. Audio and screen images stay on this Mac; recognized screen text and app details go to your writing provider only when screen context is on.")
                    if accessibilityStatus != "Allowed" {
                        Text("Already enabled? Remove the old Refinery entry in System Settings, add the copy you opened, then quit and reopen Refinery.")
                        Button("Show this copy in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }
        .modifier(SettingsFormSurface())
        .onAppear { refreshPermissions() }
    }

    private var assetDisplayStatus: String {
        if preparingAssets { return "Preparing…" }
        return switch assetStatus {
        case "Ready on device": "Ready"
        case "Download required": "Not ready"
        case "Checking…": "Checking…"
        default: "Needs attention"
        }
    }

    private func refreshPermissions() {
        refreshSystemPermissions()
        Task { assetStatus = await SpeechService.assetStatus(localeIdentifier: preferences.localeIdentifier) }
    }

    private func refreshSystemPermissions() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphoneStatus = "Allowed"
        case .denied, .restricted: microphoneStatus = "Denied"
        case .notDetermined: microphoneStatus = "Not requested"
        @unknown default: microphoneStatus = "Unknown"
        }
        accessibilityStatus = AccessibilityBridge.isTrusted ? "Allowed" : "Not allowed"
        screenStatus = CGPreflightScreenCaptureAccess() ? "Allowed" : "Not allowed"
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct ShortcutEditor: View {
    let title: String
    let icon: String
    @Binding var shortcut: Shortcut
    var compact = false
    @State private var editing = false
    @State private var hovered = false
    @State private var draft = Shortcut.record
    private let keys: [(UInt16, String)] = [(49, "Space"), (8, "C"), (15, "R"), (3, "F"), (17, "T"), (45, "N"), (31, "O"), (35, "P")]
    var body: some View {
        Group {
            if compact {
                Button {
                    draft = shortcut
                    editing = true
                } label: {
                    HStack {
                        Text(title)
                        Spacer(minLength: 12)
                        Text(shortcut.label).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(hovered ? Color.primary.opacity(0.06) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .onHover { hovered = $0 }
            } else {
                SettingsActionRow(title: title, systemImage: icon, value: shortcut.label) {
                    draft = shortcut
                    editing = true
                }
            }
        }
        .sheet(isPresented: $editing) {
            VStack(spacing: 0) {
                Form {
                    Section("Key") {
                        Picker("Press", selection: $draft.keyCode) {
                            ForEach(keys, id: \.0) { key in Text(key.1).tag(key.0) }
                        }
                    }
                    Section("Modifiers") {
                        modifier("Control", flag: UInt64(controlKey))
                        modifier("Option", flag: UInt64(optionKey))
                        modifier("Shift", flag: UInt64(shiftKey))
                        modifier("Command", flag: UInt64(cmdKey))
                    }
                }
                .formStyle(.grouped)
                HStack {
                    Text(draft.label).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { editing = false }
                    Button("Save") { shortcut = draft; editing = false }
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.modifiers == 0)
                }
                .padding()
            }
            .frame(width: 360, height: 380)
        }
    }
    private func modifier(_ label: String, flag: UInt64) -> some View {
        Toggle(label, isOn: Binding(get: { draft.modifiers & flag != 0 }, set: { enabled in
            if enabled { draft.modifiers |= flag } else { draft.modifiers &= ~flag }
        }))
        .toggleStyle(.checkbox)
    }
}
