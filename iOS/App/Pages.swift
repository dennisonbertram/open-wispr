import AVFoundation
import OpenWisprKit
import SwiftUI
import UIKit

struct HistoryView: View {
    let model: AppModel

    var body: some View {
        Page(title: "History", stage: model.stage) {
            if model.dictations.isEmpty {
                EmptyNote(title: "No dictations yet", detail: "In any app, hold the globe key, choose OpenWispr and tap Dictate. The text is kept here too.")
            }
            LazyVStack(spacing: 12) {
                ForEach(Array(model.dictations.enumerated()), id: \.element.id) { index, item in
                    row(item).rise(index + 1).transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.4), value: model.dictations)
        }
        .onChange(of: model.dictations, initial: true) { model.stage.show(VoiceMap(dictations: model.dictations)) }
    }

    private func row(_ item: Dictation) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text.isEmpty ? "Could not be transcribed" : item.text).fontWeight(item.text.isEmpty ? .semibold : .regular)
                Text(item.date.formatted(.relative(presentation: .named)) + (item.text.isEmpty ? " · the audio is saved" : ""))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.text.isEmpty {
                if model.retrying.contains(item.id) {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    Button("Try Again") { model.retry(item) }.buttonStyle(GlassButtonStyle()).fixedSize()
                }
            } else {
                IconButton(name: "Copy", icon: "doc.on.doc") {
                    UIPasteboard.general.string = item.text
                    model.show("Copied")
                }
            }
            IconButton(name: "Delete dictation", icon: "trash") { model.delete(item) }
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 14)
        .pane()
    }
}

struct DictionaryView: View {
    let model: AppModel
    @State private var text = ""
    @State private var refusal: String?

    var body: some View {
        Page(title: "Dictionary", stage: model.stage) {
            Text("Names and terms that should always be spelled this way.").foregroundStyle(Theme.secondary)
            HStack(spacing: 8) {
                TextField("Name or term", text: $text).autocorrectionDisabled().onSubmit(add).submitLabel(.done).frame(minHeight: 44).padding(.leading, 16)
                Button("Add", action: add).buttonStyle(GlassButtonStyle(isMain: true))
            }
            .padding(4)
            .glassEffect(.regular, in: .capsule)
            .rise(1)
            if let refusal { Text(refusal).font(.subheadline).foregroundStyle(Theme.recording) }
            if model.terms.count >= AppModel.termLimit - 10 {
                Text("\(model.terms.count) of \(AppModel.termLimit) terms").font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if !model.terms.isEmpty {
                VStack(spacing: 0) {
                    ForEach(model.terms) { term in
                        HStack {
                            Text(term.misspelling.isEmpty ? term.replacement : "\(term.misspelling) → \(term.replacement)")
                                .fontWeight(.medium)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            IconButton(name: "Delete \(term.replacement)", icon: "trash") { model.delete(term) }
                        }
                        .padding(.leading, 20)
                        .padding(.trailing, 8)
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { if term.id != model.terms.last?.id { Hairline().padding(.horizontal, 20) } }
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
                .pane()
                .rise(2)
            }
        }
        .animation(.spring(duration: 0.4), value: model.terms)
        .onAppear { model.stage.show(VoiceMap()) }
    }

    private func add() {
        refusal = model.addTerm(text)
        if refusal == nil { text = "" }
    }
}

struct SettingsView: View {
    let model: AppModel
    let openSetup: () -> Void
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("microphoneMinutes") private var minutes = 15
    @AppStorage("keepAudioDays") private var audioDays = 14
    @State private var audioSize: Int64 = 0
    @State private var asksToDelete = false

    var body: some View {
        Page(title: "Settings", stage: model.stage) {
            group("Dictation", 1) {
                line("Microphone", model.microphone.isOn ? "On" : "Off") {
                    Button(model.microphone.isOn ? "Turn Off" : "Turn On") {
                        if model.microphone.isOn { model.microphone.end() } else { Task { await model.turnOnMicrophone() } }
                    }
                    .buttonStyle(GlassButtonStyle(isMain: !model.microphone.isOn))
                }
                Hairline()
                line("Turn off after", "Since your last dictation") {
                    Picker("Turn off microphone after", selection: $minutes) {
                        ForEach([5, 15, 30, 60], id: \.self) { Text($0 == 60 ? "1 hour" : "\($0) minutes").tag($0) }
                    }
                    .padding(.trailing, -12) // The menu brings its own margin.
                    .onChange(of: minutes, initial: true) { model.microphone.idleLimit = Double(minutes) * 60 }
                }
                Hairline()
                line("Setup", "Speech and keyboard") {
                    Button("Open", action: openSetup).buttonStyle(GlassButtonStyle())
                }
            }
            group("Meetings", 2) {
                line("Audio on this iPhone", audioSize.formatted(.byteCount(style: .file))) {
                    Button("Delete Audio") { asksToDelete = true }.buttonStyle(GlassButtonStyle()).disabled(audioSize == 0)
                }
                Hairline()
                line("Keep audio for", "Transcripts always stay") {
                    Picker("Keep audio for", selection: $audioDays) {
                        ForEach([7, 14, 30, 90, 0], id: \.self) { Text($0 == 0 ? "Always" : "\($0) days").tag($0) }
                    }
                    .padding(.trailing, -12)
                }
            }
            .confirmationDialog("Delete the audio of all meetings that have a transcript?", isPresented: $asksToDelete, titleVisibility: .visible) {
                Button("Delete Audio", role: .destructive) {
                    let before = audioSize
                    model.deleteAudio()
                    audioSize = AppModel.audioSize(model.meetings.map(\.id))
                    model.show("\((before - audioSize).formatted(.byteCount(style: .file))) deleted")
                }
            } message: { Text("Transcripts and summaries stay.") }
            group("Appearance", 3) {
                HStack(spacing: 10) { look("System", "system"); look("Night", "night"); look("First Light", "light") }.padding(.vertical, 14)
            }
            Text("OpenWispr \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.footnote).foregroundStyle(Theme.muted).padding(.horizontal, 20)
        }
        .onAppear { model.stage.show(VoiceMap()) }
        .task {
            let ids = model.meetings.map(\.id)
            audioSize = await Task.detached { AppModel.audioSize(ids) }.value
        }
    }

    private func group(_ title: String, _ order: Int, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).padding(.leading, 20).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content() }.padding(.horizontal, 20).pane()
        }
        .rise(order)
    }

    /// A small picture of each look, chosen by tapping it.
    private func look(_ title: String, _ value: String) -> some View {
        let isOn = appearance == value
        return Button { withAnimation(.smooth(duration: 0.5)) { appearance = value } } label: {
            VStack(spacing: 8) {
                HStack(spacing: 0) {
                    if value != "light" { LookPicture().environment(\.colorScheme, .dark) }
                    if value != "night" { LookPicture().environment(\.colorScheme, .light) }
                }
                .frame(height: 64)
                .clipShape(.rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(isOn ? Theme.accent : Theme.muted.opacity(0.4), lineWidth: isOn ? 2.5 : 1) }
                Text(title).font(.subheadline.weight(isOn ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func line(_ title: String, _ detail: String?, @ViewBuilder control: () -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { words(title, detail); Spacer(minLength: 12); control().fixedSize() }
            VStack(alignment: .leading) { words(title, detail); control() }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 12)
    }

    private func words(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(Theme.secondary) }
        }
    }
}

private struct LookPicture: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle().fill(scheme == .dark ? Color(red: 0.09, green: 0.10, blue: 0.20) : Color(red: 0.90, green: 0.86, blue: 0.99))
            .overlay {
                ForEach(0..<3, id: \.self) { hill in
                    Ellipse().fill(Theme.voice(2 - hill, scheme).opacity(0.75)).frame(width: 90, height: 60)
                        .offset(x: [-24, 26, -6][hill], y: [34, 38, 48][hill])
                }
            }
            .clipped()
    }
}

struct SetupView: View {
    let model: AppModel
    let done: () -> Void
    @State private var permission = AVAudioApplication.shared.recordPermission
    @State private var keyboardSeen = SharedSession.live?.keyboard != nil
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Speak instead of typing").font(.largeTitle.bold()).padding(.top, LandscapeStage.titleSpace - 20).rise(0)
                Text("Everything is processed on this iPhone.").foregroundStyle(Theme.secondary).padding(.top, 6).padding(.bottom, 18).rise(1)

                VStack(spacing: 0) {
                step("Microphone", "To hear you when you ask it to", isDone: permission == .granted) {
                    if permission == .denied {
                        settingsButton("Turn it on in Settings. OpenWispr has no access.")
                    } else if permission == .undetermined {
                        action("Allow") { _ = await AVAudioApplication.requestRecordPermission(); permission = AVAudioApplication.shared.recordPermission }
                    }
                }
                step("Speech recognition", "A \(model.models.size.formatted(.byteCount(style: .file))) download, so your voice is understood on this iPhone", isDone: model.models.state == .ready) {
                    switch model.models.state {
                    case .missing: action("Download") { model.models.download() }
                    case let .downloading(part): DownloadBar(part: part)
                    case let .failed(reason):
                        Text(reason).font(.subheadline).foregroundStyle(Theme.recording)
                        action("Try Again") { model.models.download() }
                    case .ready: EmptyView()
                    }
                }
                step("Keyboard", "To dictate in other apps. Full Access lets the keyboard reach the app.", isDone: keyboardSeen) {
                    if !keyboardSeen {
                        settingsButton("Tap Keyboards, turn on OpenWispr and Allow Full Access. Then open the OpenWispr keyboard once to finish.")
                    }
                }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
                .pane()
                .rise(2)
                if permission == .granted, model.models.state == .ready { practice.rise(3) }
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .fadesAtTop(bottom: 40)
        .safeAreaInset(edge: .bottom) {
            Button(action: finish) { Text(permission == .granted && model.models.state == .ready ? "Done" : "Finish Later").frame(maxWidth: .infinity) }
                .buttonStyle(GlassButtonStyle(isMain: true)).frame(maxWidth: 720).padding(.horizontal, 20).padding(.bottom, 8)
        }
        .moves(model.stage, "Setup")
        .animation(.spring(duration: 0.5), value: model.models.state)
        .animation(.spring(duration: 0.4), value: model.microphone.info.state)
        .sensoryFeedback(.success, trigger: model.models.state == .ready)
        .onAppear { model.stage.show(VoiceMap()) }
        .onChange(of: phase) {
            permission = AVAudioApplication.shared.recordPermission
            keyboardSeen = SharedSession.live?.keyboard != nil
        }
    }

    @ViewBuilder private var practice: some View {
        let microphone = model.microphone
        VStack(alignment: .leading, spacing: 12) {
            Text("Practice").font(.headline)
            Text(microphone.practiceText ?? microphone.info.message ?? "Tap Dictate and say a sentence. The hills rise with your voice.")
                .font(microphone.practiceText == nil ? .body : .title3)
                .foregroundStyle(microphone.practiceText == nil ? Theme.secondary : Theme.text)
                .contentTransition(.opacity)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                .accessibilityIdentifier("practice")
            HStack(spacing: 16) {
                switch microphone.info.state {
                case .listening:
                    Waveform(levels: microphone.levels.suffix(28), height: 44).foregroundStyle(Theme.accent).frame(maxWidth: .infinity)
                    Button("Finish") { microphone.finishPractice() }.buttonStyle(GlassButtonStyle(isMain: true))
                case .working:
                    ProgressView()
                    Text("Writing").frame(minHeight: 44)
                default:
                    Button("Dictate") {
                        Task {
                            await microphone.start()
                            microphone.startPractice()
                            await model.prepareSpeech()
                        }
                    }
                    .buttonStyle(GlassButtonStyle())
                }
            }
        }
        .padding(20)
        .pane()
        .padding(.top, 12)
    }

    private func finish() {
        model.microphone.end()
        done()
    }

    private func step(_ title: String, _ detail: String, isDone: Bool, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(isDone ? Theme.accent : Theme.muted)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityLabel(isDone ? "Done" : "To do")
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if !isDone { Text(detail).font(.subheadline).foregroundStyle(Theme.secondary) }
                }
            }
            .accessibilityElement(children: .combine)
            content().padding(.leading, 36)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { if title != "Keyboard" { Hairline() } }
    }

    private func action(_ title: String, _ run: @escaping () async -> Void) -> some View {
        Button(title) { Task { await run() } }.buttonStyle(GlassButtonStyle())
    }

    private func settingsButton(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.subheadline)
            action("Open Settings") { await UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
        }
    }
}

/// Shown when the keyboard asked for the microphone.
struct MicrophoneView: View {
    let model: AppModel
    let close: () -> Void

    var body: some View {
        let microphone = model.microphone
        VStack(spacing: 18) {
            Color.clear.frame(height: LandscapeStage.titleSpace + 40)
            Text(microphone.info.state == .listening ? "Listening" : microphone.isOn ? "Microphone on" : microphone.info.state == .failed ? "Microphone off" : "Starting").font(.largeTitle.bold())
            Text(microphone.info.message ?? (microphone.info.state == .listening ? "Swipe back to your app and speak. Tap Finish on the keyboard." : "Swipe back to your app and tap to dictate."))
                .foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            if model.models.state != .ready {
                Text("Speech recognition is not set up yet.").foregroundStyle(Theme.recording)
            }
            Spacer()
            Button(microphone.isOn ? "Turn Off Microphone" : "Open OpenWispr") {
                microphone.end()
                close()
            }
            .buttonStyle(GlassButtonStyle())
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.stage.show(VoiceMap()) }
    }
}

/// Fills like water: the front edge moves in a slow wave.
struct DownloadBar: View {
    let part: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                Canvas { canvas, size in
                    var wave = Path()
                    wave.move(to: .zero)
                    for y in stride(from: 0, through: size.height, by: 1) {
                        wave.addLine(to: CGPoint(x: size.width * part + 3 * sin(y / 4 + time * 3), y: y))
                    }
                    wave.addLine(to: CGPoint(x: 0, y: size.height))
                    canvas.fill(wave, with: .linearGradient(Gradient(colors: [Theme.button, Theme.accent]), startPoint: .zero, endPoint: CGPoint(x: size.width * part, y: 0)))
                }
            }
            .frame(height: 20)
            .clipShape(.capsule)
            .glassEffect(.regular, in: .capsule)
            Text(part, format: .percent.precision(.fractionLength(0))).font(.subheadline.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Downloading")
        .accessibilityValue(Text(part, format: .percent.precision(.fractionLength(0))))
    }
}
