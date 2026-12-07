import CoreMedia
import Foundation

/// Audio or video time on the host clock, in seconds (`CMClockGetHostTimeClock`).
/// Audio sample buffers and ScreenCaptureKit video frames share this clock, so
/// whisper segments can be matched to speaker-ring observations.
typealias HostSeconds = Double

enum HostClock {
    static func now() -> HostSeconds {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }
}

/// Span of audio a caption covers.
struct SegmentTime: Sendable, Equatable {
    var start: HostSeconds
    var end: HostSeconds

    var duration: Double { max(0, end - start) }
}
