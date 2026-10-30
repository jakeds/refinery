import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WritingSettingsView: View {
    enum Mode { case writing, apps }
    @ObservedObject var preferences: Preferences
    @ObservedObject var appRules: AppRuleStore
    let mode: Mode
    @State private var showingPromptGuide = false
    @State private var showingDeleteStyleConfirmation = false
    @State private var appRuleError = ""
    @State private var expandedRules: Set<String> = []

    private var selectedStyle: WritingStyle { preferences.selectedWritingStyle }
    private var styleSelection: Binding<String> {
        Binding(get: { preferences.styleLibrary.selectedID }, set: { preferences.selectWritingStyle($0) })
    }
    private var styleTitle: Binding<String> {
        Binding(get: { selectedStyle.title }, set: { preferences.updateWritingStyle(id: selectedStyle.id, title: $0) })
    }
    private var styleInstructions: Binding<String> {
        Binding(get: { selectedStyle.instructions }, set: { preferences.updateWritingStyle(id: selectedStyle.id, instructions: $0) })
    }

    var body: some View {
        Form {
            if mode == .writing {
                styleSection
                instructionsSection
                vocabularySection
            } else {
                appRulesSection
            }
        }
        .modifier(SettingsFormSurface())
        .sheet(isPresented: $showingPromptGuide) { WritingPromptGuideView() }
        .confirmationDialog("Delete \(selectedStyle.title)?", isPresented: $showingDeleteStyleConfirmation) {
            Button("Delete style", role: .destructive) {
                let id = selectedStyle.id
                preferences.removeWritingStyle(id)
                appRules.clearStyleReferences(id)
            }
        } message: {
            Text("Apps using this style will return to your default style.")
        }
    }

    private var styleSection: some View {
        Section {
            HStack {
                Picker("Style", selection: styleSelection) {
                    ForEach(preferences.styleLibrary.styles) { style in
                        Text(style.title).tag(style.id)
                    }
                }
                Button { _ = preferences.addWritingStyle() } label: {
                    Image(systemName: "plus")
                }
                .help("Create a style using these instructions")
                .accessibilityLabel("Add custom style")
            }
            if !selectedStyle.isBuiltIn {
                TextField("Name", text: styleTitle)
                    .accessibilityLabel("Style name")
            }
            LabeledContent("Length") {
                Slider(value: $preferences.defaultLengthBias, in: -1...1, step: 0.5)
                    .frame(width: 150)
                Text(WritingLength.label(for: preferences.defaultLengthBias))
                    .foregroundStyle(.secondary)
                    .frame(width: 95, alignment: .trailing)
            }
        } header: {
            Text("Default writing")
        } footer: {
            Text("Style and length work together. You can change length for one recording in the menu or set a different default for an app.")
        }
    }

    private var instructionsSection: some View {
        Section {
            TextEditor(text: styleInstructions)
                .font(.body)
                .frame(height: 180)
                .modifier(SettingsTextEditorSurface())
                .accessibilityLabel("Writing instructions")
            HStack {
                Button("Create with AI…") { showingPromptGuide = true }
                Spacer()
                if let original = selectedStyle.builtInPreset?.instructions {
                    Button("Reset style") { preferences.resetWritingStyle(selectedStyle.id) }
                        .disabled(selectedStyle.instructions == original)
                } else {
                    Button("Delete style…", role: .destructive) { showingDeleteStyleConfirmation = true }
                }
            }
        } header: {
            Text("Instructions")
        } footer: {
            Text("Saved automatically for \(selectedStyle.title). A spoken request for a specific length or format takes priority.")
        }
    }

    private var vocabularySection: some View {
        Section {
            TextEditor(text: $preferences.vocabulary)
                .font(.body)
                .frame(height: 70)
                .modifier(SettingsTextEditorSurface())
                .accessibilityLabel("Vocabulary")
        } header: {
            Text("Vocabulary")
        } footer: {
            Text("Names, acronyms and preferred spellings, one per line.")
        }
    }

    private var appRulesSection: some View {
        Section {
            HStack {
                Text("Give an app its own style or length.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add app…") { chooseAppForRule() }
            }
            if appRules.rules.isEmpty {
                Text("Your default writing settings are used in every app.")
                    .foregroundStyle(.secondary)
            }
            if !appRuleError.isEmpty { Text(appRuleError).foregroundStyle(.orange) }
            ForEach($appRules.rules) { $rule in
                SettingsDisclosureRow(rule.name, isExpanded: expansion(for: rule.bundleID)) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Style", selection: Binding(
                            get: { preferences.styleLibrary.style(for: rule.effectiveStyleID) == nil ? nil : rule.effectiveStyleID },
                            set: { rule.styleID = $0; rule.template = nil }
                        )) {
                            Text("Use default").tag(nil as String?)
                            ForEach(preferences.styleLibrary.styles) { style in
                                Text(style.title).tag(Optional(style.id))
                            }
                        }
                        Picker("Length", selection: $rule.lengthBias) {
                            Text("Use default").tag(nil as Double?)
                            Text("Much shorter").tag(Optional(-1.0))
                            Text("Shorter").tag(Optional(-0.5))
                            Text("Original").tag(Optional(0.0))
                            Text("Longer").tag(Optional(0.5))
                            Text("Much longer").tag(Optional(1.0))
                        }
                        Text("Extra instructions for \(rule.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $rule.instructions)
                            .font(.body)
                            .frame(height: 86)
                            .modifier(SettingsTextEditorSurface())
                            .accessibilityLabel("Instructions for \(rule.name)")
                        HStack {
                            Spacer()
                            Button("Remove app", role: .destructive) { appRules.remove(bundleID: rule.bundleID) }
                        }
                    }
                    .padding(.top, 8)
                }
            }
        } header: {
            Text("App settings")
        }
    }

    private func expansion(for bundleID: String) -> Binding<Bool> {
        Binding(get: { expandedRules.contains(bundleID) }, set: { expanded in
            if expanded { expandedRules.insert(bundleID) }
            else { expandedRules.remove(bundleID) }
        })
    }

    private func chooseAppForRule() {
        let panel = NSOpenPanel()
        panel.title = "Choose an app for a Refinery rule"
        panel.prompt = "Add App"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            Task { @MainActor in
                guard response == .OK, let url = panel.url else { return }
                guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier,
                      bundleID != Bundle.main.bundleIdentifier else {
                    appRuleError = "Choose a Mac app with a bundle identifier."
                    return
                }
                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? url.deletingPathExtension().lastPathComponent
                appRules.add(bundleID: bundleID, name: name)
                appRuleError = ""
            }
        }
    }
}
