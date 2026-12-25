import SwiftUI

extension Color {
    /// Secondary text on the nearly opaque backing of the sleep warning and Settings.
    /// Contrast also depends on that backing, not just this foreground opacity.
    static let secondaryText = Color.primary.opacity(0.66)
    /// Secondary text in the dropdown, whose lighter backing lets more glass
    /// through: denser so it still reaches 4.5:1 over any backdrop.
    static let panelSecondaryText = Color.primary.opacity(0.8)
}

extension View {
    /// A control whose visible text is short ("15m", "+5m"): VoiceOver reads the
    /// words, and Voice Control also answers to what is written (UX-15,
    /// WCAG 2.5.3).
    func durationAccessibility(visible: String, spoken: String) -> some View {
        accessibilityLabel(spoken).accessibilityInputLabels([Text(visible), Text(spoken)])
    }

    /// The panel's default action: prominent, and Return presses it.
    @ViewBuilder
    func panelDefaultAction(_ isDefault: Bool) -> some View {
        if isDefault {
            readableProminentAction(glass: true).keyboardShortcut(.defaultAction)
        } else {
            self
        }
    }

    /// `glass` draws it as Liquid Glass on macOS 26+. Secondary buttons stay
    /// bordered: plain glass over the glass panel lost its edge.
    func readableProminentAction(glass: Bool = false) -> some View {
        modifier(ReadableProminentAction(glass: glass))
    }
}

/// Preserve the user's accent hue while giving white button labels enough
/// contrast. Standard blue with white small text falls below 4.5:1.
private struct ReadableProminentAction: ViewModifier {
    let glass: Bool
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        let accent = Color.accentColor.resolve(in: environment)
        let channels = [Double(accent.red), Double(accent.green), Double(accent.blue)]
        let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let luminance = zip(linear, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + $1.0 * $1.1 }
        let scale = min(1, 0.16 / max(luminance, 0.0001))
        let rgb = linear.map { value in
            let scaled = value * scale
            return scaled <= 0.0031308 ? 12.92 * scaled : 1.055 * pow(scaled, 1 / 2.4) - 0.055
        }
        styled(content)
            .tint(Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2]))
    }

    @ViewBuilder
    private func styled(_ content: Content) -> some View {
        if glass, #available(macOS 26.0, *) {
            content.buttonStyle(WhiteLabelGlassButtonStyle())
        } else {
            content.buttonStyle(.borderedProminent).foregroundStyle(.white)
        }
    }
}

/// Prominent glass recolors a label that inherits its color: on macOS 26 white
/// came out cyan, 4.3:1. White set on the label itself stays white.
@available(macOS 26.0, *)
private struct WhiteLabelGlassButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.foregroundStyle(Color.white)
        }
        .buttonStyle(.glassProminent)
    }
}
