import Foundation
import Observation

enum OverlayMode: String, Sendable {
    case log
    case compact
}

/// View state of the caption window that outlives any single view (no SwiftUI @State without Xcode macros).
@MainActor
@Observable
final class OverlayUIState {
    var mode: OverlayMode { didSet { defaults.set(mode.rawValue, forKey: Self.modeKey) } }
    /// Speaker the transcript is filtered to; nil shows everyone.
    var filter: ParticipantID?
    /// Keep the transcript pinned to the newest line. Turned off when the user scrolls up.
    var followLive = true
    var isSearching = false
    var searchQuery = ""

    @ObservationIgnored private let defaults: UserDefaults
    private static let modeKey = "overlay.mode"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: Self.modeKey).flatMap(OverlayMode.init(rawValue:)) ?? .log
    }

    func toggleFilter(_ id: ParticipantID) {
        filter = filter == id ? nil : id
    }

    func reset() {
        filter = nil
        followLive = true
        isSearching = false
        searchQuery = ""
    }
}
