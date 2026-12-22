import Foundation

/// The `speakers.json` sidecar of one saved meeting: the diarizer's voice
/// turns over `system.m4a`, in seconds from meeting start. Written once,
/// after diarization succeeds; read at load and fed to `SpeakerRelabeler`.
/// `segments.jsonl` is never rewritten, so relabelling can be undone and
/// rerun by deleting this file.
struct MeetingSpeakers: Codable, Equatable, Sendable {
    var schema = 1
    /// Which engine produced the turns, e.g. "fluidaudio-0.18.8-offline".
    var engine: String
    /// When diarization finished.
    var ranAt: Date
    /// Voice turns, sorted by start as the diarizer emitted them.
    var turns: [VoiceTurn]
}
