import Foundation

/// One way to take part in the meeting, defined in code. A playbook turns
/// moves on, orders them and can add stems; it never defines a move.
enum MoveID: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    /// Someone asked you a question since your last turn (the v1 reply coach).
    case answer
    /// Standup-style update: done, next, blocked.
    case status
    /// Bring one of your prep items into the talk.
    case raise
    /// Flag one of your prep risks.
    case risk
    /// Check a vague term before answering.
    case clarify
    /// Partial disagree: agree part, concern, alternative. Only ever picked by
    /// the user, never suggested.
    case pushback
    /// Put a proposal on the table.
    case propose
    /// Close the meeting: decisions, owners, follow-ups.
    case wrap

    var id: String { rawValue }

    /// Label on the chip row of the coach card.
    var title: String {
        switch self {
        case .answer: "Answer"
        case .status: "Update"
        case .raise: "Raise item"
        case .risk: "Flag risk"
        case .clarify: "Clarify"
        case .pushback: "Push back"
        case .propose: "Propose"
        case .wrap: "Wrap up"
        }
    }
}

/// One step of a move's outline: what to cover, and which phrase role its
/// stems come from.
struct MoveStep: Sendable, Equatable {
    /// Short label in the outline, e.g. "Done".
    let label: String
    /// What to put in this step, phrased as a prompt; never the content itself.
    let hint: String
    /// Which `PhraseRole` the stems for this step are picked from.
    let role: PhraseRole
    /// When true and a note item was chosen, the step's hint quotes that item
    /// instead of the static hint.
    var quotesItem = false
}

/// The outline of one move. `answer` has no steps of its own: it delegates to
/// the v1 answer shapes (`Planner.outline(_:talk:)`).
struct Move: Sendable, Equatable {
    let id: MoveID
    let steps: [MoveStep]

    /// The outline steps of one move.
    static func of(_ id: MoveID) -> Move {
        Move(id: id, steps: steps(id))
    }

    private static func steps(_ id: MoveID) -> [MoveStep] {
        switch id {
        case .answer:
            []
        case .status:
            [
                MoveStep(label: "Done", hint: "what is finished", role: .open, quotesItem: true),
                MoveStep(label: "Next", hint: "what you do next", role: .organize),
                MoveStep(label: "Blocked", hint: "any blocker or delay", role: .soften),
            ]
        case .raise:
            [
                MoveStep(label: "Hook", hint: "how the current topic connects", role: .organize),
                MoveStep(label: "Item", hint: "the item from your note", role: .open, quotesItem: true),
                MoveStep(label: "Ask", hint: "what you want from them", role: .propose),
            ]
        case .risk:
            [
                MoveStep(label: "Risk", hint: "the risk, in one line", role: .soften, quotesItem: true),
                MoveStep(label: "Impact", hint: "what it hits if it happens", role: .organize),
                MoveStep(label: "Need", hint: "what you need to remove it", role: .propose),
            ]
        case .clarify:
            [
                MoveStep(label: "Restate", hint: "what you heard", role: .restate),
                MoveStep(label: "Ask", hint: "the one part that is unclear", role: .clarify),
                MoveStep(label: "Partial", hint: "what you can say already", role: .soften),
            ]
        case .pushback:
            [
                MoveStep(label: "Agree", hint: "the part you do agree with", role: .organize),
                MoveStep(label: "Concern", hint: "your concern, plainly", role: .soften),
                MoveStep(label: "Alternative", hint: "another way that works", role: .propose),
            ]
        case .propose:
            [
                MoveStep(label: "Proposal", hint: "what you propose, in one line", role: .propose, quotesItem: true),
                MoveStep(label: "Reason", hint: "why it fits here", role: .organize),
                MoveStep(label: "Next", hint: "the next step and its owner", role: .close),
            ]
        case .wrap:
            [
                MoveStep(label: "Decisions", hint: "what was decided", role: .restate),
                MoveStep(label: "Owners", hint: "who takes what", role: .organize),
                MoveStep(label: "Follow-ups", hint: "what you will do", role: .close),
            ]
        }
    }
}
