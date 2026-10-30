import SwiftUI

struct HistorySettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var preferences: Preferences
    @State private var expandedID: UUID?
    @State private var showingDeleteConfirmation = false

    var body: some View {
        Form {
            Section {
                Toggle("Keep recent results on this Mac", isOn: $preferences.retainResults)
                if !state.recent.isEmpty {
                    Button("Delete history…", role: .destructive) {
                        showingDeleteConfirmation = true
                    }
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("Refinery keeps up to 20 results on this Mac. History is not synced to iCloud.")
            }

            Section("Recent results") {
                if state.recent.isEmpty {
                    Text("No saved results yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.recent) { record in
                        DisclosureGroup(isExpanded: expansion(for: record.id)) {
                            VStack(alignment: .leading, spacing: 12) {
                                resultBlock("Result", text: record.output, button: "Copy result")
                                if record.input != record.output {
                                    resultBlock("Original", text: record.input, button: "Copy original")
                                }
                            }
                            .padding(.vertical, 8)
                        } label: {
                            HStack(spacing: 16) {
                                Text(record.output.replacingOccurrences(of: "\n", with: " "))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 8)
                                Text(record.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .modifier(SettingsFormSurface())
        .confirmationDialog("Delete all recent results?", isPresented: $showingDeleteConfirmation,
                            titleVisibility: .visible) {
            Button("Delete all results", role: .destructive) {
                state.clearHistory()
                expandedID = nil
            }
        } message: {
            Text("This removes saved results from this Mac.")
        }
    }

    private func expansion(for id: UUID) -> Binding<Bool> {
        Binding(get: { expandedID == id }, set: { expandedID = $0 ? id : nil })
    }

    private func resultBlock(_ title: String, text: String, button: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(button) { TextInserter.copy(text) }
                    .controlSize(.small)
            }
            Text(text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
