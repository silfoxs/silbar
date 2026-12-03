import SwiftUI

extension View {
    func lightBackground(cornerRadius: CGFloat = 18) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.primary.opacity(0.05))
        }
    }

    func hoverableLightBackground(cornerRadius: CGFloat = 18) -> some View {
        modifier(HoverableLightBackground(cornerRadius: cornerRadius))
    }

    func lightCapsuleBackground() -> some View {
        background {
            Capsule()
                .fill(.primary.opacity(0.05))
        }
    }
}

struct PanelActionButtonStyle: ButtonStyle {
    var tint: Color = .primary

    func makeBody(configuration: Configuration) -> some View {
        PanelActionButtonBody(configuration: configuration, tint: tint)
    }
}

private struct PanelActionButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let highlighted = isEnabled && isHovered

        configuration.label
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background {
                Capsule()
                    .fill(.primary.opacity(highlighted ? 0.12 : 0))
            }
            .overlay {
                Capsule()
                    .strokeBorder(.primary.opacity(highlighted ? 0.16 : 0), lineWidth: 0.75)
            }
            .contentShape(Capsule())
            .glassEffect(isEnabled ? .regular.interactive() : .regular, in: .capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
            .onHover { isHovered = $0 }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { isHovered = false }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
    }
}

private struct HoverableLightBackground: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.primary.opacity(isHovered ? 0.13 : 0.05))
            }
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}
