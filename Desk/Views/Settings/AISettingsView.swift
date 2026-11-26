import SwiftUI

/// Settings → AI: which model thinks about the week, and the Claude key when it's Claude.
struct AISettingsView: View {
    @Environment(AppSettings.self) private var settings
    @State private var keyDraft = ""
    @State private var keySaved = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Think with") {
                Picker("Model", selection: $settings.aiProvider) {
                    ForEach(AIProvider.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text(settings.aiProvider == .apple
                     ? (AppleWeekAdvisor.isAvailable
                        ? "Apple Intelligence is available on this Mac. Everything stays here."
                        : "Apple Intelligence isn't available on this Mac (it needs macOS 26, Apple silicon and Apple Intelligence turned on). The weekly review's check step will say so.")
                     : "The weekly review's check step sends your answers, next week's intentions and tasks, and the week's blocks and meetings to Anthropic with your own key, once per reply. Nothing else in Desk ever uses the network.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if settings.aiProvider == .claude {
                Section("Claude") {
                    HStack {
                        SecureField(settings.claudeKeyPresent ? "A key is saved" : "sk-ant-…", text: $keyDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { saveKey() }
                        Button(settings.claudeKeyPresent && keyDraft.isEmpty ? "Remove" : "Save") {
                            if keyDraft.isEmpty { settings.setClaudeKey(nil) } else { saveKey() }
                        }
                        .disabled(!settings.claudeKeyPresent && keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    TextField("Model", text: $settings.claudeModel, prompt: Text(ClaudeClient.defaultModel))
                        .textFieldStyle(.roundedBorder)
                    Text(settings.claudeKeyPresent
                         ? "Your key is kept in the macOS keychain, never in a backup or the shared folder.\(keySaved ? " Saved." : "")"
                         : "Create a key at console.anthropic.com. It goes into the macOS keychain, never into a backup or the shared folder.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        settings.setClaudeKey(key)
        keyDraft = ""
        keySaved = true
    }
}
