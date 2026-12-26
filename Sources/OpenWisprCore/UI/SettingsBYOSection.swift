import SwiftUI

/// BYO provider editor + "Validate & Save to Keychain" probe UI (`REQ-017`).
struct BYOSettingsSection: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(BYOProvider.allCases) { provider in
                    let selected = viewModel.editingProvider == provider
                    Button {
                        viewModel.selectEditingProvider(provider)
                    } label: {
                        HStack(spacing: 5) {
                            if isProviderActive(provider) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text(provider.title)
                                .font(EditorialPaper.caption)
                        }
                        .foregroundStyle(selected ? EditorialPaper.brandTeal : EditorialPaper.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .glassCapsuleChrome(
                            tint: selected ? EditorialPaper.brandTeal : nil,
                            interactive: true
                        )
                        .overlay(Capsule().strokeBorder(selected ? EditorialPaper.brandTeal : Color.clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit \(provider.title) BYO settings")
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(EditorialPaper.textSecondary)
                Text("Keys are stored only in macOS Keychain (com.openwispr.app.byo.\(viewModel.editingProvider.rawValue)). Never in UserDefaults, SQLite, or logs.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            fieldRow(label: "Endpoint URL") {
                PaperTextField(
                    placeholder: viewModel.editingProvider.defaultEndpoint,
                    text: Binding(
                        get: { viewModel.byoEndpoint },
                        set: { viewModel.updateBYOEndpoint($0) }
                    )
                )
                .accessibilityLabel("BYO endpoint URL")
            }
            fieldRow(label: "Model Name") {
                PaperTextField(
                    placeholder: viewModel.editingProvider.defaultModelName,
                    text: Binding(
                        get: { viewModel.byoModelName },
                        set: { viewModel.updateBYOModelName($0) }
                    )
                )
                .accessibilityLabel("BYO model name")
            }
            fieldRow(label: viewModel.editingProvider.requiresAPIKey ? "API Key" : "API Key (optional)") {
                SettingsAPIKeyField(
                    placeholder: viewModel.editingProvider.requiresAPIKey ? "Enter API key" : "Not required for local Ollama",
                    text: Binding(
                        get: { viewModel.byoAPIKey },
                        set: { viewModel.updateBYOAPIKey($0) }
                    )
                )
            }

            HStack(spacing: 10) {
                PaperButton("Validate & Save to Keychain", systemImage: "checkmark.shield", role: .primary) {
                    Task { await viewModel.validateAndSaveBYO() }
                }
                .disabled(viewModel.isValidatingBYO)
                .opacity(viewModel.isValidatingBYO ? 0.6 : 1)
                .accessibilityLabel("Validate and save BYO API key to Keychain")
                if viewModel.isValidatingBYO {
                    ProgressView().controlSize(.small)
                    Text("Sending 1-token probe…")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
            }

            if let message = viewModel.byoValidationMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: viewModel.byoValidationSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(viewModel.byoValidationSucceeded ? EditorialPaper.brandTeal : EditorialPaper.accentDangerText)
                    Text(message)
                        .font(EditorialPaper.caption)
                        .foregroundStyle(viewModel.byoValidationSucceeded ? EditorialPaper.brandTeal : EditorialPaper.accentDangerText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    BYOInsetSurface(
                        cornerRadius: EditorialPaper.radiusCard,
                        tint: viewModel.byoValidationSucceeded ? EditorialPaper.brandTealTint : EditorialPaper.accentDangerTint
                    )
                }
                .accessibilityLabel(viewModel.byoValidationMessage ?? "")
            } else if !isProviderActive(viewModel.editingProvider) {
                Text("Not active yet. A 1-token probe must succeed before the key is saved and badges switch to BYO.")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            PrivacyPillView(status: viewModel.privacyStatus)
                .accessibilityLabel("Privacy routing: \(viewModel.privacyStatus.pillText)")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            BYOInsetSurface(cornerRadius: EditorialPaper.radiusCard)
        }
    }

    private func isProviderActive(_ provider: BYOProvider) -> Bool {
        viewModel.settingsStore.isProviderActive(provider, keychain: viewModel.keychain)
    }

    private func fieldRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(EditorialPaper.label)
                .foregroundStyle(EditorialPaper.textPrimary)
                .frame(width: 110, alignment: .leading)
            content()
        }
    }
}

/// Key field styled like `PaperTextField` but masking input and never persisting it.
struct SettingsAPIKeyField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var fieldShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
    }

    var body: some View {
        SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(EditorialPaper.textMuted))
            .textFieldStyle(.plain)
            .font(EditorialPaper.body)
            .foregroundStyle(EditorialPaper.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                ZStack {
                    if reduceTransparency {
                        fieldShape.fill(EditorialPaper.bgSurface)
                    } else {
                        fieldShape.fill(.regularMaterial)
                        fieldShape.fill(EditorialPaper.controlSurfaceTint)
                    }
                }
            }
            .overlay {
                fieldShape.strokeBorder(
                    isFocused ? EditorialPaper.brandTeal : EditorialPaper.borderControl,
                    lineWidth: isFocused ? 2 : (colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth)
                )
            }
            .overlay {
                RoundedRectangle(cornerRadius: GlassDesign.controlRadius + 2, style: .continuous)
                    .stroke(
                        EditorialPaper.focusRing,
                        lineWidth: isFocused ? GlassDesign.focusRingWidth : 0
                    )
                    .padding(-GlassDesign.focusRingOffset)
                    .allowsHitTesting(false)
            }
            .shadow(
                color: EditorialPaper.glassShadow.opacity(isFocused ? 0 : 0.5),
                radius: 4,
                x: 0,
                y: 1
            )
            .focused($isFocused)
            .accessibilityLabel("API key")
    }
}

/// Confirmation modal showing the exact GB footprint before wiping everything (TEST-015).
struct WipeConfirmationOverlay: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        if viewModel.showWipeConfirmation {
            ZStack {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture { viewModel.cancelWipe() }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(EditorialPaper.accentDangerText)
                        Text("Uninstall Open Wispr and wipe all data?")
                            .font(EditorialPaper.sectionHeading)
                            .foregroundStyle(EditorialPaper.textPrimary)
                    }
                    Text("This permanently deletes \(viewModel.footprintLabel) from this Mac:")
                        .font(EditorialPaper.body)
                        .foregroundStyle(EditorialPaper.textPrimary)
                    VStack(alignment: .leading, spacing: 3) {
                        bullet("Downloaded local models (Qwen3-4B, Parakeet, diarization)")
                        bullet("SQLite database with all meetings, transcripts, summaries, dictionary, and voiceprints")
                        bullet("Retained meeting audio chunks")
                        bullet("BYO API keys in macOS Keychain")
                        bullet("Preferences and the Login Item")
                    }
                    Text("This cannot be undone.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.accentDangerText)
                    GlassCluster(spacing: 8) {
                        HStack(spacing: 8) {
                            Spacer()
                            PaperButton("Cancel", role: .secondary) {
                                viewModel.cancelWipe()
                            }
                            .accessibilityLabel("Cancel uninstall")
                            PaperButton("Wipe Everything", systemImage: "trash", role: .danger) {
                                _ = viewModel.confirmWipe()
                            }
                            .accessibilityLabel("Confirm wipe all data")
                        }
                    }
                }
                .padding(20)
                .frame(width: 480, alignment: .leading)
                .glassChromeSurface(cornerRadius: EditorialPaper.radiusCard)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Confirm uninstall and wipe all data")
            }
            .transition(.opacity)
        }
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

// MARK: - Glass helpers

/// Translucent inset surface for the BYO section inside the AI settings card.
private struct BYOInsetSurface: View {
    let cornerRadius: CGFloat
    let tint: Color?
    let fallback: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(cornerRadius: CGFloat = EditorialPaper.radiusCard, tint: Color? = nil, fallback: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.fallback = fallback ?? tint ?? EditorialPaper.bgSubtle
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if reduceTransparency {
                shape.fill(fallback)
            } else {
                shape.fill(.regularMaterial)
                shape.fill((tint ?? EditorialPaper.bgSubtle).opacity(0.45))
            }
            shape.strokeBorder(
                GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
            )
        }
        .compositingGroup()
        .accessibilityHidden(true)
    }
}
