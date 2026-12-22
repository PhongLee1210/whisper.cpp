import Foundation

/// One line of talk the coach reads: who said it and what.
struct CoachUtterance: Sendable, Equatable {
    let speaker: String
    let isMe: Bool
    let start: HostSeconds
    let end: HostSeconds
    let text: String
}

/// The kind of reply the others are waiting for. Picks the outline.
enum AnswerShape: String, Sendable, CaseIterable {
    case opinion
    case explain
    case compare
    case decide
    case status
    case clarify

    var title: String {
        switch self {
        case .opinion: "Give your view"
        case .explain: "Explain"
        case .compare: "Compare options"
        case .decide: "Propose a way forward"
        case .status: "Give an update"
        case .clarify: "Check before answering"
        }
    }
}

/// What the Analyst read from the others' talk. Facts about what *they* said; no answer.
struct CoachAnalysis: Sendable, Equatable {
    /// Main question put to the listener, if any.
    var question: String?
    var shape: AnswerShape
    /// 1–5 short key points the others raised.
    var keyPoints: [String]
    /// Options the others put on the table (for compare/decide), each with its cost.
    var options: [String] = []
}

/// One step of the answer outline: what to cover, plus stems to start it with.
struct OutlineStep: Sendable, Equatable {
    let label: String
    /// What to put here, in the user's own words (never the content itself).
    let hint: String
    let stems: [String]
}

enum CoachSource: String, Sendable {
    /// Apple on-device language model.
    case onDevice = "on-device"
    /// Keyword rules only (model unavailable, or still running).
    case rules = "rules"
}

/// One note item as the card shows it: the item plus whether your own
/// speech already covered it (auto-marked).
struct CardNoteItem: Sendable, Equatable, Identifiable {
    let item: NoteItem
    let likelyRaised: Bool

    var id: String { item.id }
}

/// Everything the coach panel shows for one hotkey press.
struct CoachCard: Sendable, Equatable {
    var analysis: CoachAnalysis
    var outline: [OutlineStep]
    /// Ways to say the user's own last idea again, or to restate the question.
    var rephrase: [String]
    var rephraseIsRestate: Bool
    /// Seconds of the others' talk the card was built from.
    var coveredSeconds: Double
    var source: CoachSource

    // v2: the move layer.
    /// The playbook's moves, in chip order.
    var moves: [MoveID] = []
    /// The move this card is built for.
    var move: MoveID = .answer
    /// The selector's suggestion; its chip carries a dot.
    var suggested: MoveID = .answer
    /// The note item the move quotes, when one was chosen.
    var item: NoteItem? = nil
    /// Up to 3 note items for the card strip (open, undone or auto-marked),
    /// risks first; a click toggles raised.
    var openItems: [CardNoteItem] = []
}
