import SwiftUI

/// Launch preflight recovery banners pinned to the top of `VIEW-04` (REQ-018).
public struct RecoveryBannersView: View {
    private let banners: [RecoveryBannerSpec]
    private let onAction: (RecoveryAction) -> Void

    public init(banners: [RecoveryBannerSpec], onAction: @escaping (RecoveryAction) -> Void) {
        self.banners = banners
        self.onAction = onAction
    }

    public var body: some View {
        if !banners.isEmpty {
            VStack(spacing: 0) {
                ForEach(banners) { banner in
                    bannerView(banner)
                }
            }
        }
    }

    private func bannerView(_ banner: RecoveryBannerSpec) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: banner.kind == .tccReset ? "exclamationmark.shield.fill" : "clock.arrow.circlepath")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(EditorialPaper.accentAmber)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(banner.title)
                    .font(EditorialPaper.bodyEmphasis)
                    .foregroundStyle(EditorialPaper.textPrimary)
                Text(banner.message)
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint = banner.tccutilHint, !hint.isEmpty {
                    HStack(spacing: 8) {
                        Text(hint)
                            .font(EditorialPaper.timestamp)
                            .foregroundStyle(EditorialPaper.textPrimary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(EditorialPaper.controlSurfaceTint)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(EditorialPaper.glassStroke.opacity(0.6), lineWidth: 1)
                            }
                        PaperButton("Copy", systemImage: "doc.on.doc", role: .secondary) {
                            onAction(.copyTCCResetHint)
                        }
                        .accessibilityLabel("Copy tccutil reset command")
                    }
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(banner.actions) { action in
                    PaperButton(action.title, role: paperRole(action.style)) {
                        onAction(action.action)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassContentSurface(cornerRadius: 0, tint: EditorialPaper.accentAmber)
        .overlay(alignment: .bottom) {
            Rectangle().fill(EditorialPaper.accentAmber.opacity(0.35)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recovery banner: \(banner.title)")
    }

    private func paperRole(_ style: RecoveryBannerAction.Style) -> PaperButtonRole {
        switch style {
        case .primary: return .primary
        case .secondary: return .secondary
        case .danger: return .danger
        }
    }
}
