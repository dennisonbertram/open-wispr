import SwiftUI

/// The dictation bar above the keys.
struct PanelView: View {
    let model: PanelModel

    var body: some View {
        HStack(spacing: 8) {
            if model.info.state == .listening {
                small("Cancel", "xmark", action: model.cancel)
            } else if model.info.state == .ready, model.canUndo {
                small("Undo last dictation", "arrow.uturn.backward", action: model.undo)
            }
            main
            if model.info.state == .ready { small("Turn off microphone", "mic.slash", action: model.turnOff) }
        }
        .animation(.spring(duration: 0.35, bounce: 0.2), value: model.info.state)
        .frame(height: 48)
        .padding(.horizontal, 6)
        .foregroundStyle(Theme.text)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge) // The bar cannot grow; VoiceOver reads it in full.
    }

    @ViewBuilder private var main: some View {
        if !model.hasAccess {
            message("To dictate, allow Full Access in Settings")
        } else if model.waiting != nil {
            big("Insert Last", "text.insert", action: model.insertWaiting)
        } else {
            switch model.info.state {
            case .off, .failed: big(model.note ?? "Turn On Microphone", "mic", action: model.turnOn)
            case .ready: big(model.note ?? "Tap to Dictate", "waveform", action: model.talk)
            case .working: message("Writing")
            case .meeting: message("A meeting is being recorded")
            case .listening:
                Button(action: model.talk) {
                    HStack(spacing: 14) {
                        Waveform(levels: model.levels.suffix(24), height: 30)
                        Text("Finish").font(.headline)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .glassEffect(.regular.tint(Theme.recording).interactive(), in: .capsule)
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Listening. Finish")
            }
        }
    }

    private func big(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(model.note == nil ? .headline : .subheadline)
                .lineLimit(2).minimumScaleFactor(0.7)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassEffect(.regular.tint(Theme.button).interactive(), in: .capsule)
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func message(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7).padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassEffect(.regular, in: .capsule)
    }

    private func small(_ name: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18)).frame(width: 48, height: 48).glassEffect(.regular.interactive(), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}
