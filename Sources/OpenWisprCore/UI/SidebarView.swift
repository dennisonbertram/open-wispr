import SwiftUI

/// Navigation (`VIEW-04`): a glass panel that floats inside the window, over the landscape.
public struct SidebarView: View {
    @ObservedObject private var model: AppModel
    @FocusState private var isFocused: Bool

    /// Space between the panel and the window's edges.
    static let inset: CGFloat = 10
    static let width: CGFloat = 204
    /// Where the content beside the panel starts.
    static let contentStart = inset + width

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(AppModel.SidebarSection.allCases) { row($0) }
            Spacer(minLength: 16)
            VStack(alignment: .leading, spacing: 8) {
                // Healthy permissions need no badge; only show it when something is wrong.
                if case .reset = model.tccHealth {
                    TCCHealthBadge(status: model.tccHealth)
                }
                PrivacyPillView(status: model.privacyStatus, plain: true)
            }
            .padding(.horizontal, 10)
        }
        .padding(.horizontal, 10)
        .padding(.top, 48) // Clears the window buttons.
        .padding(.bottom, 14)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .modifier(GlassPanelModifier())
        .padding(Self.inset)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            let all = AppModel.SidebarSection.allCases
            guard let index = all.firstIndex(of: model.selectedSection) else { return }
            if direction == .down, index + 1 < all.count { model.selectedSection = all[index + 1] }
            if direction == .up, index > 0 { model.selectedSection = all[index - 1] }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar navigation")
    }

    private func row(_ section: AppModel.SidebarSection) -> some View {
        let isSelected = model.selectedSection == section
        return Button { model.selectedSection = section } label: {
            HStack(spacing: 11) {
                Image(systemName: section.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textPrimary)
                    .frame(width: 18)
                Text(section.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .rowSelection(isSelected, isFocused: isFocused, cornerRadius: GlassDesign.panelRowRadius)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
