import Foundation

/// Pure relabeller: gives each remote line of a saved meeting the diarizer
/// voice with the most time overlap. `segments.jsonl` is never rewritten;
/// this runs on every load, so it stays side-effect free and cheap
/// (an hour of meeting has under ~2k lines and turns).
///
/// Rules:
/// 1. Only `ch == "them"` lines change; `me` lines keep `spk == "you"`.
/// 2. The voice covering the most of a line `[t, t + d]` takes it, but only
///    when it covers at least `minShare` of `d`; otherwise the line keeps
///    its saved `spk`.
/// 3. Voices are numbered `remote-2`, `remote-3`, … in order of each voice's
///    first *assigned* line, with display names "Speaker 2", "Speaker 3", ….
/// 4. A voice with no assigned line gets no participant.
/// 5. Participants start with You (when the meeting has `me` lines).
enum SpeakerRelabeler {
    /// A voice must cover at least this share of a line's duration to take it.
    static let minShare = 0.30

    static func apply(
        lines: [MeetingLine],
        turns: [VoiceTurn]
    ) -> (lines: [MeetingLine], participants: [ParticipantSnapshot]) {
        guard !turns.isEmpty else {
            return (lines, participants(youPresent: youSpoke(in: lines)))
        }

        // Turns sorted by start. The diarizer emits exclusive segments, so
        // they are disjoint and a line's overlap with one voice is the sum
        // of the clipped intervals.
        let sorted = turns.sorted { $0.s != $1.s ? $0.s < $1.s : $0.e < $1.e }
        var numberByVoice: [String: Int] = [:]
        var nextNumber = 2
        var youPresent = false
        var relabelled: [MeetingLine] = []
        relabelled.reserveCapacity(lines.count)

        for line in lines {
            guard case .segment(var segment) = line else {
                relabelled.append(line)
                continue
            }
            guard segment.ch == Speaker.them.rawValue else {
                youPresent = true
                relabelled.append(line)
                continue
            }
            if let (voice, share) = dominantVoice(of: segment, in: sorted), share >= minShare {
                let number: Int
                if let existing = numberByVoice[voice] {
                    number = existing
                } else {
                    number = nextNumber
                    numberByVoice[voice] = number
                    nextNumber += 1
                }
                segment.spk = "remote-\(number)"
                relabelled.append(.segment(segment))
            } else {
                relabelled.append(line)
            }
        }

        let remotes = numberByVoice
            .sorted { $0.value < $1.value }
            .map { ParticipantSnapshot(id: "remote-\($0.value)", displayName: "Speaker \($0.value)") }
        return (relabelled, participants(youPresent: youPresent) + remotes)
    }

    // MARK: - Overlap matching

    /// The voice covering the most of `[segment.t, segment.t + d]` and its
    /// share of the duration; nil when no turn overlaps the line. Ties go to
    /// the voice whose first turn in sorted order comes first.
    private static func dominantVoice(
        of segment: SegmentLine,
        in turns: [VoiceTurn]
    ) -> (voice: String, share: Double)? {
        let start = segment.t
        let end = segment.t + max(segment.d, 0)
        guard end > start else { return nil }

        var secondsByVoice: [String: Double] = [:]
        var firstIndexByVoice: [String: Int] = [:]
        // Turns are disjoint and sorted, so ends are non-decreasing: start at
        // the first turn that can still reach `start`, stop at the first
        // turn that begins at or after `end`.
        var index = firstTurnEnding(after: start, in: turns)
        while index < turns.count && turns[index].s < end {
            let overlap = min(turns[index].e, end) - max(turns[index].s, start)
            if overlap > 0 {
                let voice = turns[index].v
                secondsByVoice[voice, default: 0] += overlap
                if firstIndexByVoice[voice] == nil { firstIndexByVoice[voice] = index }
            }
            index += 1
        }
        guard !secondsByVoice.isEmpty else { return nil }

        let winner = secondsByVoice
            .map { (voice: $0.key, seconds: $0.value) }
            .sorted {
                if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                return (firstIndexByVoice[$0.voice] ?? 0) < (firstIndexByVoice[$1.voice] ?? 0)
            }
            .first!
        return (voice: winner.voice, share: winner.seconds / (end - start))
    }

    /// Index of the first turn ending after `time`, binary-searched.
    private static func firstTurnEnding(after time: Double, in turns: [VoiceTurn]) -> Int {
        var low = 0
        var high = turns.count
        while low < high {
            let mid = (low + high) / 2
            if turns[mid].e <= time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: - Participants

    private static func youSpoke(in lines: [MeetingLine]) -> Bool {
        lines.contains { line in
            if case .segment(let segment) = line { return segment.ch == Speaker.me.rawValue }
            return false
        }
    }

    private static func participants(youPresent: Bool) -> [ParticipantSnapshot] {
        youPresent ? [ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You")] : []
    }
}
