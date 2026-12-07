import Foundation

typealias ParticipantID = String

enum ParticipantIDs {
    static let you: ParticipantID = "you"
}

enum SpeakerPalette {
    static let hex: [UInt32] = [
        0x6FDCBF, 0x7CC0FF, 0xFFB86B, 0xC9A2FF, 0xFF8FB1,
        0xE6D86A, 0x8FE38F, 0xFF9F7A, 0x9FD8FF, 0xD7B98C,
    ]
}

struct Participant: Identifiable, Equatable, Sendable {
    let id: ParticipantID
    var displayName: String
    let initials: String
    let colorIndex: Int
    var isPresent: Bool
}

struct RosterEntry: Sendable, Equatable {
    let id: ParticipantID
    let displayName: String

    static let you = RosterEntry(id: ParticipantIDs.you, displayName: "You")
}

enum ParticipantStackLayout: Equatable {
    case pills([Participant])
    case stack(visible: [Participant], overflow: [Participant])

    static func make(_ present: [Participant], compact: Bool) -> ParticipantStackLayout {
        if !compact, present.count <= 2 {
            return .pills(present)
        }
        if present.count <= 6 {
            return .stack(visible: present, overflow: [])
        }
        return .stack(visible: Array(present.prefix(5)), overflow: Array(present.dropFirst(5)))
    }
}

enum Initials {
    static func make(for displayName: String, taken: Set<String>) -> String {
        let base = base(for: displayName)
        guard taken.contains(base) else { return base }
        var suffix = 2
        while taken.contains("\(base)\(suffix)") {
            suffix += 1
        }
        return "\(base)\(suffix)"
    }

    private static func base(for displayName: String) -> String {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "?" }
        if name.caseInsensitiveCompare("you") == .orderedSame { return "ME" }

        let words = name.split(separator: " ", omittingEmptySubsequences: true)
        if words.count == 1 {
            return String(words[0].prefix(2)).uppercased()
        }
        return words.map { String($0.prefix(1)) }.joined().uppercased()
    }
}
