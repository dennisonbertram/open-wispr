import SwiftUI

@main
struct OpenWisprMobileApp: App {
    @State private var microphone = MicrophoneSession()

    var body: some Scene {
        WindowGroup {
            MicrophoneView(microphone: microphone)
                .onOpenURL { url in
                    guard url == SharedSession.microphoneURL, microphone.keyboardAsked else { return }
                    Task { await microphone.start() }
                }
        }
    }
}

struct MicrophoneView: View {
    let microphone: MicrophoneSession
    @State private var practice = ""

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: microphone.isOn ? "waveform" : "waveform.slash")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(microphone.isOn ? "Microphone on" : "Microphone off")
                .font(.largeTitle.bold())
            Text(microphone.isOn ? "Swipe back to your app and tap to dictate." : microphone.info.message ?? "Turn it on to dictate in any app.")
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
            Button(microphone.isOn ? "Turn Off Microphone" : "Turn On Microphone") {
                if microphone.isOn { microphone.end() } else { Task { await microphone.start() } }
            }
            .foregroundStyle(.white)
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .tint(microphone.isOn ? Theme.recording : Theme.button)
            TextField("Practice here", text: $practice, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("practice")
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Theme.page.ignoresSafeArea())
        .foregroundStyle(Theme.text)
    }
}
