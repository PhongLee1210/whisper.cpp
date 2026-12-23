import Foundation
import Observation

struct Turn: Identifiable, Equatable, Sendable {
    let id: UUID
    let speakerId: ParticipantID
    let channel: Speaker
    var startTime: HostSeconds
    var endTime: HostSeconds
    var finalText: String
}

struct LiveSegment: Equatable, Sendable {
    let channel: Speaker
    var speakerId: ParticipantID
    var startTime: HostSeconds
    var text: String
}

struct TranscriptRow: Identifiable, Equatable, Sendable {
    let id: String
    let speakerId: ParticipantID
    let startTime: HostSeconds
    let finalText: String
    let interimText: String
    let isLive: Bool
    /// Non-nil marks a capture-gap row: no audio from `startTime` for this long.
    var gapDuration: Double? = nil

    var isGap: Bool { gapDuration != nil }
}

@MainActor
@Observable
final class TranscriptStore {
    private(set) var participants: [Participant] = []
    private(set) var turns: [Turn] = []
    /// Final lines committed so far, appended or new turn alike: what the
    /// overlay's "N new lines" pill counts (a turn can hold many lines).
    private(set) var commitCount = 0
    private(set) var gaps: [SegmentTime] = []
    private(set) var live: [Speaker: LiveSegment] = [:]
    private(set) var activeSpeakerId: ParticipantID?
    private(set) var levels: [ParticipantID: Float] = [:]
    private(set) var sessionStart: HostSeconds?

    private var takenInitials: Set<String> = []

    func begin(at time: HostSeconds) {
        sessionStart = time
        participants = []
        turns = []
        gaps = []
        live = [:]
        activeSpeakerId = nil
        levels = [:]
        takenInitials = []
        // You are always in the call: first in join order, first color, "ME".
        join(.you)
    }

    /// Replays a saved meeting: joins the recorded roster, then re-commits each
    /// segment so the same merge rules as live capture apply. Gap lines replay
    /// as gaps.
    func load(meta: MeetingMeta, lines: [MeetingLine]) {
        begin(at: 0)
        for snapshot in meta.participants where snapshot.id != ParticipantIDs.you {
            join(RosterEntry(id: snapshot.id, displayName: snapshot.displayName))
        }
        for line in lines {
            switch line {
            case let .segment(segment):
                let speaker = RosterEntry(
                    id: segment.spk,
                    displayName: meta.participants.first { $0.id == segment.spk }?.displayName ?? segment.spk
                )
                applyCommit(
                    Speaker(rawValue: segment.ch) ?? .them,
                    text: segment.text,
                    segment: SegmentTime(start: segment.t, end: segment.t + segment.d),
                    speaker: speaker
                )
            case let .gap(g):
                addGap(SegmentTime(start: g.gap, end: g.gap + g.d))
            }
        }
    }

    /// Records a stretch where capture dropped and restarted inside the same
    /// meeting. Zero-length or negative spans are ignored.
    func addGap(_ span: SegmentTime) {
        guard span.duration > 0 else { return }
        let position = gaps.firstIndex { $0.start > span.start } ?? gaps.count
        gaps.insert(span, at: position)
    }

    func applyPartial(_ channel: Speaker, text: String, segment: SegmentTime, speaker: RosterEntry) {
        join(speaker)
        markPresent(speaker.id)
        let start = live[channel]?.startTime ?? segment.start
        live[channel] = LiveSegment(channel: channel, speakerId: speaker.id, startTime: start, text: text)
        activeSpeakerId = speaker.id
    }

    func applyCommit(_ channel: Speaker, text: String, segment: SegmentTime, speaker: RosterEntry) {
        live[channel] = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        join(speaker)
        markPresent(speaker.id)
        activeSpeakerId = speaker.id
        commitTurn(channel, text: trimmed, segment: segment, speakerId: speaker.id)
    }

    /// Drops unfinished interim text (all channels, or one) and keeps every final turn.
    func clearLive(_ channel: Speaker? = nil) {
        if let channel { live[channel] = nil } else { live = [:] }
        levels = [:]
    }

    func applyLevel(_ level: Float, for speaker: ParticipantID) {
        levels[speaker] = level
    }

    func syncRoster(_ roster: [RosterEntry]) {
        for entry in roster {
            join(entry)
        }
        let present = Set(roster.map(\.id))
        for index in participants.indices where participants[index].id != ParticipantIDs.you {
            participants[index].isPresent = present.contains(participants[index].id)
        }
    }

    var presentParticipants: [Participant] {
        participants.filter(\.isPresent)
    }

    /// Whether the live slot has anything to show: final turns or interim
    /// words. Drives the slot's fixed height (compact while waiting).
    var hasLiveContent: Bool {
        !turns.isEmpty || !live.isEmpty
    }

    func participant(_ id: ParticipantID) -> Participant? {
        participants.first { $0.id == id }
    }

    /// Gap rows only appear in the unfiltered, unsearched list: the UI sees
    /// them only when it asks, and they sort by time among the final turns.
    func rows(filter: ParticipantID?, query: String = "", includeGaps: Bool = false) -> [TranscriptRow] {
        var result = turns.map { turn in
            TranscriptRow(
                id: turn.id.uuidString,
                speakerId: turn.speakerId,
                startTime: turn.startTime,
                finalText: turn.finalText,
                interimText: "",
                isLive: false
            )
        }

        if includeGaps && filter == nil && query.isEmpty {
            for gap in gaps {
                let row = TranscriptRow(
                    id: "gap-\(Int(gap.start * 1000))",
                    speakerId: "",
                    startTime: gap.start,
                    finalText: "",
                    interimText: "",
                    isLive: false,
                    gapDuration: gap.duration
                )
                // A gap sharing a turn's startTime goes before that turn.
                let position = result.firstIndex { $0.startTime >= gap.start } ?? result.count
                result.insert(row, at: position)
            }
        }

        for segment in live.values.sorted(by: { $0.startTime < $1.startTime }) {
            // Live text attaches to the last row only when that row is a turn,
            // never a gap row.
            if let lastIndex = result.indices.last,
               !result[lastIndex].isGap,
               result[lastIndex].speakerId == segment.speakerId {
                let row = result[lastIndex]
                result[lastIndex] = TranscriptRow(
                    id: row.id,
                    speakerId: row.speakerId,
                    startTime: row.startTime,
                    finalText: row.finalText,
                    interimText: segment.text,
                    isLive: true
                )
            } else {
                result.append(
                    TranscriptRow(
                        id: "live-\(segment.channel.rawValue)",
                        speakerId: segment.speakerId,
                        startTime: segment.startTime,
                        finalText: "",
                        interimText: segment.text,
                        isLive: true
                    )
                )
            }
        }

        if let filter {
            result = result.filter { $0.speakerId == filter }
        }
        if !query.isEmpty {
            let needle = query.lowercased()
            result = result.filter {
                $0.finalText.lowercased().contains(needle) || $0.interimText.lowercased().contains(needle)
            }
        }
        return result
    }

    func elapsedLabel(_ time: HostSeconds) -> String {
        guard let start = sessionStart else { return Self.clockLabel(0) }
        return Self.clockLabel(Int(max(0, time - start).rounded(.down)))
    }

    func plainText() -> String {
        var lines: [(start: HostSeconds, text: String)] = turns.map { turn in
            let name = participant(turn.speakerId)?.displayName ?? turn.speakerId
            return (turn.startTime, "[\(elapsedLabel(turn.startTime))] \(name): \(turn.finalText)")
        }
        for gap in gaps {
            let text = "[\(elapsedLabel(gap.start))] — gap \(Self.clockLabel(Int(gap.duration.rounded(.down)))) —"
            let position = lines.firstIndex { $0.start >= gap.start } ?? lines.count
            lines.insert((gap.start, text), at: position)
        }
        return lines.map(\.text).joined(separator: "\n")
    }

    private static func clockLabel(_ seconds: Int) -> String {
        "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

private extension TranscriptStore {
    func commitTurn(_ channel: Speaker, text: String, segment: SegmentTime, speakerId: ParticipantID) {
        commitCount += 1
        // Same speaker as the turn just before this segment: append, no new row.
        if let previous = turns.lastIndex(where: { $0.startTime < segment.start }),
           turns[previous].speakerId == speakerId {
            turns[previous].finalText += " " + text
            turns[previous].endTime = max(turns[previous].endTime, segment.end)
            return
        }

        let turn = Turn(
            id: UUID(),
            speakerId: speakerId,
            channel: channel,
            startTime: segment.start,
            endTime: segment.end,
            finalText: text
        )
        let position = turns.firstIndex(where: { $0.startTime > segment.start }) ?? turns.count
        turns.insert(turn, at: position)
    }

    func join(_ entry: RosterEntry) {
        guard !participants.contains(where: { $0.id == entry.id }) else { return }
        let initials = Initials.make(for: entry.displayName, taken: takenInitials)
        takenInitials.insert(initials)
        participants.append(
            Participant(
                id: entry.id,
                displayName: entry.displayName,
                initials: initials,
                colorIndex: participants.count % SpeakerPalette.hex.count,
                isPresent: true
            )
        )
    }

    func markPresent(_ id: ParticipantID) {
        if let index = participants.firstIndex(where: { $0.id == id }) {
            participants[index].isPresent = true
        }
    }
}
