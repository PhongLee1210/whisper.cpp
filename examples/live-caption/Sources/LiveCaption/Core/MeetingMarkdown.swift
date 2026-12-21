import Foundation

/// Markdown export of one saved meeting: a title, a summary line, then turns
/// and silence gaps in start-time order.
@MainActor
enum MeetingMarkdown {
    /// Markdown for one saved meeting.
    static func render(meta: MeetingMeta, lines: [MeetingLine], timeZone: TimeZone = .current) -> String {
        let store = TranscriptStore()
        store.load(meta: meta, lines: lines)
        let turns = store.turns
        let gaps: [GapLine] = lines.compactMap { line in
            guard case let .gap(gap) = line else { return nil }
            return gap
        }

        var blocks: [String] = ["# \(meta.title)"]
        var summary = "\(dateString(meta.startedAt, timeZone: timeZone)) · \(durationLabel(meta: meta, lines: lines))"
        let names = meta.participants.map(\.displayName)
        if !names.isEmpty {
            summary += " · \(names.joined(separator: ", "))"
        }
        blocks.append(summary)
        if meta.interrupted {
            blocks.append("_Interrupted recording._")
        }

        var turnIndex = 0
        var gapIndex = 0
        while turnIndex < turns.count || gapIndex < gaps.count {
            // A gap at the same time as a turn goes before the turn.
            let gapNext: Bool
            if gapIndex >= gaps.count {
                gapNext = false
            } else if turnIndex >= turns.count {
                gapNext = true
            } else {
                gapNext = gaps[gapIndex].gap <= turns[turnIndex].startTime
            }
            if gapNext {
                blocks.append("_— gap \(clock(gaps[gapIndex].d)) —_")
                gapIndex += 1
            } else {
                let turn = turns[turnIndex]
                let name = store.participant(turn.speakerId)?.displayName ?? turn.speakerId
                blocks.append("**\(name)** (\(clock(turn.startTime))): \(turn.finalText)")
                turnIndex += 1
            }
        }

        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// "m:ss" for offsets under an hour, "h:mm:ss" otherwise. Negative → 0.
    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        if total >= 3600 {
            return "\(total / 3600):\(padded((total % 3600) / 60)):\(padded(total % 60))"
        }
        return "\(total / 60):\(padded(total % 60))"
    }

    private static func padded(_ value: Int) -> String {
        String(format: "%02d", value)
    }

    private static func dateString(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE d MMM yyyy, HH:mm"
        return formatter.string(from: date)
    }

    /// Whole minutes between start and end, falling back to the last recorded
    /// offset when the meeting never closed.
    private static func durationLabel(meta: MeetingMeta, lines: [MeetingLine]) -> String {
        let seconds: TimeInterval
        if let endedAt = meta.endedAt {
            seconds = endedAt.timeIntervalSince(meta.startedAt)
        } else {
            seconds = MeetingStorage.lastOffset(of: lines)
        }
        let minutes = Int(max(0, seconds).rounded(.down) / 60)
        if minutes >= 60 {
            return "\(minutes / 60) h \(minutes % 60) min"
        }
        return "\(minutes) min"
    }
}
