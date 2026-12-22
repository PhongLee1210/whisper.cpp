import SwiftUI

/// Bottom caption bar: who is in the call, the previous turn on one line, then the
/// current speaker's last sentences plus interim text.
struct SpeakerCompactView: View {
    var store: CaptionStore
    var onDragRect: ((CGRect) -> Void)?

    @AppStorage(CaptionAppearance.fontSizeKey)
    private var fontSize = CaptionAppearance.defaultFontSize

    var body: some View {
        let transcript = store.transcript
        let rows = transcript.rows(filter: nil)
        let current = rows.last
        let previous = rows.count > 1 ? rows[rows.count - 2] : nil

        VStack(alignment: .leading, spacing: 6) {
            topRow
            if let previous { previousLine(previous) }
            if let current {
                currentTurn(current)
            } else {
                Text(store.isRunning ? "Listening…" : "Captions stopped")
                    .font(.system(size: 13))
                    .foregroundStyle(SpeakerTokens.secondary)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(width: SpeakerTokens.compactWidth, alignment: .leading)
        .foregroundStyle(.white)
        .speakerSurface(cornerRadius: SpeakerTokens.compactRadius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live captions")
    }

    private var topRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                SessionStatus(store: store, compact: true)
                ParticipantStack(store: store, compact: true)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                onDragRect?(store.overlayLocked ? .zero : rect)
            }
            CaptureControls(store: store, size: 24)
            Button { store.ui.mode = .log } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(ChipButtonStyle(size: 24))
                .help("Full transcript")
                .accessibilityLabel("Open full transcript")
            Button { store.overlayVisible = false } label: { Image(systemName: "xmark") }
                .buttonStyle(ChipButtonStyle(size: 24))
                .help("Hide")
                .accessibilityLabel("Hide caption bar")
        }
    }

    private func previousLine(_ row: TranscriptRow) -> some View {
        let person = store.transcript.participant(row.speakerId)
        return HStack(spacing: 8) {
            Text(person?.displayName ?? "Speaker")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(SpeakerTokens.color(person))
                .fixedSize()
            Text(row.finalText + (row.interimText.isEmpty ? "" : " " + row.interimText))
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .opacity(0.6)
        .accessibilityElement(children: .combine)
    }

    private func currentTurn(_ row: TranscriptRow) -> some View {
        let person = store.transcript.participant(row.speakerId)
        let size = CGFloat(min(max(fontSize, 13), 22))
        let tail = Self.lastSentences(row.finalText, count: 2)
        let separator = tail.isEmpty || row.interimText.isEmpty ? "" : " "
        return HStack(alignment: .top, spacing: 8) {
            SpeakerAvatar(participant: person)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(person?.displayName ?? "Speaker")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(SpeakerTokens.color(person))
                Text("\(tail)\(separator)\(Text(row.interimText).foregroundStyle(SpeakerTokens.text.opacity(0.55)))")
                    .font(.system(size: size, weight: .medium))
                    .lineSpacing(size * 0.15)
                    .foregroundStyle(SpeakerTokens.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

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
