import SwiftUI

/// Launch preflight recovery banners pinned to the top of `VIEW-04` (REQ-018).
public struct RecoveryBannersView: View {
    private let banners: [RecoveryBannerSpec]
    private let onAction: (RecoveryAction) -> Void
    @State private var discarding: String?

    public init(banners: [RecoveryBannerSpec], onAction: @escaping (RecoveryAction) -> Void) {
        self.banners = banners
        self.onAction = onAction
    }

    public var body: some View {
        if !banners.isEmpty {
            VStack(spacing: 8) {
                ForEach(banners) { banner in
                    bannerView(banner)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .confirmationDialog("Discard this meeting?", isPresented: Binding(
                get: { discarding != nil }, set: { if !$0 { discarding = nil } }
            ), presenting: discarding) { id in
                Button("Discard", role: .destructive) { onAction(.discardMeeting(id)) }
            } message: { id in
                let banner = banners.first { $0.actions.contains { $0.action == .discardMeeting(id) } }
                Text("\(banner?.message ?? "") Its audio and transcript will be deleted. This can’t be undone.")
            }
        }
    }

    private func bannerView(_ banner: RecoveryBannerSpec) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(EditorialPaper.accentAmber)
                .frame(height: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(EditorialPaper.bodyEmphasis)
                    Text(banner.message)
                        .font(EditorialPaper.caption)
                }
                .foregroundStyle(EditorialPaper.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                actionRow(banner)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glassContentSurface(cornerRadius: GlassDesign.calloutRadius, tint: EditorialPaper.accentAmber)
        .background(EditorialPaper.ground.opacity(0.88), in: .rect(cornerRadius: GlassDesign.calloutRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(banner.title). \(banner.message)")
    }

    /// The next step gets a button. For permissions, the rest waits in a menu.
    private func actionRow(_ banner: RecoveryBannerSpec) -> some View {
        let shown = banner.kind == .tccReset ? Array(banner.actions.prefix(1)) : banner.actions
        let more = banner.actions.dropFirst(shown.count)
        return HStack(spacing: 8) {
            ForEach(shown) { action in
                PaperButton(action.title, role: action.style == .danger ? .dangerQuiet : .secondary) {
                    if case let .discardMeeting(id) = action.action { discarding = id } else { onAction(action.action) }
                }
            }
            if !more.isEmpty {
                Menu("More") {
                    ForEach(Array(more)) { action in
                        Button(action.title) { onAction(action.action) }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(GlassButtonStyle())
                .fixedSize()
            }
        }
    }
}
