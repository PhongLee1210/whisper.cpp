import Foundation
import Observation

/// View state of the caption window that outlives any single view (no SwiftUI @State without Xcode macros).
///
/// One window, two body toggles: the transcript panel and the coach drawer.
/// Both off is the bar (live slot only); the window is bottom-center anchored
/// and grows upward, so toggling never moves the live slot.
@MainActor
@Observable
final class OverlayUIState {
    /// Show the transcript panel above the live slot.
    var showsTranscript: Bool { didSet { defaults.set(showsTranscript, forKey: Self.transcriptKey) } }
    /// Show the coach drawer beside the transcript, or full width when alone.
    var showsCoach: Bool { didSet { defaults.set(showsCoach, forKey: Self.coachKey) } }
    /// Speaker the transcript is filtered to; nil shows everyone.
    var filter: ParticipantID?
    /// Keep the transcript pinned to the newest line. Turned off when the user scrolls up.
    var followLive = true { didSet { if followLive { newLinesSinceUnfollow = 0 } } }
    /// Final lines (commits) that arrived while the user was scrolled up.
    /// Shown on the "N new lines" pill; reset whenever following resumes,
    /// by the pill or by scrolling back to the bottom.
    var newLinesSinceUnfollow = 0
    var isSearching = false
    var searchQuery = ""

    @ObservationIgnored private let defaults: UserDefaults
    private static let transcriptKey = "overlay.transcript"
    private static let coachKey = "overlay.coach"
    /// Pre-redesign Log/Compact mode; read once for migration, never written.
    private static let legacyModeKey = "overlay.mode"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Migration: `log` kept a transcript on screen, `compact` was the bar.
        // Only honored when the new key has never been set.
        let legacy = defaults.string(forKey: Self.legacyModeKey).map { $0 == "log" }
        if let legacy, defaults.object(forKey: Self.transcriptKey) == nil {
            defaults.set(legacy, forKey: Self.transcriptKey)
        }
        showsTranscript = defaults.object(forKey: Self.transcriptKey) as? Bool ?? legacy ?? true
        showsCoach = defaults.object(forKey: Self.coachKey) as? Bool ?? false
    }

    func toggleFilter(_ id: ParticipantID) {
        filter = filter == id ? nil : id
    }

    func reset() {
        filter = nil
        followLive = true
        newLinesSinceUnfollow = 0
        isSearching = false
        searchQuery = ""
    }
}
