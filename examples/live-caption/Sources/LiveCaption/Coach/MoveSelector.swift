import Foundation

/// Picks the suggested move from the live talk and your open note items.
/// Rules only, checked in order:
/// 1. a question was put to you since your last turn → `answer`
/// 2. wrap cues in the last 60 s → `wrap`
/// 3. an open risk or item overlaps the last 90 s of talk → `risk`/`raise`
///    with that item
/// 4. clarify cues → `clarify`
/// 5. otherwise the playbook's default
/// `pushback` is never suggested; it is only picked.
enum MoveSelector {
    struct Suggestion: Equatable, Sendable {
        let move: MoveID
        /// The note item the move is about, when a rule found one.
        let item: NoteItem?
    }

    static let wrapWindow: Double = 60
    static let itemWindow: Double = 90

    static let wrapCues = [
        "so let's", "action item", "action items", "to summarize", "to sum up", "to recap",
        "wrap up", "any last", "last thing", "out of time", "time check", "next steps",
    ]

    static let clarifyCues = [
        "soon", "asap", "eventually", "somehow", "that thing", "whatever", "that stuff",
    ]

    static func suggest(
        context: CoachContext,
        openItems: [NoteItem],
        playbook: Playbook
    ) -> Suggestion {
        // 1. A question was put to you since your last turn: the context is
        // exactly the others' talk since (or around) your last turn.
        let sentences = Analyst.sentences(context.othersText)
        if Analyst.findQuestion(sentences) != nil {
            return clamp(.answer, item: nil, playbook)
        }

        // 2. Wrap cues in the last 60 s.
        if hasCue(wrapCues, in: tail(context, seconds: wrapWindow)) {
            return clamp(.wrap, item: nil, playbook)
        }

        // 3. An open risk or item overlaps the last 90 s of talk.
        if let best = bestItem(in: openItems, talk: tail(context, seconds: itemWindow)) {
            let move: MoveID = best.item.kind == .risk ? .risk : .raise
            return clamp(move, item: best.item, playbook)
        }

        // 4. Clarify cues.
        if hasCue(clarifyCues, in: tail(context, seconds: wrapWindow)) {
            return clamp(.clarify, item: nil, playbook)
        }

        // 5. The playbook's default.
        return clamp(playbook.defaultMove, item: nil, playbook)
    }

    /// The item the card quotes for a move: the suggestion's item when the
    /// move matches, otherwise the best open item of a matching kind (risks
    /// for risk, status for status, goals for propose, any for raise).
    /// `answer`, `clarify`, `pushback` and `wrap` never quote one.
    static func item(for move: MoveID, in openItems: [NoteItem], suggested: Suggestion) -> NoteItem? {
        if suggested.move == move, suggested.item != nil { return suggested.item }
        switch move {
        case .risk:
            return openItems.first { $0.kind == .risk } ?? openItems.first
        case .status:
            return openItems.first { $0.kind == .status } ?? openItems.first
        case .propose:
            return openItems.first { $0.kind == .goal } ?? openItems.first
        case .raise:
            return openItems.first
        case .answer, .clarify, .pushback, .wrap:
            return nil
        }
    }

    /// A suggestion whose move the playbook does not show falls back to its
    /// default, without the item.
    private static func clamp(_ move: MoveID, item: NoteItem?, _ playbook: Playbook) -> Suggestion {
        if playbook.moves.contains(move) { return Suggestion(move: move, item: item) }
        return Suggestion(move: playbook.defaultMove, item: nil)
    }

    /// Cue phrases matched on whole words.
    private static func hasCue(_ cues: [String], in text: String) -> Bool {
        let padded = Analyst.wordPadded(text)
        return cues.contains { padded.contains(" \($0) ") }
    }

    /// The others' talk within the last `seconds`.
    private static func tail(_ context: CoachContext, seconds: Double) -> String {
        guard let last = context.others.last else { return "" }
        let cutoff = last.end - seconds
        return context.others
            .filter { $0.end >= cutoff }
            .map(\.text)
            .joined(separator: " ")
    }

    /// The open item with the most content words shared with `talk`, at least
    /// two; risks win ties through the caller's risks-first ordering.
    private static func bestItem(in items: [NoteItem], talk: String) -> (item: NoteItem, shared: Int)? {
        let talkWords = Set(Guard.contentWords(talk))
        var best: (NoteItem, Int)?
        for item in items {
            let shared = Set(Guard.contentWords(item.text)).intersection(talkWords).count
            guard shared >= Self.minSharedWords else { continue }
            if best == nil || shared > best!.1 {
                best = (item, shared)
            }
        }
        return best
    }

    static let minSharedWords = 2
}
