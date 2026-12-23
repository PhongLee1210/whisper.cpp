import SwiftUI

/// Reply coach card: what they asked, key points, an answer outline with sentence
/// stems, and ways to say it again. Scaffolding only; the user fills every "…".
struct CoachCardView: View {
    var coach: CoachState
    var hotKeyLabel: String
    /// Closes the drawer (same path as the hotkey and header toggle). Nil
    /// falls back to clearing the card only.
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch coach.phase {
            case .hidden, .empty:
                // Drawer open but nothing built yet (fresh launch, or no
                // speech from the others): say so instead of drawing a blank.
                Text("Nothing from the others yet. Press Refresh (↻) once they have spoken.")
                    .font(.system(size: 12))
                    .foregroundStyle(SpeakerTokens.secondary)
            case let .ready(card, refining):
                content(card, refining: refining)
            }
        }
        .padding(16)
        .environment(\.colorScheme, .dark)
    }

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
            Button { if let onClose { onClose() } else { coach.hide() } } label: { Image(systemName: "xmark") }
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
        if !card.moves.isEmpty {
            moveChips(card)
        }

        if !card.openItems.isEmpty {
            noteStrip(card)
        }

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

    /// The playbook's moves as chips: the suggested one carries a dot, the
    /// card's current one is filled. Teams keeps focus: the panel never
    /// activates, the chip click just rebuilds the card.
    /// Chips wrap onto more lines: in the 290 pt drawer a single scrolling
    /// row hid half the moves with no sign they were there.
    private func moveChips(_ card: CoachCard) -> some View {
        ChipFlow(spacing: 6) {
            ForEach(card.moves) { move in
                Button {
                    coach.refresh(move: move)
                } label: {
                    HStack(spacing: 4) {
                        if move == card.suggested {
                            Circle()
                                .fill(SpeakerTokens.live)
                                .frame(width: 4, height: 4)
                                .accessibilityHidden(true)
                        }
                        Text(move.title)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(move == card.move ? SpeakerTokens.text : SpeakerTokens.control)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(
                        Capsule().fill(Color.white.opacity(move == card.move ? 0.22 : 0.08))
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(move == card.suggested ? "Suggested move" : "Switch to the \(move.title) move")
                .accessibilityLabel("\(move.title) move")
                .accessibilityAddTraits(move == card.move ? [.isSelected] : [])
            }
        }
    }

    /// Up to 3 open note items; a click marks one raised, or undoes an
    /// auto "likely raised" mark.
    private func noteStrip(_ card: CoachCard) -> some View {
        section("Your note") {
            ForEach(card.openItems) { entry in
                Button {
                    coach.toggle(item: entry.item.id)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: entry.likelyRaised ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11))
                            .foregroundStyle(entry.likelyRaised ? SpeakerTokens.live : SpeakerTokens.tertiary)
                        Text(entry.item.text)
                            .font(.system(size: 12))
                            .foregroundStyle(SpeakerTokens.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .buttonStyle(.plain)
                .help(entry.likelyRaised
                    ? "You likely raised this — click to undo the mark"
                    : "Click to mark it raised")
                .accessibilityLabel("\(entry.item.text), \(entry.likelyRaised ? "likely raised" : "open")")
            }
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

/// Left-aligned rows that wrap when the next item would not fit.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map { $0.height }.reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if !row.items.isEmpty && needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
