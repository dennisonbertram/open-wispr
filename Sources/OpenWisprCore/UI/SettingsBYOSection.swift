import SwiftUI

/// BYO provider editor + "Validate & Save to Keychain" probe UI (`REQ-017`).
struct BYOSettingsSection: View {
    @ObservedObject var viewModel: SettingsViewModel

    @State private var isExpanded = false

    var body: some View {
        Section {
            DisclosureRow(title: "Your own AI provider", isExpanded: $isExpanded)
                .onAppear { if BYOProvider.allCases.contains(where: isProviderActive) { isExpanded = true } }
            if isExpanded { fields }
        } footer: {
            if isExpanded {
                Text("OpenWispr tests the provider first, and uses it only if it works. Your key is kept in the macOS Keychain.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var fields: some View {
        Picker("Provider", selection: Binding(
            get: { viewModel.editingProvider },
            set: { viewModel.selectEditingProvider($0) }
        )) {
            ForEach(BYOProvider.allCases) { provider in
                Text(isProviderActive(provider) ? "\(provider.title) (active)" : provider.title).tag(provider)
            }
        }
        .accessibilityLabel("Provider to edit")
        LabeledContent("Endpoint URL") {
            TextField("Endpoint URL", text: Binding(
                get: { viewModel.byoEndpoint },
                set: { viewModel.updateBYOEndpoint($0) }
            ), prompt: Text(viewModel.editingProvider.defaultEndpoint))
                .frame(width: 320)
                .accessibilityLabel("Endpoint URL")
        }
        LabeledContent("Model name") {
            TextField("Model name", text: Binding(
                get: { viewModel.byoModelName },
                set: { viewModel.updateBYOModelName($0) }
            ), prompt: Text(viewModel.editingProvider.defaultModelName))
                .frame(width: 320)
                .accessibilityLabel("Model name")
        }
        LabeledContent(viewModel.editingProvider.requiresAPIKey ? "API key" : "API key (optional)") {
            SecureField("API key", text: Binding(
                get: { viewModel.byoAPIKey },
                set: { viewModel.updateBYOAPIKey($0) }
            ), prompt: Text(viewModel.editingProvider.requiresAPIKey ? "Required" : "Not needed for Ollama"))
                .frame(width: 320)
                .accessibilityLabel("API key")
        }
        if let message = viewModel.byoValidationMessage {
            Label(message, systemImage: viewModel.byoValidationSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(viewModel.byoValidationSucceeded ? EditorialPaper.brandTeal : EditorialPaper.accentDangerText)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 10) {
            Spacer()
            if viewModel.isValidatingBYO {
                ProgressView().controlSize(.small)
                Text("Checking the connection").foregroundStyle(.secondary)
            }
            Button("Check & Save") { Task { await viewModel.validateAndSaveBYO() } }
                .disabled(viewModel.isValidatingBYO)
                .accessibilityLabel("Check and save the API key")
        }
    }

    private func isProviderActive(_ provider: BYOProvider) -> Bool {
        viewModel.settingsStore.isProviderActive(provider, keychain: viewModel.keychain)
    }
}

/// Confirmation modal showing the exact GB footprint before wiping everything (TEST-015).
struct WipeConfirmationSheet: View {
    @ObservedObject var viewModel: SettingsViewModel
    let waitForModelLoading: () async -> Void
    @State private var isErasing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Uninstall OpenWispr and erase all data?")
                .font(.headline)
            Text("This permanently deletes \(viewModel.footprintLabel) from this Mac:")
            VStack(alignment: .leading, spacing: 3) {
                bullet("Downloaded speech and AI models")
                bullet("All meetings, transcripts, summaries, dictations, dictionary terms and saved voices")
                bullet("Saved meeting audio")
                bullet("API keys in the macOS Keychain")
                bullet("Preferences and the login item")
            }
            Text("This cannot be undone.")
                .foregroundStyle(EditorialPaper.accentDangerText)
            HStack(spacing: 8) {
                Spacer()
                PaperButton("Cancel", role: .secondary) { viewModel.cancelWipe() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel uninstall")
                    .disabled(isErasing)
                PaperButton(isErasing ? "Erasing" : "Erase Everything", role: .danger) {
                    isErasing = true
                    Task {
                        await waitForModelLoading()
                        _ = viewModel.confirmWipe()
                    }
                }
                .accessibilityLabel("Confirm wipe all data")
                .disabled(isErasing)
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
                .foregroundStyle(EditorialPaper.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
