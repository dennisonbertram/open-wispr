import SwiftUI

/// The glass that content lies on. Its edge catches light at the top left and bottom right.
struct Pane: ViewModifier {
    var radius: CGFloat = Pane.radius
    static let radius: CGFloat = 24
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isDark = scheme == .dark
        content
            .background {
                if reduceTransparency {
                    shape.fill(Theme.selection)
                } else {
                    shape.fill(.ultraThinMaterial).opacity(isDark ? 0.55 : 0.7)
                    shape.fill(.white.opacity(isDark ? 0.05 : 0.34))
                }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Theme.muted, lineWidth: 1.5)
                } else {
                    shape.strokeBorder(LinearGradient(
                        stops: [
                            .init(color: .white.opacity(isDark ? 0.42 : 1), location: 0),
                            .init(color: .white.opacity(isDark ? 0.07 : 0.4), location: 0.35),
                            .init(color: .white.opacity(isDark ? 0.07 : 0.4), location: 0.7),
                            .init(color: .white.opacity(isDark ? 0.28 : 0.9), location: 1),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing
                    ), lineWidth: 1)
                }
            }
            .shadow(color: .black.opacity(isDark ? 0.22 : 0.07), radius: 16, y: 8)
    }
}

/// Content floats up into place, one piece after the other.
private struct Rise: ViewModifier {
    let order: Int
    @State private var isUp = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isUp ? 1 : 0)
            .offset(y: isUp || reduceMotion ? 0 : 28)
            .blur(radius: isUp || reduceMotion ? 0 : 6)
            .onAppear {
                withAnimation(.spring(duration: 0.65, bounce: 0.18).delay(Double(min(order, 7)) * 0.06)) { isUp = true }
            }
    }
}

private struct FadeAtTop: ViewModifier {
    let bottom: CGFloat
    @Environment(\.screenEdges) private var edges

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: max(ScreenEdges.smallestTop, edges.top + 6))
                Color.black
                if bottom > 0 { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: bottom).padding(.bottom, 74) }
            }
            .ignoresSafeArea()
        }
    }
}

/// How much of each side of the screen the system keeps for itself.
struct ScreenEdges: Equatable {
    var top: CGFloat = 62
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    static let smallestTop: CGFloat = 16

    /// A closed iPhone Duo has the clock at one side. The tabs go below it, as system bars do.
    var rail: HorizontalEdge? { abs(trailing - leading) < 40 ? nil : trailing > leading ? .trailing : .leading }
    var railWidth: CGFloat { max(leading, trailing) }
}

extension EnvironmentValues {
    @Entry var screenEdges = ScreenEdges()
}

extension View {
    func pane(radius: CGFloat = Pane.radius) -> some View { modifier(Pane(radius: radius)) }
    func rise(_ order: Int) -> some View { modifier(Rise(order: order)) }

    /// Scrolling content fades out under the clock.
    func fadesAtTop(bottom: CGFloat = 0) -> some View { modifier(FadeAtTop(bottom: bottom)) }

    /// Moves the landscape together with this scroll view.
    func moves(_ stage: LandscapeStage, _ name: String) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in stage.scroll[name] = y }
            .onDisappear { stage.scroll[name] = nil }
    }
}

/// A divider that can be seen on glass.
struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.text.opacity(0.13)).frame(height: 0.5) }
}

struct GlassButtonStyle: ButtonStyle {
    var isMain = false
    var tint = Theme.button
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(isMain ? .white : Theme.accent)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .glassEffect(isMain ? .regular.tint(tint).interactive() : .regular.tint(Theme.accent.opacity(0.16)).interactive(), in: .capsule)
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}
