import SwiftUI

/// How transcript rows are drawn.
enum TranscriptRowStyle {
    /// The overlay: a 3 pt speaker-color rule, final text, time as a tooltip.
    /// Final text only — the live turn's interim words stay in the live slot.
    case overlay
    /// The Meetings window: avatar, colored name, time, divider, interim text.
    case document
}

/// Scrolling transcript, one row per turn. Pinned to the newest line while
/// `followLive` is on — by a non-animated bottom anchor, so new lines never
/// make the view jitter. Scrolling up turns following off; the pill then
/// counts the new lines ("N new lines ↓" in the overlay, "Jump to live" in
/// the Meetings window) and brings the view back.
struct TranscriptList: View {
    var transcript: TranscriptStore
    var ui: OverlayUIState
    /// Live meetings auto-follow the newest line and announce new turns; saved meetings don't.
    var isLive = true
    var rowStyle: TranscriptRowStyle = .document

    @AppStorage(CaptionAppearance.fontSizeKey)
    private var fontSize = CaptionAppearance.defaultFontSize
    @Environment(\.transcriptPalette) private var palette

    private static let bottomTolerance: CGFloat = 24
    private static let bottomID = "transcript-bottom"

    var body: some View {
        let all = transcript.rows(filter: ui.filter, query: ui.searchQuery, includeGaps: true)
        // Overlay rows are final text only: a live turn with nothing final
        // yet would draw a bare color rule, so it waits in the live slot.
        let rows = rowStyle == .overlay ? all.filter { $0.isGap || !$0.finalText.isEmpty } : all
        let size = clampedFontSize

        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if row.isGap {
                            GapRow(duration: row.gapDuration ?? 0, time: transcript.elapsedLabel(row.startTime))
                        } else if rowStyle == .overlay {
                            OverlayTurnRow(
                                row: row,
                                participant: transcript.participant(row.speakerId),
                                time: transcript.elapsedLabel(row.startTime),
                                fontSize: size,
                                topGap: overlayTopGap(index: index, in: rows)
                            )
                        } else {
                            TurnRow(row: row, participant: transcript.participant(row.speakerId),
                                    time: transcript.elapsedLabel(row.startTime), fontSize: size,
                                    showsDivider: row.id != rows.last?.id)
                        }
                    }
                    if rows.isEmpty { emptyState }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.automatic)
            .defaultScrollAnchor(isLive ? .bottom : nil, for: .initialOffset)
            .defaultScrollAnchor(isLive ? .bottom : nil, for: .alignment)
            // While following, content growth pins to the bottom without an
            // animation — the animated `scrollTo` on every resize was the
            // jitter source. Not applied once the user has scrolled up.
            .defaultScrollAnchor(isLive && ui.followLive ? .bottom : nil, for: .sizeChanges)
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(offset: geometry.contentOffset.y,
                              contentHeight: geometry.contentSize.height,
                              containerHeight: geometry.containerSize.height)
            } action: { old, new in
                let resized = old.contentHeight != new.contentHeight
                    || old.containerHeight != new.containerHeight
                // Only an upward scroll stops following. New text also leaves the view
                // short of the bottom, and must not.
                if new.offset + new.containerHeight >= new.contentHeight - Self.bottomTolerance {
                    if !ui.followLive { ui.followLive = true }
                } else if !resized && new.offset < old.offset {
                    if ui.followLive { ui.followLive = false }
                }
                guard resized, isLive, ui.followLive else { return }
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
            .onChange(of: transcript.turns.last?.id) { _, newID in
                guard isLive, ui.followLive else { return }
                announceFinalTurn(newID)
            }
            .onChange(of: transcript.commitCount) { _, _ in
                guard isLive, !ui.followLive else { return }
                ui.newLinesSinceUnfollow += 1
            }
            .overlay(alignment: .bottom) {
                if isLive && !ui.followLive {
                    jumpButton {
                        ui.followLive = true
                        ui.newLinesSinceUnfollow = 0
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Caption transcript")
    }

    @ViewBuilder
    private func jumpButton(_ action: @escaping () -> Void) -> some View {
        let title: String = {
            let count = ui.newLinesSinceUnfollow
            guard rowStyle == .overlay, count > 0 else { return "Jump to live" }
            return "\(count) new \(count == 1 ? "line" : "lines")"
        }()
        Button(action: action) {
            Label(title, systemImage: "arrow.down")
                .font(.system(size: 11, weight: .semibold))
        }
        .modifier(JumpChipStyle(palette: palette))
        .accessibilityLabel("Jump to live captions")
        .accessibilityValue(title)
    }

    private var clampedFontSize: CGFloat {
        let range = CaptionAppearance.fontSizeRange
        return CGFloat(min(max(fontSize, range.lowerBound), range.upperBound))
    }

    /// 10 pt above a row whose speaker changed, 2 pt within a run.
    private func overlayTopGap(index: Int, in rows: [TranscriptRow]) -> CGFloat {
        var previous = index - 1
        while previous >= 0, rows[previous].isGap { previous -= 1 }
        guard previous >= 0 else { return 2 }
        return rows[previous].speakerId == rows[index].speakerId ? 2 : 10
    }

    @ViewBuilder
    private var emptyState: some View {
        let message: String? = if let id = ui.filter {
            "\(transcript.participant(id)?.displayName ?? "This speaker") hasn’t spoken yet."
        } else if !ui.searchQuery.isEmpty {
            "No lines match “\(ui.searchQuery)”."
        } else {
            nil
        }
        if let message {
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(palette.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }

    /// VoiceOver reads new final turns only, never interim text.
    private func announceFinalTurn(_ id: UUID?) {
        guard let id, let turn = transcript.turns.first(where: { $0.id == id }) else { return }
        let name = transcript.participant(turn.speakerId)?.displayName ?? "Speaker"
        AccessibilityNotification.Announcement("\(name): \(turn.finalText)").post()
    }
}

private struct ScrollMetrics: Equatable {
    let offset: CGFloat
    let contentHeight: CGFloat
    let containerHeight: CGFloat
}

/// Centered `── gap m:ss ──` divider marking a stretch where capture dropped.
struct GapRow: View {
    let duration: Double
    let time: String

    @Environment(\.transcriptPalette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(palette.hairline).frame(height: 1)
            Text("gap \(Self.durationLabel(duration))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(palette.tertiary)
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Capture gap, \(Int(duration.rounded(.down))) seconds, at \(time)")
    }

    /// m:ss rounded down; h:mm:ss once a gap spans an hour.
    private static func durationLabel(_ duration: Double) -> String {
        let total = Int(duration.rounded(.down))
        let hours = total / 3600
        let minutes = (total / 60) % 60
        let seconds = total % 60
        if hours >= 1 {
            return "\(hours):\(String(format: "%02d", minutes)):\(String(format: "%02d", seconds))"
        }
        return "\(total / 60):\(String(format: "%02d", seconds))"
    }
}

/// Overlay row: the speaker's color rule is the only per-turn mark; the time
/// is the row's tooltip. Final text only, so the transcript changes per segment,
/// never per word.
struct OverlayTurnRow: View {
    let row: TranscriptRow
    let participant: Participant?
    let time: String
    let fontSize: CGFloat
    /// Extra top gap: larger when the speaker changed with the row above.
    var topGap: CGFloat

    @Environment(\.transcriptPalette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(palette.color(participant))
                .frame(width: 3)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            Text(row.finalText)
                .font(.system(size: fontSize))
                .lineSpacing(fontSize * 0.2)
                .foregroundStyle(palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, topGap)
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
        .contentShape(Rectangle())
        // Time as a native tooltip, not per-row hover state: a hover flag
        // per row inside the live-anchored scroll view fed a hover/layout
        // loop that froze the main thread for seconds (ui-e2e stall samples).
        .help(time)
        .id(row.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(participant?.displayName ?? "Speaker"), \(time): \(row.finalText)")
    }
}

/// Badge, colored name, m:ss on the right, then the full text with interim
/// text dimmed.
struct TurnRow: View {
    let row: TranscriptRow
    let participant: Participant?
    let time: String
    let fontSize: CGFloat
    var showsDivider = true

    @Environment(\.transcriptPalette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SpeakerAvatar(participant: participant)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(participant?.displayName ?? "Speaker")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(palette.color(participant))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(time)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(palette.tertiary)
                }
                captionText
                    .font(.system(size: fontSize))
                    .lineSpacing(fontSize * 0.2)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }
        }
        .id(row.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(participant?.displayName ?? "Speaker"), \(time): \(row.finalText) \(row.interimText)")
    }

    /// Interim text follows the final text, dimmed; committing only changes
    /// its opacity, so nothing jumps. No blinking cursor.
    @ViewBuilder
    private var captionText: some View {
        let separator = row.finalText.isEmpty || row.interimText.isEmpty ? "" : " "
        if row.isLive {
            Text("\(row.finalText)\(separator)\(Text(row.interimText).foregroundStyle(palette.text.opacity(0.55)))")
        } else {
            Text(row.finalText)
        }
    }
}

/// "Jump to live": the overlay's chip on the dark surface, a glass pill in a window.
private struct JumpChipStyle: ViewModifier {
    let palette: TranscriptPalette

    func body(content: Content) -> some View {
        switch palette {
        case .overlay:
            // The pill floats over transcript text: the chip's 8% white alone
            // let the lines show through and made the label unreadable.
            content.buttonStyle(ChipButtonStyle(size: 26, wide: true))
                .background(Capsule().fill(Color(white: 0.11).opacity(0.96)))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        case .document:
            content.buttonStyle(GlassPillButtonStyle())
        }
    }
}
