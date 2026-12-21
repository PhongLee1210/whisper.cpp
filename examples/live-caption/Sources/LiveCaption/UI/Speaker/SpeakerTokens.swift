import SwiftUI

/// Values from docs/GlassCompact.dc.html.
enum SpeakerTokens {
    static let surface = Color(hex: 0x121820)
    static let text = Color(hex: 0xF2F5F9)
    static let secondary = Color(hex: 0xAFC0D2)
    static let tertiary = Color(hex: 0x8FA2B6)
    static let control = Color(hex: 0xE6EDF5)
    static let live = Color(hex: 0x3DDC97)
    static let hairline = Color.white.opacity(0.06)
    static let divider = Color.white.opacity(0.08)
    static let stroke = Color.white.opacity(0.18)

    static let logWidth: CGFloat = 400
    static let logRadius: CGFloat = 22
    static let compactWidth: CGFloat = 460
    static let compactRadius: CGFloat = 20
    static let avatar: CGFloat = 26
    static let smallAvatar: CGFloat = 20
    static let ring: CGFloat = 2

    /// Background alpha = opacity × 0.72, floored so 11–13 pt secondary text keeps 4.5:1 contrast.
    static func surfaceAlpha(opacity: Double) -> Double {
        max(0.6, opacity * 0.72)
    }

    static func color(_ participant: Participant?) -> Color {
        guard let participant else { return secondary }
        return Color(hex: SpeakerPalette.hex[participant.colorIndex % SpeakerPalette.hex.count])
    }
}

/// Small round header button (`.tb` in the spec).
struct ChipButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var wide = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: wide ? 11 : 12, weight: .semibold))
            .foregroundStyle(SpeakerTokens.control)
            .frame(minWidth: size, minHeight: size)
            .padding(.horizontal, wide ? 10 : 0)
            .background(
                Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.18 : 0.08))
            )
            .contentShape(Capsule())
    }
}

/// Live-dot + text status used by both modes.
struct LiveDot: View {
    var size: CGFloat = 8
    var isLive: Bool

    var body: some View {
        Circle()
            .fill(isLive ? SpeakerTokens.live : SpeakerTokens.tertiary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Colors a transcript is drawn with. The floating overlay keeps its fixed dark
/// surface (`.overlay`); a transcript inside an ordinary window follows the
/// system appearance (`.document`), so the Meetings window reads as one surface
/// in both light and dark mode.
enum TranscriptPalette {
    case overlay
    case document

    var text: Color {
        switch self {
        case .overlay: SpeakerTokens.text
        case .document: Color(nsColor: .labelColor)
        }
    }

    var secondary: Color {
        switch self {
        case .overlay: SpeakerTokens.secondary
        case .document: Color(nsColor: .secondaryLabelColor)
        }
    }

    var tertiary: Color {
        switch self {
        case .overlay: SpeakerTokens.tertiary
        case .document: Color(nsColor: .secondaryLabelColor)
        }
    }

    var hairline: Color {
        switch self {
        case .overlay: SpeakerTokens.hairline
        case .document: Color(nsColor: .separatorColor).opacity(0.6)
        }
    }

    /// Opaque disc behind avatar tints.
    var avatarBase: Color {
        switch self {
        case .overlay: SpeakerTokens.surface
        case .document: Color(nsColor: .textBackgroundColor)
        }
    }

    /// The speaker's color. The overlay palette is tuned for a dark surface; in
    /// light appearance the document palette swaps in darker shades of the same
    /// hues so names keep 4.5:1 contrast on white.
    func color(_ participant: Participant?) -> Color {
        guard let participant else { return secondary }
        switch self {
        case .overlay:
            return SpeakerTokens.color(participant)
        case .document:
            let i = participant.colorIndex % SpeakerPalette.hex.count
            return Color.dynamic(light: Self.lightHex[i % Self.lightHex.count], dark: SpeakerPalette.hex[i])
        }
    }

    /// Light-appearance shades of `SpeakerPalette.hex`, index for index.
    private static let lightHex: [UInt32] = [
        0x0F7A62, 0x1A6FC2, 0xA35400, 0x7A45C8, 0xC0336A,
        0x7A6A00, 0x2E7D32, 0xB2461B, 0x1C6E9E, 0x86602F,
    ]
}

private struct TranscriptPaletteKey: EnvironmentKey {
    static let defaultValue = TranscriptPalette.overlay
}

extension EnvironmentValues {
    var transcriptPalette: TranscriptPalette {
        get { self[TranscriptPaletteKey.self] }
        set { self[TranscriptPaletteKey.self] = newValue }
    }
}
