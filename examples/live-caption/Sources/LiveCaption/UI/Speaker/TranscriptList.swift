import SwiftUI

/// Scrolling transcript, one row per turn. Pinned to the newest line while `followLive` is on;
/// scrolling up turns it off and shows "Jump to live".
struct TranscriptList: View {
    var transcript: TranscriptStore
    var ui: OverlayUIState
    /// Live meetings auto-follow the newest line and announce new turns; saved meetings don't.
    var isLive = true

    @AppStorage(CaptionAppearance.fontSizeKey)
    private var fontSize = CaptionAppearance.defaultFontSize
    @Environment(\.transcriptPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let bottomTolerance: CGFloat = 24
    private static let bottomID = "transcript-bottom"

    var body: some View {
        let rows = transcript.rows(filter: ui.filter, query: ui.searchQuery, includeGaps: true)
        let size = CGFloat(min(max(fontSize, 13), 22))

        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        if row.isGap {
                            GapRow(duration: row.gapDuration ?? 0, time: transcript.elapsedLabel(row.startTime))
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
            // Not `.sizeChanges`: that snaps to the bottom and skips the animation below.
            .defaultScrollAnchor(isLive ? .bottom : nil, for: .initialOffset)
            .defaultScrollAnchor(isLive ? .bottom : nil, for: .alignment)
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
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
            .onChange(of: transcript.turns.last?.id) { _, newID in
                if isLive { announceFinalTurn(newID) }
            }
            .overlay(alignment: .bottom) {
                if isLive && !ui.followLive {
                    Button {
                        ui.followLive = true
                        proxy.scrollTo(Self.bottomID, anchor: .bottom)
                    } label: {
                        Label("Jump to live", systemImage: "arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .modifier(JumpChipStyle(palette: palette))
                    .padding(.bottom, 8)
                    .accessibilityLabel("Jump to live captions")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Caption transcript")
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

/// Badge, colored name, m:ss on the right, then the full text with interim text dimmed.
struct TurnRow: View {
    let row: TranscriptRow
    let participant: Participant?
    let time: String
    let fontSize: CGFloat
    var showsDivider = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    @ViewBuilder
    private var captionText: some View {
        let separator = row.finalText.isEmpty || row.interimText.isEmpty ? "" : " "
        if row.isLive {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let on = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                Text("\(row.finalText)\(separator)\(Text(row.interimText).foregroundStyle(palette.text.opacity(0.55)))\(Text("|").foregroundStyle(palette.text.opacity(on ? 0.8 : 0)))")
            }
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
            content.buttonStyle(ChipButtonStyle(size: 26, wide: true))
        case .document:
            content.buttonStyle(GlassPillButtonStyle())
        }
    }
}
