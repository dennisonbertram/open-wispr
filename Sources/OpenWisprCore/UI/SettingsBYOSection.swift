import SwiftUI

/// BYO provider editor + "Validate & Save to Keychain" probe UI (`REQ-017`).
struct BYOSettingsSection: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Section {
            Picker("Provider", selection: Binding(
                get: { viewModel.editingProvider },
                set: { viewModel.selectEditingProvider($0) }
            )) {
                ForEach(BYOProvider.allCases) { provider in
                    Text(isProviderActive(provider) ? "\(provider.title) (active)" : provider.title).tag(provider)
                }
            }
            .accessibilityLabel("Provider to edit")
            TextField("Endpoint URL", text: Binding(
                get: { viewModel.byoEndpoint },
                set: { viewModel.updateBYOEndpoint($0) }
            ), prompt: Text(viewModel.editingProvider.defaultEndpoint))
            .accessibilityLabel("BYO endpoint URL")
            TextField("Model name", text: Binding(
                get: { viewModel.byoModelName },
                set: { viewModel.updateBYOModelName($0) }
            ), prompt: Text(viewModel.editingProvider.defaultModelName))
            .accessibilityLabel("BYO model name")
            SecureField(viewModel.editingProvider.requiresAPIKey ? "API key" : "API key (optional)", text: Binding(
                get: { viewModel.byoAPIKey },
                set: { viewModel.updateBYOAPIKey($0) }
            ), prompt: Text(viewModel.editingProvider.requiresAPIKey ? "Required" : "Not needed for local Ollama"))
            .accessibilityLabel("API key")
            if let message = viewModel.byoValidationMessage {
                Label(message, systemImage: viewModel.byoValidationSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(viewModel.byoValidationSucceeded ? EditorialPaper.brandTeal : EditorialPaper.accentDangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer()
                if viewModel.isValidatingBYO {
                    ProgressView().controlSize(.small)
                    Text("Checking the connection…").foregroundStyle(.secondary)
                }
                Button("Validate & Save") { Task { await viewModel.validateAndSaveBYO() } }
                    .disabled(viewModel.isValidatingBYO)
                    .accessibilityLabel("Validate and save BYO API key to Keychain")
            }
        } header: {
            Text("Your Own AI Provider")
        } footer: {
            Text("Optional. The provider is used only after a one-token test succeeds. Keys are stored in the macOS Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func isProviderActive(_ provider: BYOProvider) -> Bool {
        viewModel.settingsStore.isProviderActive(provider, keychain: viewModel.keychain)
    }
}

/// Confirmation modal showing the exact GB footprint before wiping everything (TEST-015).
struct WipeConfirmationSheet: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Uninstall Open Wispr and erase all data?")
                .font(.headline)
            Text("This permanently deletes \(viewModel.footprintLabel) from this Mac:")
            VStack(alignment: .leading, spacing: 3) {
                bullet("Downloaded local models (Qwen3-4B, Parakeet, diarization)")
                bullet("SQLite database with all meetings, transcripts, summaries, dictations, dictionary, and voiceprints")
                bullet("Retained meeting audio chunks")
                bullet("BYO API keys in macOS Keychain")
                bullet("Preferences and the Login Item")
            }
            Text("This cannot be undone.")
                .foregroundStyle(EditorialPaper.accentDangerText)
            HStack(spacing: 8) {
                Spacer()
                PaperButton("Cancel", role: .secondary) { viewModel.cancelWipe() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel uninstall")
                PaperButton("Erase Everything", role: .danger) { _ = viewModel.confirmWipe() }
                    .accessibilityLabel("Confirm wipe all data")
            }
        }
        .padding(20)
        .frame(width: 460, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Confirm uninstall and wipe all data")
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("•").foregroundStyle(EditorialPaper.textSecondary)
            Text(text)
                .font(EditorialPaper.caption)
                .foregroundStyle(EditorialPaper.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
