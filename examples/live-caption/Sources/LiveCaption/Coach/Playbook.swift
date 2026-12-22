import Foundation

/// A playbook: which moves the coach card shows and in which order, the move
/// suggested when no rule matches, the note template, and optional extra stems
/// per move. Markdown with front matter; the built-ins are the same format
/// stored as Swift strings, and a user file with the same id replaces one.
///
///     ---
///     id: design-review
///     title: Design review
///     moves: answer, clarify, risk, pushback, propose, wrap
///     default: clarify
///     ---
///     # Goals
///     -
///
///     ## stems: risk
///     - One risk I want to flag is …
///
/// Everything above the first `## stems:` line is the template inserted into a
/// new note.
struct Playbook: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    /// Moves this playbook turns on, in chip order.
    let moves: [MoveID]
    /// Move suggested when no selector rule matches.
    let defaultMove: MoveID
    /// Inserted into a new note: everything above the first `## stems:` line.
    let template: String
    /// Extra stems per move, from `## stems:` blocks.
    let stems: [MoveID: [String]]
}

enum PlaybookParser {
    /// Parses the markdown form. Returns nil when there is no front matter or
    /// no usable `id`/`moves`; the library then falls back to a generic
    /// playbook.
    static func parse(_ markdown: String) -> Playbook? {
        var lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // Drop leading blank lines so a file may start with empty lines.
        while lines.first == "" { lines.removeFirst() }
        guard lines.first == "---" else { return nil }

        guard let close = lines.dropFirst().firstIndex(of: "---") else { return nil }
        var id: String?
        var title: String?
        var moves: [MoveID] = []
        var defaultMove: MoveID?
        for raw in lines[1..<close] {
            guard let colon = raw.firstIndex(of: ":") else { continue }
            let key = raw[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "id":
                id = value.isEmpty ? nil : slug(value)
            case "title":
                title = value.isEmpty ? nil : value
            case "moves":
                moves = value.split(separator: ",").compactMap { MoveID(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
            case "default":
                defaultMove = MoveID(rawValue: value)
            default:
                continue
            }
        }

        guard let id, !moves.isEmpty else { return nil }
        let fallbackMove = defaultMove.flatMap { moves.contains($0) ? $0 : nil } ?? moves[0]

        // Body: template up to the first stems block, then `## stems: <move>`
        // sections of "- " bullets.
        var stems: [MoveID: [String]] = [:]
        var current: MoveID?
        var templateEnd = lines.endIndex
        for (index, line) in lines[(close + 1)...].enumerated() {
            if line.lowercased().hasPrefix("## stems:") {
                let raw = String(line.dropFirst("## stems:".count))
                current = MoveID(rawValue: raw.trimmingCharacters(in: .whitespaces))
                if current != nil, templateEnd == lines.endIndex {
                    // One past the line before this block (offset within the body).
                    templateEnd = lines.index(close + 1, offsetBy: index)
                }
                continue
            }
            if let move = current, line.hasPrefix("-") || line.hasPrefix("*") {
                var stem = line.dropFirst().trimmingCharacters(in: .whitespaces)
                guard !stem.isEmpty else { continue }
                if !stem.contains("…") { stem += " …" }
                stems[move, default: []].append(stem)
            }
        }
        var templateLines = Array(lines[(close + 1)..<templateEnd])
        while templateLines.last == "" { templateLines.removeLast() }

        return Playbook(
            id: id,
            title: title ?? id,
            moves: moves,
            defaultMove: fallbackMove,
            template: templateLines.joined(separator: "\n"),
            stems: stems
        )
    }

    /// Lowercase letters, digits and dashes; other characters become dashes.
    static func slug(_ raw: String) -> String {
        var result = ""
        for character in raw.lowercased() {
            if character.isLetter || character.isNumber {
                result.append(character)
            } else if !result.hasSuffix("-") {
                result.append("-")
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// A playbook that shows every move, for a user file without front matter.
    /// Keeps its file name as the id so the note's `playbook:` line still
    /// resolves.
    static func generic(id: String, template: String = "") -> Playbook {
        Playbook(
            id: slug(id),
            title: id,
            moves: MoveID.allCases,
            defaultMove: .answer,
            template: template,
            stems: [:]
        )
    }
}

/// The six built-in playbooks, in picker order.
enum PlaybookTexts {
    static let standup = """
    ---
    id: standup
    title: Standup
    moves: status, answer, raise, risk, clarify, wrap
    default: status
    ---
    # My status
    -
    # Risks
    -
    # Questions to ask
    -

    ## stems: status
    - Quick update: …
    - I'm blocked on …
    """

    static let designReview = """
    ---
    id: design-review
    title: Design review
    moves: answer, clarify, risk, pushback, propose, wrap
    default: clarify
    ---
    # Goals
    -
    # My status
    -
    # Risks
    -
    # Questions to ask
    -

    ## stems: risk
    - One risk I want to flag is …
    """

    static let oneOnOne = """
    ---
    id: one-on-one
    title: 1:1
    moves: answer, raise, clarify, pushback, propose, wrap
    default: raise
    ---
    # Goals
    -
    # My status
    -
    # Feedback
    -
    # Questions to ask
    -

    ## stems: raise
    - One thing I wanted to bring up: …
    """

    static let incident = """
    ---
    id: incident
    title: Incident
    moves: status, answer, raise, risk, clarify, propose, wrap
    default: status
    ---
    # Goals
    -
    # My status
    -
    # Risks
    -
    # Questions to ask
    -

    ## stems: status
    - Where we are right now: …
    """

    static let planning = """
    ---
    id: planning
    title: Planning
    moves: answer, raise, risk, clarify, propose, pushback, wrap
    default: propose
    ---
    # Goals
    -
    # My status
    -
    # Risks
    -
    # Questions to ask
    -
    """

    static let interview = """
    ---
    id: interview
    title: Interview
    moves: answer, raise, clarify, propose, wrap
    default: clarify
    ---
    # Goals
    -
    # My status
    -
    # Risks
    -
    # Questions to ask
    -

    ## stems: clarify
    - Could you tell me more about …?
    """
}
