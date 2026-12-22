import Foundation

/// One stretch of one voice in `system.m4a`, seconds from meeting start
/// (same zero point as `SegmentLine.t`).
struct VoiceTurn: Codable, Equatable, Sendable {
    var s: Double   // start
    var e: Double   // end
    var v: String   // diarizer voice id, e.g. "S1"
}
