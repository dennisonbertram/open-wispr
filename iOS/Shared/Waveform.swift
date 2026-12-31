import SwiftUI

/// The real microphone level, newest at the right.
struct Waveform: View {
    let levels: [Float]
    var height: CGFloat = 60

    var body: some View {
        HStack(spacing: 3) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule().frame(width: 3, height: 3 + (height - 3) * CGFloat(levels[index]))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
