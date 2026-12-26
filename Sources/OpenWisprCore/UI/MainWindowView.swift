import SwiftUI

/// Root of the main desktop window (`min 900 × 640`).
public struct MainWindowView: View {
    @ObservedObject private var model: AppModel
    private let actions: AppActions

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        ZStack {
            AppWindowGlassBackground()
            HStack(spacing: 0) {
                SidebarView(model: model)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 900, minHeight: 640)
        }
        .frame(minWidth: 900, minHeight: 640)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selectedSection {
        case .meetings:
            MeetingsWorkspaceView(model: model, actions: actions)
        case .dictionary:
            DictionaryView(model: model, actions: actions)
        case .settings:
            SettingsView(model: model, actions: actions)
        }
    }
}
