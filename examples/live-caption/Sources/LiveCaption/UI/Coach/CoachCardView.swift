import SwiftUI

/// Reply coach card: what they asked, key points, an answer outline with sentence
/// stems, and ways to say it again. Scaffolding only; the user fills every "…".
struct CoachCardView: View {
    var coach: CoachState
    var hotKeyLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch coach.phase {
            case .hidden:
                EmptyView()
            case .empty:
                Text("Nothing from the others yet. Press \(hotKeyLabel) again once they have spoken.")
                    .font(.system(size: 12))
                    .foregroundStyle(SpeakerTokens.secondary)
            case let .ready(card, refining):
                content(card, refining: refining)
            }
        }
        .padding(16)
        .frame(width: CoachCardView.width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(SpeakerTokens.surface.opacity(0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(SpeakerTokens.stroke, lineWidth: 1)
                )
        )
        .environment(\.colorScheme, .dark)
    }

    static let width: CGFloat = 380

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.bubble")
                .foregroundStyle(SpeakerTokens.live)
            Text("Reply coach")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SpeakerTokens.text)
            if case let .ready(card, refining) = coach.phase {
                Text(refining ? "thinking…" : badge(card))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(SpeakerTokens.tertiary)
            }
            Spacer()
            Button { coach.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(ChipButtonStyle(size: 24))
                .help("Read the transcript again")
                .accessibilityLabel("Refresh")
            Button { coach.hide() } label: { Image(systemName: "xmark") }
                .buttonStyle(ChipButtonStyle(size: 24))
                .help("Close (\(hotKeyLabel))")
                .accessibilityLabel("Close")
        }
    }

    private func badge(_ card: CoachCard) -> String {
        let seconds = Int(card.coveredSeconds)
        let span = seconds >= 60 ? "\(seconds / 60) min \(seconds % 60) s" : "\(seconds) s"
        let source = card.source == .onDevice ? "on-device" : (coach.modelNote.map { "rules · \($0)" } ?? "rules")
        return "last \(span) · \(source)"
    }

    @ViewBuilder
    private func content(_ card: CoachCard, refining: Bool) -> some View {
        if let question = card.analysis.question {
            section("They asked") {
                Text(question)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SpeakerTokens.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if !card.analysis.keyPoints.isEmpty {
            section("Key points") {
                ForEach(card.analysis.keyPoints, id: \.self) { point in
                    bullet("•", point)
                }
            }
        }

        if !card.analysis.options.isEmpty {
            section("Options on the table") {
                ForEach(card.analysis.options, id: \.self) { option in
                    bullet("◦", option)
                }
            }
        }

        section("Shape: \(card.analysis.shape.title)") {
            ForEach(Array(card.outline.enumerated()), id: \.offset) { index, step in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(index + 1). \(step.label)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SpeakerTokens.text)
                        Text(step.hint)
                            .font(.system(size: 11))
                            .foregroundStyle(SpeakerTokens.tertiary)
                    }
                    stems(step.stems)
                }
            }
        }

        if !card.rephrase.isEmpty {
            section(card.rephraseIsRestate ? "Restate the question" : "Say it again") {
                stems(card.rephrase)
            }
        }
        if refining {
            ProgressView().controlSize(.small)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(SpeakerTokens.tertiary)
            content()
        }
    }

    private func bullet(_ mark: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(mark).foregroundStyle(SpeakerTokens.tertiary)
            Text(text)
                .foregroundStyle(SpeakerTokens.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }

    private func stems(_ stems: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(stems, id: \.self) { stem in
                Text(stem)
                    .font(.system(size: 12.5))
                    .foregroundStyle(SpeakerTokens.control)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
