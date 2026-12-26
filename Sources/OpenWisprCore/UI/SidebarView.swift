import SwiftUI

/// Left navigation sidebar for the main window (`VIEW-04`).
///
/// A floating Liquid Glass panel inset from the window edge; the traffic lights
/// sit inside its top band. Selection is a tinted fill, not glass on glass.
public struct SidebarView: View {
    @ObservedObject private var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Open Wispr")
                    .font(EditorialPaper.displayTitle(20))
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text("Local voice, on your Mac")
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, GlassDesign.titlebarHeight - GlassDesign.sidebarInset + 4)
            .padding(.bottom, 14)

            VStack(spacing: 2) {
                ForEach(AppModel.SidebarSection.allCases) { section in
                    SidebarRow(
                        section: section,
                        isSelected: model.selectedSection == section
                    ) {
                        model.selectedSection = section
                    }
                }
            }
            .padding(.horizontal, 8)

            Spacer(minLength: 16)

            VStack(alignment: .leading, spacing: 8) {
                TCCHealthBadge(status: model.tccHealth)
                PrivacyPillView(status: model.privacyStatus)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(width: 216)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .glassChromeSurface(cornerRadius: GlassDesign.sidebarRadius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar navigation")
    }
}

/// Single sidebar navigation row.
private struct SidebarRow: View {
    let section: AppModel.SidebarSection
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: section.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                Text(section.title)
                    .font(EditorialPaper.label)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? EditorialPaper.brandTeal : EditorialPaper.textPrimary)
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(rowShape.fill(rowFill))
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: GlassDesign.animationDuration)) {
                isHovering = hovering
            }
        }
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var rowFill: Color {
        if isSelected { return EditorialPaper.brandTeal.opacity(0.18) }
        return EditorialPaper.textPrimary.opacity(isHovering ? 0.07 : 0)
    }
}
