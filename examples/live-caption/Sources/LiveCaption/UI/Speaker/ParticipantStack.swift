import SwiftUI

/// "Who is in the call": name pills for two people, an overlapping avatar stack for 3–6,
/// five avatars plus a "+N" chip for 7 or more. Followed by "<N> in call".
struct ParticipantStack: View {
    var store: CaptionStore
    /// Compact bar: 20 pt avatars, always a stack, not clickable.
    var compact = false

    var body: some View {
        let transcript = store.transcript
        let present = transcript.presentParticipants
        HStack(spacing: compact ? 8 : 10) {
            switch ParticipantStackLayout.make(present, compact: compact) {
            case let .pills(people):
                HStack(spacing: 6) {
                    ForEach(people) { pill($0) }
                }
            case let .stack(visible, overflow):
                HStack(spacing: compact ? -5 : -6) {
                    ForEach(visible) { avatar($0) }
                    if !overflow.isEmpty { overflowChip(overflow) }
                }
                // Room for the 2 pt rings so the first avatar is not clipped.
                .padding(.horizontal, SpeakerTokens.ring)
            }
            Text("\(present.count) in call")
                .font(.system(size: compact ? 11 : 12))
                .foregroundStyle(SpeakerTokens.secondary)
                .fixedSize()
        }
    }

    private var size: CGFloat { compact ? SpeakerTokens.smallAvatar : SpeakerTokens.avatar }

    @ViewBuilder
    private func avatar(_ person: Participant) -> some View {
        let isActive = store.transcript.activeSpeakerId == person.id
        let isFiltered = store.ui.filter == person.id
        let face = SpeakerAvatar(
            participant: person,
            size: size,
            style: .stack(isFiltered: isFiltered),
            ring: isActive ? SpeakerTokens.color(person) : SpeakerTokens.surface
        )
        if compact {
            face
                .help(person.displayName)
                .accessibilityLabel(person.displayName + (isActive ? ", speaking" : ""))
        } else {
            Button { store.ui.toggleFilter(person.id) } label: { face }
                .buttonStyle(.plain)
                .help(person.displayName)
                .accessibilityLabel(label(person, isActive: isActive))
                .accessibilityAddTraits(isFiltered ? .isSelected : [])
        }
    }

    private func pill(_ person: Participant) -> some View {
        let isActive = store.transcript.activeSpeakerId == person.id
        let isFiltered = store.ui.filter == person.id
        let color = SpeakerTokens.color(person)
        return Button { store.ui.toggleFilter(person.id) } label: {
            HStack(spacing: 6) {
                SpeakerAvatar(
                    participant: person,
                    size: SpeakerTokens.smallAvatar,
                    style: .stack(isFiltered: isFiltered),
                    ring: isActive ? color : nil
                )
                Text(person.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
            .padding(.leading, 3)
            .padding(.trailing, 10)
            .padding(.vertical, 3)
            .background(Capsule().fill(isFiltered ? color.opacity(0.3) : Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(person, isActive: isActive))
        .accessibilityAddTraits(isFiltered ? .isSelected : [])
    }

    private func overflowChip(_ overflow: [Participant]) -> some View {
        let names = overflow.map(\.displayName).joined(separator: ", ")
        return Text("+\(overflow.count)")
            .font(.system(size: compact ? 8 : 10, weight: .bold))
            .foregroundStyle(SpeakerTokens.control)
            .frame(width: size, height: size)
            .background(Circle().fill(Color(hex: 0x2B323B)))
            .background(Circle().fill(SpeakerTokens.surface).padding(-SpeakerTokens.ring))
            .help(names)
            .accessibilityLabel("\(overflow.count) more: \(names)")
    }

    private func label(_ person: Participant, isActive: Bool) -> String {
        person.displayName + (isActive ? ", speaking" : "") + ", filter transcript"
    }
}
