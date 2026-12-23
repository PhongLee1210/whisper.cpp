import SwiftUI

/// Fixed-height live caption slot at the bottom of the overlay. The newest
/// words are bottom-aligned; older words scroll out through a short fade at
/// the top. Interim words are dimmed and there is no cursor. With the
/// transcript panel hidden, the previous final line rides above the live
/// text; with it shown, older lines live in the transcript instead.
struct LiveSlot: View {
    var store: CaptionStore

    @AppStorage(CaptionAppearance.fontSizeKey)
    private var fontSize = CaptionAppearance.defaultFontSize

    var body: some View {
        let showsTranscript = store.ui.showsTranscript
        let hasContent = store.transcript.hasLiveContent
        let height = OverlayGeometry.slotHeight(
            fontSize: fontSize,
            showsTranscript: showsTranscript,
            hasLiveContent: hasContent
        )
        let size = CGFloat(min(max(fontSize, CaptionAppearance.fontSizeRange.lowerBound), CaptionAppearance.fontSizeRange.upperBound))
        let rows = store.transcript.rows(filter: nil)
        let current = rows.last
        let previous = rows.count > 1 ? rows[rows.count - 2] : nil

        VStack(alignment: .leading, spacing: OverlayGeometry.slotSpacing) {
            if !showsTranscript, let previous {
                previousLine(previous)
            }
            liveRow(current, fontSize: size)
        }
        .padding(.horizontal, 16)
        .padding(.top, OverlayGeometry.slotPaddingTop)
        .padding(.bottom, OverlayGeometry.slotPaddingBottom)
        .frame(height: height, alignment: .bottom)
        .clipped()
        .mask(topFade)
        .speakerSurface(cornerRadius: SpeakerTokens.overlayRadius, glassID: "live-slot")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live captions")
    }

    /// Newest words always visible: content taller than the slot is clipped
    /// at the top behind a short fade.
    private var topFade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
            Color.white
        }
        .frame(maxHeight: .infinity)
    }

    private func previousLine(_ row: TranscriptRow) -> some View {
        let color = SpeakerTokens.color(store.transcript.participant(row.speakerId))
        return HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(color)
                .frame(width: 3, height: 16)
                .accessibilityHidden(true)
            Text(row.finalText)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .opacity(0.55)
        .frame(height: OverlayGeometry.previousLineHeight, alignment: .center)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func liveRow(_ row: TranscriptRow?, fontSize: CGFloat) -> some View {
        if let row {
            let color = SpeakerTokens.color(store.transcript.participant(row.speakerId))
            let tail = Self.lastSentences(row.finalText, count: 2)
            let separator = tail.isEmpty || row.interimText.isEmpty ? "" : " "
            // The rule rides in the text's background so it is exactly as
            // tall as the words, not the whole fixed-height slot.
            Text("\(tail)\(separator)\(Text(row.interimText).foregroundStyle(SpeakerTokens.text.opacity(0.55)))")
                .font(.system(size: fontSize, weight: .medium))
                .lineSpacing(fontSize * 0.15)
                .foregroundStyle(SpeakerTokens.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 11)
                .background(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(color)
                        .frame(width: 3)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .bottomLeading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Live caption text")
        } else {
            ListeningIndicator()
        }
    }

    /// The last `count` sentences of a turn's final text: the live slot keeps
    /// the newest two sentences, so long turns do not push them out of view.
    static func lastSentences(_ text: String, count: Int) -> String {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if ".?!".contains(character) {
                sentences.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences.suffix(count).joined(separator: " ")
    }
}

/// Icon-only listening cue: a small waveform breathing through the
/// variable-color symbol effect. No label — the empty slot reads as one
/// quiet line, not another labeled window.
struct ListeningIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let icon = Image(systemName: "waveform")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(SpeakerTokens.tertiary)
        Group {
            if reduceMotion {
                icon
            } else {
                icon.symbolEffect(.variableColor)
            }
        }
        .frame(height: 16, alignment: .center)
        .accessibilityLabel("Listening")
    }
}
