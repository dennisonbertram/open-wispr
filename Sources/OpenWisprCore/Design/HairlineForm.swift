import SwiftUI

extension View {
    /// Settings rows on glass cards, separated by hairlines. macOS 14 keeps the system's grouped form.
    @ViewBuilder
    func hairlineForm() -> some View {
        if #available(macOS 15.0, *) {
            formStyle(HairlineFormStyle())
        } else {
            formStyle(.grouped).scrollContentBackground(.hidden)
        }
    }
}

@available(macOS 15.0, *)
private struct HairlineFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections: configuration.content) { section in
                    if !section.header.isEmpty {
                        section.header
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(EditorialPaper.brandTeal)
                            .padding(.leading, 20)
                            .padding(.top, 28)
                            .padding(.bottom, 8)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !section.content.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(section.content) { row in
                                row
                                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .overlay(alignment: .bottom) { if row.id != section.content.last?.id { Hairline() } }
                            }
                        }
                        .padding(.horizontal, 20)
                        .pane()
                        .padding(.top, section.header.isEmpty ? 12 : 0)
                        .rise(1)
                    }
                    if !section.footer.isEmpty { section.footer.padding(.vertical, 10).padding(.leading, section.content.isEmpty ? 0 : 20) }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding([.horizontal, .bottom], GlassDesign.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 14))
        .labeledContentStyle(SettingsRowStyle())
        .toggleStyle(SettingsToggleStyle())
        .buttonStyle(GlassButtonStyle())
        .fadesUnderToolbar()
    }
}

/// Title with an optional explanation on the left, the control on the right.
private struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 20) {
            SettingsRowLabel { configuration.label }
            ViewThatFits(in: .horizontal) {
                configuration.content.fixedSize()
                configuration.content
            }
            .foregroundStyle(EditorialPaper.textSecondary)
        }
        .padding(.vertical, 8)
    }
}

private struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 20) {
            SettingsRowLabel { configuration.label }
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.vertical, 8)
    }
}

/// The first text is the title; the ones after it explain it.
private struct SettingsRowLabel<Label: View>: View {
    @ViewBuilder let label: Label

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if #available(macOS 15.0, *) {
                Group(subviews: label) { texts in
                    texts.first?.foregroundStyle(EditorialPaper.textPrimary)
                    ForEach(texts.dropFirst()) {
                        $0.font(.system(size: 12)).foregroundStyle(EditorialPaper.textSecondary)
                    }
                }
            } else {
                label
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
