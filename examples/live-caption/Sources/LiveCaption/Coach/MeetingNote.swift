import Foundation

/// Kind of a note item, taken from the heading it sits under.
enum NoteItemKind: String, Codable, Sendable, CaseIterable, Equatable {
    case goal
    case status
    case risk
    case question
    /// Anything else: "Topics to raise", "Feedback", …
    case other

    /// Label used when a card step quotes the item ("Your risk: …").
    var noteLabel: String {
        switch self {
        case .goal: "goal"
        case .status: "status"
        case .risk: "risk"
        case .question: "question"
        case .other: "item"
        }
    }
}

/// One `- ` bullet under a heading in the meeting note. `id` is stable across
/// whitespace and case edits, so the agenda tracker keeps its marks when the
/// note is reformatted.
struct NoteItem: Sendable, Equatable, Identifiable {
    let id: String
    let text: String
    let kind: NoteItemKind
    /// Heading text the item sits under, without the `#`.
    let section: String
}

/// A parsed meeting note: the playbook line (if any) plus every bullet item.
struct ParsedNote: Sendable, Equatable {
    let playbookID: String?
    let items: [NoteItem]

    var isEmpty: Bool { playbookID == nil && items.isEmpty }
}

extension Array where Element == NoteItem {
    /// Risks first, then questions, then the rest; the note's order is kept
    /// within each group (a stable sort).
    func risksFirst() -> [NoteItem] {
        func rank(_ kind: NoteItemKind) -> Int {
            switch kind {
            case .risk: 0
            case .question: 1
            case .goal, .status, .other: 2
            }
        }
        return sorted { rank($0.kind) < rank($1.kind) }
    }
}

/// Parses a meeting note: the first non-empty line can be `playbook: <id>`;
/// `#` lines are headings, `- ` lines are items. Every other line is ignored.
enum NoteParser {
    /// Hex id of the normalized text: FNV-1a over lowercased tokens, so it is
    /// stable across runs (Swift's `Hasher` is not) and across whitespace
    /// edits, and changes when the words change.
    static func stableID(_ text: String) -> String {
        let normalized = PhraseCatalog.tokenize(text).joined(separator: " ")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    /// Item kind from a heading: a heading naming a kind wins, "other"
    /// otherwise.
    static func kind(forHeading heading: String) -> NoteItemKind {
        let lowered = heading.lowercased()
        if lowered.contains("goal") { return .goal }
        if lowered.contains("status") { return .status }
        if lowered.contains("risk") { return .risk }
        if lowered.contains("question") { return .question }
        return .other
    }

    static func parse(_ markdown: String) -> ParsedNote {
        var playbookID: String?
        var items: [NoteItem] = []
        var heading = ""
        var seenContent = false

        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if !seenContent {
                seenContent = true
                if let id = playbookLine(line) {
                    playbookID = id
                    continue
                }
            }
            if line.hasPrefix("#") {
                let title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { heading = title }
                continue
            }
            if line.hasPrefix("-") || line.hasPrefix("*") {
                let text = line.dropFirst().trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                items.append(
                    NoteItem(id: stableID(text), text: text, kind: kind(forHeading: heading), section: heading)
                )
            }
        }
        return ParsedNote(playbookID: playbookID, items: items)
    }

    /// `playbook: <id>` (case-insensitive), or nil.
    private static func playbookLine(_ line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard key == "playbook" else { return nil }
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}
