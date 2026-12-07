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
}

@MainActor
@Observable
final class TranscriptStore {
    private(set) var participants: [Participant] = []
    private(set) var turns: [Turn] = []
    private(set) var live: [Speaker: LiveSegment] = [:]
    private(set) var activeSpeakerId: ParticipantID?
    private(set) var levels: [ParticipantID: Float] = [:]
    private(set) var sessionStart: HostSeconds?

    private var takenInitials: Set<String> = []

    func begin(at time: HostSeconds) {
        sessionStart = time
        participants = []
        turns = []
        live = [:]
        activeSpeakerId = nil
        levels = [:]
        takenInitials = []
        // You are always in the call: first in join order, first color, "ME".
        join(.you)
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

    func participant(_ id: ParticipantID) -> Participant? {
        participants.first { $0.id == id }
    }

    func rows(filter: ParticipantID?, query: String = "") -> [TranscriptRow] {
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

        for segment in live.values.sorted(by: { $0.startTime < $1.startTime }) {
            if let lastIndex = result.indices.last, result[lastIndex].speakerId == segment.speakerId {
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
        guard let start = sessionStart else { return "0:00" }
        let seconds = Int(max(0, time - start).rounded(.down))
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    func plainText() -> String {
        turns.map { turn in
            let name = participant(turn.speakerId)?.displayName ?? turn.speakerId
            return "[\(elapsedLabel(turn.startTime))] \(name): \(turn.finalText)"
        }.joined(separator: "\n")
    }
}

private extension TranscriptStore {
    func commitTurn(_ channel: Speaker, text: String, segment: SegmentTime, speakerId: ParticipantID) {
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
