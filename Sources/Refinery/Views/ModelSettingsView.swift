import SwiftUI

struct ModelSettingsView: View {
    @ObservedObject var preferences: Preferences
    @StateObject private var modelCatalog = WritingModelCatalog()
    @State private var keyDraft = ""
    @State private var hasSavedKey = false
    @State private var editingKey = false
    @State private var keyError = ""
    @State private var testInput = "Please, um, write a short thank you note to Alex for yesterday."
    @State private var testOutput = ""
    @State private var testing = false
    @State private var showingSetupHelp = false

    private var provider: WritingProvider { preferences.writingProvider }
    private var keyPage: URL {
        URL(string: provider == .openAI ? "https://platform.openai.com/api-keys" : "https://platform.claude.com/settings/keys")!
    }
    private var providerSelection: Binding<WritingProvider> {
        Binding(get: { preferences.writingProvider }, set: { preferences.selectWritingProvider($0) })
    }

    var body: some View {
        Form {
            accountSection
            modelSection
            testSection
        }
        .modifier(SettingsFormSurface())
        .onAppear { refreshProviderState() }
        .onChange(of: provider) { _, _ in
            keyDraft = ""
            editingKey = false
            keyError = ""
            testOutput = ""
            showingSetupHelp = false
            refreshProviderState()
        }
    }

    private var accountSection: some View {
        Section {
            Picker(selection: providerSelection) {
                ForEach(WritingProvider.allCases) { choice in
                    Label(choice.title, systemImage: choice.symbolName).tag(choice)
                }
            } label: {
                Label("Writing service", systemImage: "sparkles")
            }
            if provider == .apple {
                LabeledContent("On-device writing", value: OnDeviceWritingClient.isAvailable ? "Ready" : "Not ready")
            } else if hasSavedKey && !editingKey {
                HStack {
                    Text("API key saved in Keychain")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Replace…") { editingKey = true }
                }
            } else {
                HStack {
                    SecureField("\(provider.title) API key", text: $keyDraft)
                    Button("Save key") { saveKey() }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if hasSavedKey {
                        Button("Cancel") { keyDraft = ""; editingKey = false }
                    }
                }
            }
            if provider != .apple && !hasSavedKey {
                if !keyError.isEmpty { Text(keyError).foregroundStyle(.orange) }
                Link("Get a \(provider.title) API key", destination: keyPage)
                SettingsDisclosureRow("Show me how", isExpanded: $showingSetupHelp) {
                VStack(alignment: .leading, spacing: 8) {
                    if provider == .openAI {
                        Text("On API keys, press Create new secret key and paste it above.")
                            .foregroundStyle(.secondary)
                        Text("In Limits → Spend, press Edit spend limit. Set a monthly amount, turn on Enforce a hard limit, then Save.")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Link("API keys", destination: URL(string: "https://platform.openai.com/api-keys")!)
                            Link("Spend limits", destination: URL(string: "https://platform.openai.com/settings/organization/limits")!)
                        }
                    } else {
                        Text("In Settings → API keys, press Create key. Choose a personal key for one workspace and paste it above.")
                            .foregroundStyle(.secondary)
                        Text("In Billing → Spend limits, press Set limit (or Adjust limit) and choose a monthly cap.")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Link("API keys", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                            Link("Spend limits", destination: URL(string: "https://platform.claude.com/settings/billing")!)
                        }
                    }
                }
                .padding(.vertical, 6)
                }
            }
        } header: {
            Text("Writing service")
        } footer: {
            Text("Apple Intelligence has no API cost. OpenAI and Claude can make more nuanced edits, but use paid APIs.")
        }
    }

    private var modelSection: some View {
        Section("Model") {
            if provider == .apple {
                LabeledContent("Writing model", value: "On-device")
                Text(modelCatalog.message(for: .apple) ?? "Checking availability…")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Picker(selection: $preferences.model) {
                if !modelCatalog.models(for: provider).contains(where: { $0.id == preferences.model }) {
                    Text(preferences.model).tag(preferences.model)
                }
                ForEach(modelCatalog.models(for: provider)) { model in
                    Text(model.name == model.id ? model.id : "\(model.name) · \(model.id)")
                        .tag(model.id)
                }
                } label: {
                    Label("Writing model", systemImage: "sparkles")
                }
                HStack {
                if modelCatalog.loading.contains(provider) { ProgressView().controlSize(.small) }
                if let message = modelCatalog.message(for: provider) {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                } else if !modelCatalog.loading.contains(provider) && hasSavedKey {
                    Text("\(modelCatalog.models(for: provider).count) models available")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh models") { modelCatalog.refresh(provider) }
                    .disabled(!hasSavedKey || modelCatalog.loading.contains(provider))
                }
            }
        }
    }

    private var testSection: some View {
        Section("Try your instructions") {
            TextField("Sample input", text: $testInput)
            HStack {
                Spacer()
                Button(testing ? "Rewriting…" : "Rewrite sample") { rewriteSample() }
                    .disabled(testing || testInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (provider == .apple ? !OnDeviceWritingClient.isAvailable : !hasSavedKey))
            }
            if !testOutput.isEmpty { Text(testOutput).textSelection(.enabled) }
        }
    }

    private func refreshProviderState() {
        if provider == .apple {
            hasSavedKey = false
            modelCatalog.refresh(.apple)
            return
        }
        // The debug preview should not ask Keychain to unlock a production key.
        if ProcessInfo.processInfo.arguments.contains("--preview-settings") {
            hasSavedKey = false
            modelCatalog.showMissingKey(provider)
        } else {
            hasSavedKey = !KeychainStore.read(for: provider).isEmpty
            modelCatalog.refresh(provider)
        }
    }

    private func saveKey() {
        KeychainStore.write(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: provider)
        hasSavedKey = !KeychainStore.read(for: provider).isEmpty
        if hasSavedKey {
            keyDraft = ""
            editingKey = false
            keyError = ""
            modelCatalog.refresh(provider)
        } else {
            keyError = "The key could not be saved in Keychain."
        }
    }

    private func rewriteSample() {
        testing = true
        testOutput = ""
        let input = RewriteInput(text: testInput, context: [], prompt: preferences.prompt,
                                 vocabulary: preferences.vocabulary, model: preferences.model)
        Task {
            do { testOutput = try await WritingClient.rewrite(input) }
            catch { testOutput = error.localizedDescription }
            testing = false
        }
    }
}
