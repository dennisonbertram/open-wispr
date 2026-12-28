import OpenWisprKit
import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("setupDone") private var setupDone = false
    @State private var showsSetup = false
    @State private var showsMicrophone = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if showsMicrophone {
                MicrophoneView(model: model) { showsMicrophone = false }
            } else if showsSetup || !setupDone {
                SetupView(model: model) { setupDone = true; showsSetup = false }
            } else {
                screens
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LandscapeBackdrop(stage: model.stage, microphone: model.microphone))
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(appearance == "night" ? .dark : appearance == "light" ? .light : nil)
        .overlay(alignment: .bottom) { NoticeView(model: model) }
        .onOpenURL { url in
            guard url == SharedSession.microphoneURL, model.microphone.keyboardAsked else { return }
            showsMicrophone = true
            Task { await model.turnOnMicrophone() }
        }
        .onChange(of: phase) { _, new in
            // The next visit starts on the normal screens again.
            if new == .background, model.microphone.isOn { showsMicrophone = false }
            if new == .active { model.reload() }
        }
    }

    private var screens: some View {
        Group {
            switch model.tab {
            case .meetings: MeetingsView(model: model)
            case .history: HistoryView(model: model)
            case .dictionary: DictionaryView(model: model)
            case .settings: SettingsView(model: model) { showsSetup = true }
            }
        }
        .transition(.opacity)
        .id(model.tab)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.tab != .meetings || model.openMeeting == nil { TabsBar(model: model) }
        }
    }
}

/// Floating glass tabs.
struct TabsBar: View {
    @Bindable var model: AppModel
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppModel.Tab.allCases, id: \.self) { tab in
                let isOn = model.tab == tab
                Button { withAnimation(.spring(duration: 0.4, bounce: 0.2)) { model.tab = tab } } label: {
                    VStack(spacing: 2) {
                        Image(systemName: icon(tab)).font(.system(size: 19)).symbolEffect(.bounce, value: isOn).frame(height: 24)
                        Text(tab.rawValue).font(.system(size: 11, weight: .semibold))
                    }
                    .frame(width: 68, height: 52)
                    .foregroundStyle(isOn ? Theme.accent : Theme.text)
                    .background { if isOn { Capsule().fill(Theme.accent.opacity(0.16)).matchedGeometryEffect(id: "tab", in: namespace) } }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(6)
        .glassEffect(.regular.interactive(), in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
        .dynamicTypeSize(...DynamicTypeSize.large) // Tabs keep their size, like the system's.
    }

    private func icon(_ tab: AppModel.Tab) -> String {
        switch tab {
        case .meetings: "waveform"
        case .history: "clock.arrow.circlepath"
        case .dictionary: "character.book.closed"
        case .settings: "slider.horizontal.3"
        }
    }
}

struct NoticeView: View {
    let model: AppModel

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 16) {
                Text(notice.text)
                if let undo = notice.undo {
                    Button("Undo") { undo(); model.hideNotice() }.fontWeight(.bold).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 92)
            .padding(.horizontal, 20)
            .transition(.opacity)
        }
    }
}

/// Large title below the hills, then content no wider than is comfortable to read.
struct Page<Content: View>: View {
    let title: String
    let stage: LandscapeStage
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).rise(0)
                content
            }
            .padding(.top, LandscapeStage.titleSpace)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .moves(stage, title)
        .fadesAtTop()
    }
}

struct EmptyNote: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pane()
        .rise(1)
    }
}

struct IconButton: View {
    let name: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .accessibilityLabel(name)
    }
}

extension Int64 {
    var asDate: Date { Date(timeIntervalSince1970: Double(self) / 1000) }
}
