import SwiftUI

/// Left navigation sidebar for the main window (`VIEW-04`).
public struct SidebarView: View {
    @ObservedObject private var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Open Wispr")
                    .font(EditorialPaper.displayTitle(22))
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text("Local voice, on your Mac")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 16)

            VStack(spacing: 4) {
                ForEach(AppModel.SidebarSection.allCases) { section in
                    sidebarRow(section)
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 16)

            VStack(alignment: .leading, spacing: 8) {
                TCCHealthBadge(status: model.tccHealth)
                PrivacyPillView(status: model.privacyStatus)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(width: 228)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(EditorialPaper.bgCanvas)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(EditorialPaper.borderHairline)
                .frame(width: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar navigation")
    }

    private func sidebarRow(_ section: AppModel.SidebarSection) -> some View {
        let isSelected = model.selectedSection == section
        return Button {
            model.selectedSection = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                Text(section.title)
                    .font(EditorialPaper.label)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous)
                    .fill(isSelected ? EditorialPaper.brandTealTint : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
