import SwiftUI

/// Initials on the speaker color. Color is never shown without the initials.
struct SpeakerAvatar: View {
    enum Style {
        /// Transcript badge: color at 22% behind colored initials.
        case badge
        /// Participant stack: 28% tint, or solid when this speaker is the active filter.
        case stack(isFiltered: Bool)
    }

    let participant: Participant?
    var size: CGFloat = SpeakerTokens.avatar
    var style: Style = .badge
    /// Ring color drawn just outside the circle; nil for none.
    var ring: Color?

    @Environment(\.transcriptPalette) private var palette

    var body: some View {
        let color = palette.color(participant)
        Text(participant?.initials ?? "?")
            .font(.system(size: size >= SpeakerTokens.avatar ? 10 : 8, weight: .bold))
            .tracking(0.2)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(foreground(color))
            .frame(width: size, height: size)
            .background(Circle().fill(fill(color)))
            // Opaque base so overlapping avatars in the stack don't show through each other.
            .background(Circle().fill(palette.avatarBase))
            .overlay(
                Circle()
                    .strokeBorder(ring ?? .clear, lineWidth: SpeakerTokens.ring)
                    .padding(-SpeakerTokens.ring)
            )
    }

    private func fill(_ color: Color) -> Color {
        switch style {
        case .badge: color.opacity(0.22)
        case let .stack(isFiltered): isFiltered ? color : color.opacity(0.28)
        }
    }

    private func foreground(_ color: Color) -> Color {
        if case .stack(true) = style { return palette.avatarBase }
        return color
    }
}
