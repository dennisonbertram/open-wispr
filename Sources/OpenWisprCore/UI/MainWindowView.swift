import SwiftUI

/// Root of the main desktop window (`min 900 × 640`): a native split view, so the
/// system supplies the floating glass sidebar, toolbar and scroll-edge effects.
public struct MainWindowView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions
    @State private var searchPresented = false
    @StateObject private var landscape = LandscapeState()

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
                // The explicit zero minimum matters: otherwise wrapping text (a recovery
                // banner) is measured at its narrowest, reports a height taller than the
                // window, and pushes the whole window's content out of view.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .background { LandscapeBackdrop(state: landscape).ignoresSafeArea() }
        }
        .environmentObject(landscape)
        .tint(EditorialPaper.brandTeal)
        .buttonBorderShape(.capsule)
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
