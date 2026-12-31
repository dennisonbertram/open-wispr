import OpenWisprKit
import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("setupDone") private var setupDone = false
    @State private var showsSetup = false
    @State private var showsMicrophone = false
    @State private var edges = ScreenEdges()
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        Group {
            if model.showsRecording, width != .regular {
                RecordingView(model: model).transition(.opacity)
            } else if showsMicrophone {
                MicrophoneView(model: model) { showsMicrophone = false }
            } else if showsSetup || !setupDone {
                SetupView(model: model) { setupDone = true; showsSetup = false }
            } else {
                screens
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaPadding(.top, edges.top < ScreenEdges.smallestTop ? ScreenEdges.smallestTop : 0)
        .environment(\.screenEdges, edges)
        .onGeometryChange(for: ScreenEdges.self) {
            ScreenEdges(top: $0.safeAreaInsets.top, leading: $0.safeAreaInsets.leading, trailing: $0.safeAreaInsets.trailing)
        } action: { edges = $0 }
        .background(LandscapeBackdrop(stage: model.stage, model: model))
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(appearance == "night" ? .dark : appearance == "light" ? .light : nil)
        .overlay(alignment: .bottom) { NoticeView(model: model) }
        .onChange(of: model.showsRecording && width == .regular) { _, isBeside in if isBeside { model.tab = .meetings } }
        .onChange(of: model.showsRecording && width != .regular && height != .compact, initial: true) { _, isTall in model.stage.isTall = isTall }
        .onOpenURL { url in
            guard url == SharedSession.microphoneURL, model.microphone.keyboardAsked else { return }
            if model.recorder.isActive { return model.showsRecording = true }
            showsMicrophone = true
            Task { await model.turnOnMicrophone() }
        }
        .onChange(of: phase) { _, new in
            // The next visit starts on the normal screens again.
            if new == .background, model.microphone.isOn { showsMicrophone = false }
            if new == .background { model.askForTimeLater() }
            model.isInFront = new == .active
            if new == .active { model.reload(); model.prepareTranscripts() }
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
            if edges.rail == nil, model.tab != .meetings || model.openMeeting == nil || width == .regular {
                HStack(spacing: 0) {
                    TabsBar(model: model)
                    Spacer(minLength: 8)
                    RecordButton(model: model)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            }
        }
        .overlay(alignment: Alignment(horizontal: edges.rail == .leading ? .leading : .trailing, vertical: .bottom)) {
            if edges.rail != nil {
                VStack(spacing: 10) { TabsBar(model: model, isVertical: true); RecordButton(model: model) }
                    .frame(width: edges.railWidth)
                    .padding(.bottom, 14)
                    // The keyboard covers the bar. Moving up would put it under the clock.
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(.keyboard)
                    .offset(x: edges.rail == .leading ? -edges.railWidth : edges.railWidth)
            }
        }
    }
}

/// Floating glass tabs.
struct TabsBar: View {
    @Bindable var model: AppModel
    var isVertical = false
    @Namespace private var namespace

    var body: some View {
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(AppModel.Tab.allCases, id: \.self) { tab in
                let isOn = model.tab == tab
                Button { withAnimation(.spring(duration: 0.4, bounce: 0.2)) { model.tab = tab } } label: {
                    VStack(spacing: 2) {
                        Image(systemName: icon(tab)).font(.system(size: 19)).symbolEffect(.bounce, value: isOn).frame(height: 24)
                        Text(tab.rawValue).font(.system(size: isVertical ? 10 : 11, weight: .semibold))
                    }
                    .frame(width: isVertical ? 60 : 68, height: 52)
                    .foregroundStyle(isOn ? Theme.accent : Theme.text)
                    .background { if isOn { RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.accent.opacity(0.16)).matchedGeometryEffect(id: "tab", in: namespace) } }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(isVertical ? 4 : 6)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: isVertical ? 30 : 32))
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

/// Starts a recording, or shows the one that is running.
struct RecordButton: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isOn = model.recorder.isActive
        Button { Task { await model.record() } } label: {
            Circle().strokeBorder(.white, lineWidth: 3).frame(width: 24, height: 24)
                .overlay { if isOn { Circle().fill(.white).padding(7) } }
                .frame(width: 64, height: 64)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(isOn ? Theme.recording : Theme.button).interactive(), in: .circle)
        .phaseAnimator([1, isOn && !reduceMotion ? 1.06 : 1]) { $0.scaleEffect($1) } animation: { _ in .easeInOut(duration: 1.1) }
        .accessibilityLabel(isOn ? "Show recording" : "Record meeting")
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
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader).rise(0)
                content
            }
            .padding(.top, LandscapeStage.titleSpace)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, width == .regular ? 32 : 20)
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
