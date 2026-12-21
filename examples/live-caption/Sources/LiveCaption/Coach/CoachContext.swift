import Foundation

/// Listener step: picks the part of the transcript the reply is about and trims it to
/// fit the on-device model (4k-token context shared by instructions, prompt and reply).
struct CoachContext: Sendable, Equatable {
    /// The others' talk the user is about to answer, oldest first.
    let others: [CoachUtterance]
    /// The user's own most recent turn, if recent enough to rephrase.
    let myLast: String?

    static let maxChars = 2400
    static let myLastMaxAge: Double = 180

    var isEmpty: Bool { others.isEmpty }

    var coveredSeconds: Double {
        guard let first = others.first, let last = others.last else { return 0 }
        return max(0, last.end - first.start)
    }

    var othersText: String { others.map(\.text).joined(separator: " ") }

    /// "Name: text" lines for the model prompt.
    var promptText: String {
        others.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
    }

    /// - Others' talk since the user last spoke; if the user spoke last, the others' talk
    ///   just before that turn (the part they were answering).
    /// - Trimmed from the oldest end to `maxChars`.
    static func build(_ utterances: [CoachUtterance], maxChars: Int = maxChars) -> CoachContext {
        let sorted = utterances
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start < $1.start }
        guard !sorted.isEmpty else { return CoachContext(others: [], myLast: nil) }

        let lastMeIndex = sorted.lastIndex(where: \.isMe)
        var block: ArraySlice<CoachUtterance>
        if let lastMeIndex {
            block = sorted[(lastMeIndex + 1)...]
            if block.isEmpty {
                // User spoke last: take the others' run right before that.
                let before = sorted[..<lastMeIndex]
                let runStart = (before.lastIndex(where: \.isMe)).map { $0 + 1 } ?? before.startIndex
                block = before[runStart...]
            }
        } else {
            block = sorted[...]
        }

        let latestEnd = sorted.map(\.end).max() ?? 0
        let myLast = lastMeIndex.flatMap { index -> String? in
            let me = sorted[index]
            return latestEnd - me.end <= myLastMaxAge ? me.text : nil
        }

        return CoachContext(others: trim(Array(block.filter { !$0.isMe }), maxChars: maxChars), myLast: myLast)
    }

    /// Keeps the newest utterances that fit; cuts the oldest kept one at a sentence start.
    static func trim(_ utterances: [CoachUtterance], maxChars: Int) -> [CoachUtterance] {
        var kept: [CoachUtterance] = []
        var used = 0
        for utterance in utterances.reversed() {
            let cost = utterance.speaker.count + 2 + utterance.text.count + 1
            if used + cost <= maxChars {
                kept.append(utterance)
                used += cost
                continue
            }
            let room = maxChars - used - utterance.speaker.count - 3
            if room > 80 {
                kept.append(
                    CoachUtterance(
                        speaker: utterance.speaker,
                        isMe: utterance.isMe,
                        start: utterance.start,
                        end: utterance.end,
                        text: tail(of: utterance.text, maxChars: room)
                    )
                )
            }
            break
        }
        return kept.reversed()
    }

    /// Last `maxChars` of `text`, starting at a sentence start when one is in range.
    static func tail(of text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let cut = String(text.suffix(maxChars))
        if let boundary = cut.firstIndex(where: { ".?!".contains($0) }) {
            let rest = cut[cut.index(after: boundary)...].trimmingCharacters(in: .whitespaces)
            if rest.count >= maxChars / 2 { return rest }
        }
        return "…" + cut.trimmingCharacters(in: .whitespaces)
    }
}
