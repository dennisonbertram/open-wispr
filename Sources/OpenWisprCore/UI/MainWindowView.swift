import SwiftUI

/// Root of the main desktop window (`min 900 × 640`). The landscape fills the window; the
/// sidebar floats over it, inset from every edge. `NavigationSplitView` cannot do that: it
/// draws its sidebar flush with the window.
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
        detail
            // The explicit zero minimum matters: otherwise wrapping text (a recovery
            // banner) is measured at its narrowest, reports a height taller than the
            // window, and pushes the whole window's content out of view.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .padding(.leading, SidebarView.contentStart)
            .background { LandscapeBackdrop(state: landscape).ignoresSafeArea() }
            .overlay(alignment: .leading) { SidebarView(model: model).ignoresSafeArea() }
        .toolbar { ToolbarPush() }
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
        case .ask:
            AskView(model: model, actions: actions)
        case .history:
            HistoryView(model: model)
        case .dictionary:
            DictionaryView(model: model)
        case .settings:
            SettingsView(model: model, actions: actions)
        }
    }
}

/// Keeps toolbar buttons at the right. The window has no visible title, so without this they
/// would sit on the sidebar.
private struct ToolbarPush: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(placement: .primaryAction) { Spacer() }
        }
    }
}

/// The controls at the top right of a screen: glass capsules of one height with equal gaps. The toolbar's own glass
/// disappears in a window that is not in front, and its items then stand at uneven distances.
struct WindowTools<Content: View>: ToolbarContent {
    @ViewBuilder var content: Content

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .primaryAction) { row }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { row }
        }
    }

    private var row: some View {
        HStack(spacing: 10) { content }
            .foregroundStyle(EditorialPaper.textPrimary)
            // Otherwise everything is dimmed while another app is in front.
            .environment(\.controlActiveState, .key)
    }
}

/// One capsule in the top row. A filled one is the main action of the screen.
struct ToolCapsule: ViewModifier {
    var fill: Color?
    static let height: CGFloat = 36

    func body(content: Content) -> some View {
        content
            .frame(height: Self.height)
            .background { if let fill { Capsule().fill(fill) } else { GlassCapsuleFill() } }
            .overlay { Capsule().strokeBorder(EditorialPaper.glassRim, lineWidth: 1) }
            .contentShape(Capsule())
    }
}

private struct GlassCapsuleFill: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Capsule().fill(EditorialPaper.bgSurface)
        } else {
            Capsule().fill(.ultraThinMaterial).opacity(0.6)
            Capsule().fill(EditorialPaper.panelFill)
        }
    }
}

/// Icons that belong together, in one capsule.
struct ToolGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { HStack(spacing: 0) { content }.padding(.horizontal, 3).modifier(ToolCapsule()) }
}

/// A round button in a `ToolGroup`.
struct ToolIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .medium))
            .frame(width: 36, height: 30)
            .background { if isHovered, isEnabled { Capsule().fill(.primary.opacity(configuration.isPressed ? 0.2 : 0.12)) } }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovered = $0 }
    }
}

/// A button with words, in its own capsule.
struct ToolButtonStyle: ButtonStyle {
    var fill: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(fill == nil ? EditorialPaper.textPrimary : .white)
            .padding(.horizontal, 14)
            .modifier(ToolCapsule(fill: fill))
            .fixedSize()
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}

/// The search field at the end of the top row. `.searchable` takes a third of the window.
struct SearchField<Accessory: View>: View {
    @Binding var text: String
    let prompt: String
    /// Set to true to move the keyboard here.
    @Binding var isRequested: Bool
    @ViewBuilder var accessory: Accessory
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(EditorialPaper.textSecondary).accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text("Search").foregroundStyle(EditorialPaper.textSecondary))
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onExitCommand { text = ""; isFocused = false }
                .accessibilityAddTraits(.isSearchField)
            if !text.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(EditorialPaper.textSecondary)
            }
            accessory
        }
        .font(.system(size: 13))
        .padding(.horizontal, 13)
        .frame(width: 176)
        .modifier(ToolCapsule())
        .overlay { if isFocused { Capsule().strokeBorder(EditorialPaper.focusRing, lineWidth: GlassDesign.focusRingWidth) } }
        .onTapGesture { isFocused = true }
        .help(prompt)
        .onChange(of: isRequested, initial: true) { _, requested in
            guard requested else { return }
            // The field is not in the window yet when another screen was showing.
            DispatchQueue.main.async { isFocused = true; isRequested = false }
        }
    }
}

extension SearchField where Accessory == EmptyView {
    init(text: Binding<String>, prompt: String) {
        self.init(text: text, prompt: prompt, isRequested: .constant(false)) { EmptyView() }
    }
}
