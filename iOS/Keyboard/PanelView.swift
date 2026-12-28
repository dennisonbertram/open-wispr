import SwiftUI

struct PanelView: View {
    let model: PanelModel

    var body: some View {
        VStack(spacing: 10) {
            main
            if let note = model.note {
                Text(note).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(2)
            }
            keys
        }
        .frame(maxWidth: 560)
        .padding(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
        .frame(maxWidth: .infinity)
        .foregroundStyle(Theme.text)
    }

    @ViewBuilder private var main: some View {
        if !model.hasAccess {
            message("Allow Full Access", "Settings > Apps > OpenWispr > Keyboards. It lets this panel reach the app.")
        } else if model.waiting != nil {
            big("Insert Last", "text.insert", action: model.insertWaiting)
        } else {
            switch model.info.state {
            case .off, .failed: big("Turn On Microphone", "mic", action: model.turnOn)
            case .ready: big("Tap to Dictate", "waveform", action: model.talk)
            case .working: message("Writing", nil)
            case .meeting: message("A meeting is being recorded", "You can dictate when it has stopped.")
            case .listening:
                Button(action: model.talk) {
                    VStack(spacing: 14) {
                        Waveform(levels: model.levels)
                        Text("Tap to Finish").font(.headline)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.recording, in: .rect(cornerRadius: 24))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Listening. Tap to finish")
            }
        }
    }

    private func big(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.title)
                Text(title).font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.button, in: .rect(cornerRadius: 24))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func message(_ title: String, _ detail: String?) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.headline)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary, in: .rect(cornerRadius: 24))
    }

    private var keys: some View {
        HStack(spacing: 8) {
            if model.info.state == .listening {
                key("Cancel", wide: true, action: model.cancel) { Text("Cancel") }
            } else {
                if model.needsGlobe {
                    key("Next keyboard", action: model.nextKeyboard) { Image(systemName: "globe") }
                }
                if model.info.state == .ready {
                    key("Turn off microphone", action: model.turnOff) { Image(systemName: "mic.slash") }
                }
                key("Space", wide: true, action: model.space) { Text("space") }
                if model.canUndo {
                    key("Undo last dictation", action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                }
                key("Return", action: model.newLine) { Image(systemName: "return") }
                key("Delete", action: model.delete) { Image(systemName: "delete.left") }
                    .buttonRepeatBehavior(.enabled)
            }
        }
        .frame(height: 46)
    }

    private func key(_ name: String, wide: Bool = false, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
                .frame(maxWidth: wide ? .infinity : 46, maxHeight: .infinity)
                .background(.quaternary, in: .rect(cornerRadius: 14))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// The real microphone level, newest at the right.
struct Waveform: View {
    let levels: [Float]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule().frame(width: 4, height: 4 + 56 * CGFloat(levels[index]))
            }
        }
        .frame(height: 60)
        .accessibilityHidden(true)
    }
}
