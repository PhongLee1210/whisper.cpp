import Foundation

@MainActor
protocol SpeakerResolver: AnyObject {
    func resolve(_ channel: Speaker, segment: SegmentTime) -> RosterEntry
    var roster: [RosterEntry] { get }
    var activeRemote: RosterEntry? { get }
}

private extension RosterEntry {
    /// The single live remote: one anonymous label for everyone on the call.
    /// Diarization splits it into Speaker 2/3/… after Stop, in
    /// `SpeakerRelabeler`; live capture stays one voice.
    static let defaultRemote = RosterEntry(id: "others", displayName: "Others")
}

/// Maps channels straight to speakers: the microphone is always You, system
/// audio the single anonymous remote "Others".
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
