import SwiftUI

/// Root of the main desktop window (`min 900 × 640`): a native split view, so the
/// system supplies the floating glass sidebar, toolbar and scroll-edge effects.
public struct MainWindowView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions
    @State private var searchPresented = false

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(EditorialPaper.brandTeal)
        .frame(minWidth: 900, minHeight: 640)
        // Handled here because ⌘K may arrive before the Meetings screen exists.
        .onChange(of: model.searchFocusRequest) { _, _ in
            model.selectedSection = .meetings
            searchPresented = true
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selectedSection {
        case .meetings:
            MeetingsWorkspaceView(model: model, actions: actions, searchPresented: $searchPresented)
        case .history:
            HistoryView(model: model)
        case .dictionary:
            DictionaryView(model: model)
        case .settings:
            SettingsView(model: model, actions: actions)
        }
    }
}
