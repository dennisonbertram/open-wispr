import SwiftUI

/// The strip above the keys: words while typing, the voice while dictating.
struct PanelView: View {
    let model: PanelModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            switch model.state {
            case .listening: listening
            case .working: message("Writing")
            case .meeting: message("A meeting is being recorded")
            default: typing
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.smooth(duration: 0.1), value: model.state)
        .foregroundStyle(Theme.text)
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // The strip cannot grow; VoiceOver reads it in full.
    }

    private var listening: some View {
        HStack(spacing: 6) {
            icon("Cancel", "xmark", action: model.cancel)
            Waveform(levels: model.voice.suffix(32), height: 28)
                .foregroundStyle(Theme.accent).frame(maxWidth: .infinity)
                .opacity(model.isStarting ? 0.4 : 1)
            Text("Finish").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 34)
                .glassEffect(.regular.tint(Theme.recording), in: .capsule)
                .frame(height: 44).contentShape(.rect)
                .onLongPressGesture(minimumDuration: 0, perform: model.talk) // As the finger goes down.
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.talk() }
        }
        .padding(.horizontal, 8)
        .transition(.opacity)
    }

    private var typing: some View {
        HStack(spacing: 0) {
            if model.canUndo {
                icon("Undo last dictation", "arrow.uturn.backward", action: model.undo)
                divider
            }
            if model.waiting != nil {
                Button("Insert Last Dictation", action: model.insertWaiting)
                    .buttonStyle(.plain).font(.headline).foregroundStyle(Theme.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let note = model.note {
                message(note)
            } else {
                ForEach(Array(model.suggestions.enumerated()), id: \.offset) { index, item in
                    if index > 0 { divider.opacity(item.isCorrection || model.suggestions[index - 1].isCorrection ? 0 : 1) }
                    Button { model.choose(item) } label: {
                        Text(item.isTyped ? "“\(item.text)”" : item.text)
                            .font(.system(size: 17)).contentTransition(.identity).lineLimit(1).minimumScaleFactor(0.6).truncationMode(.head)
                            .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 38)
                            .background { if item.isCorrection { Capsule().fill(.white.opacity(scheme == .dark ? 0.14 : 0.4)) } }
                            .frame(maxHeight: .infinity).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                // Keeps the three places where they are.
                ForEach(model.suggestions.count..<max(3, model.suggestions.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
            }
            if model.info.state == .ready { icon("Turn off microphone", "mic.slash", action: model.turnOff) }
        }
        .padding(.horizontal, 6)
    }

    private var divider: some View { Rectangle().fill(Theme.text.opacity(0.15)).frame(width: 1, height: 24) }

    private func message(_ title: String) -> some View {
        Text(title).font(.subheadline).foregroundStyle(Theme.secondary).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func icon(_ name: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 18)).frame(width: 44, height: 44).contentShape(.rect) }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
    }
}
