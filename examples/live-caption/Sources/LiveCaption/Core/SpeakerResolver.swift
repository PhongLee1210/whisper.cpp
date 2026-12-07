import Foundation

@MainActor
protocol SpeakerResolver: AnyObject {
    func resolve(_ channel: Speaker, segment: SegmentTime) -> RosterEntry
    var roster: [RosterEntry] { get }
    var activeRemote: RosterEntry? { get }
}

private extension RosterEntry {
    static let defaultRemote = RosterEntry(id: "remote-2", displayName: "Speaker 2")
}

/// Maps channels straight to speakers: the microphone is always You, system audio a single remote.
@MainActor
final class ChannelSpeakerResolver: SpeakerResolver {
    private(set) var activeRemote: RosterEntry?

    var roster: [RosterEntry] { activeRemote.map { [$0] } ?? [] }

    func resolve(_ channel: Speaker, segment: SegmentTime) -> RosterEntry {
        switch channel {
        case .me:
            return .you
        case .them:
            let entry = RosterEntry.defaultRemote
            activeRemote = entry
            return entry
        }
    }
}

/// Scriptable resolver for previews and tests: a fixed roster plus an overridable `.them` entry.
@MainActor
final class FakeSpeakerResolver: SpeakerResolver {
    let roster: [RosterEntry]
    var scriptedRemote: RosterEntry?
    private(set) var activeRemote: RosterEntry?

    init(remoteCount: Int) {
        roster = (2..<(remoteCount + 2)).map { index in
            RosterEntry(id: "remote-\(index)", displayName: "Speaker \(index)")
        }
    }

    func resolve(_ channel: Speaker, segment: SegmentTime) -> RosterEntry {
        switch channel {
        case .me:
            return .you
        case .them:
            let entry = scriptedRemote ?? roster.first ?? RosterEntry.defaultRemote
            activeRemote = entry
            return entry
        }
    }
}
