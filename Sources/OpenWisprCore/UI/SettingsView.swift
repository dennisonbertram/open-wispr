import SwiftUI

/// `VIEW-06` — Settings. STEP-01 shell; STEP-08 implements the full settings surface.
public struct SettingsView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings")
                        .font(EditorialPaper.displayTitle(26))
                        .foregroundStyle(EditorialPaper.textPrimary)
                    Text("Everything runs locally on this Mac unless you explicitly turn on a BYO cloud provider.")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Privacy")
                        .font(EditorialPaper.sectionHeading)
                        .foregroundStyle(EditorialPaper.textPrimary)
                    PrivacyPillView(status: model.privacyStatus)
                    Text("Default routing: Local Parakeet-TDT-0.6B-v3 (ANE) + Local Qwen3-4B (GPU). Zero bytes leave this Mac.")
                        .font(EditorialPaper.body)
                        .foregroundStyle(EditorialPaper.textSecondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperCard()
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(EditorialPaper.bgCanvas)
    }
}
