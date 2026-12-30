import DesignTokens
import SwiftUI

// SF Symbols of the state icons, kept in this file so the guard exemption covers nothing else
// (DESIGN.md, "State icons stay SF Symbols").

extension Image {
    /// The idle glyph, shared by the popover and the notch drop zone.
    static var dropPrompt: Image { Image(systemName: "envelope.arrow.triangle.branch") }
}

/// The popover's state icon. Font and content transition come from the caller's environment.
struct StateIcon: View {
    let state: ConvertModel.State
    let isTargeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch state {
        case .idle:
            Image.dropPrompt
                .foregroundStyle(isTargeted ? DesignTokens.Palette.accent : DesignTokens.Palette.textTertiary)
                .scaleEffect(isTargeted && !reduceMotion ? 1.08 : 1)
        case .saving:
            Image(systemName: "envelope.open")
                .foregroundStyle(DesignTokens.Palette.textPrimary)
        case .converting:
            if let display = state.display {
                Image(systemName: display.symbol)
                    .foregroundStyle(DesignTokens.Palette.textPrimary)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            }
        case .done:
            if let display = state.display {
                if reduceMotion {
                    Image(systemName: display.symbol).foregroundStyle(DesignTokens.Palette.semanticAvailableText)
                } else {
                    Image(systemName: display.symbol)
                        .foregroundStyle(DesignTokens.Palette.semanticAvailableText)
                        .symbolEffect(.bounce, options: .nonRepeating, value: state)
                }
            }
        case .failed:
            if let display = state.display {
                Image(systemName: display.symbol).foregroundStyle(DesignTokens.Palette.semanticDangerText)
            }
        case .cancelled:
            if let display = state.display {
                Image(systemName: display.symbol).foregroundStyle(DesignTokens.Palette.textTertiary)
            }
        }
    }
}
