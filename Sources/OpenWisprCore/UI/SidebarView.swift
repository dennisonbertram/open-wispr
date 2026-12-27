import SwiftUI

/// Left navigation sidebar for the main window (`VIEW-04`): a native source list.
public struct SidebarView: View {
    @ObservedObject private var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        List(selection: Binding<AppModel.SidebarSection?>(
            get: { model.selectedSection },
            set: { if let section = $0 { model.selectedSection = section } }
        )) {
            ForEach(AppModel.SidebarSection.allCases) { section in
                Label(section.title, systemImage: section.symbol)
                    .listItemTint(EditorialPaper.brandTeal)
                    .tag(section)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background {
            // Lets the landscape through at the top and keeps the desktop's colour out below it.
            LinearGradient(colors: [EditorialPaper.ground.opacity(0.3), EditorialPaper.ground.opacity(0.85)], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                // Healthy permissions need no badge; only show it when something is wrong.
                if case .reset = model.tccHealth {
                    TCCHealthBadge(status: model.tccHealth)
                }
                PrivacyPillView(status: model.privacyStatus)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .accessibilityLabel("Sidebar navigation")
    }
}
