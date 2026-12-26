import SwiftUI

/// Left navigation sidebar for the main window (`VIEW-04`).
///
/// Uses the native `.sidebar` vibrancy material (`SidebarGlassBackground`) with
/// a Liquid Glass selection chrome on the active nav row and a subtle hover
/// highlight on inactive rows.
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

            GlassCluster(spacing: 4) {
                VStack(spacing: 4) {
                    ForEach(AppModel.SidebarSection.allCases) { section in
                        SidebarRow(
                            section: section,
                            isSelected: model.selectedSection == section
                        ) {
                            model.selectedSection = section
                        }
                    }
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
        .background(SidebarGlassBackground())
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(EditorialPaper.glassStroke)
                .frame(width: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar navigation")
    }
}

/// Single sidebar navigation row with Liquid Glass selection chrome.
private struct SidebarRow: View {
    let section: AppModel.SidebarSection
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(rowBackground)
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

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            GlassChromeBackground(
                cornerRadius: 12,
                tint: EditorialPaper.brandTeal.opacity(0.28),
                interactive: true
            )
            .overlay(
                rowShape
                    .strokeBorder(EditorialPaper.brandTeal.opacity(0.22), lineWidth: 1)
                    .allowsHitTesting(false)
            )
        } else if isHovering {
            rowShape
                .fill(EditorialPaper.glassHighlight.opacity(0.10))
                .overlay(
                    rowShape
                        .strokeBorder(EditorialPaper.glassStroke.opacity(0.5), lineWidth: 1)
                        .allowsHitTesting(false)
                )
        } else {
            Color.clear
        }
    }
}
