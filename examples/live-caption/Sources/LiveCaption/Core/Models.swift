import Foundation

enum Speaker: String, CaseIterable, Sendable, Identifiable {
    case them
    case me

    var id: String { rawValue }
    var label: String { self == .them ? "Them" : "Me" }
    var sourceName: String { self == .them ? "System audio" : "Microphone" }
}

enum PermissionKind: Equatable, Sendable {
    case screenRecording
    case microphone

    var settingsURL: URL {
        switch self {
        case .screenRecording:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        case .microphone:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        }
    }
}

enum CaptureStatus: Equatable, Sendable {
    case stopped
    case starting
    case running
    case stopping
    case permissionNeeded(PermissionKind)
    case failed(String)
}

enum CaptionEngineError: Error, Equatable, Sendable {
    case permissionDenied(PermissionKind)
    case modelMissing(String)
    case captureFailed(String)
}

enum SourceActivity: Equatable, Sendable {
    case listening
    case speech
    case noAudio
}

enum CaptionEvent: Sendable {
    case activity(Speaker, SourceActivity)
    case partial(Speaker, String, SegmentTime)
    case commit(Speaker, String, SegmentTime)
    case level(Speaker, Float)
    /// Capture dropped and was restarted inside the same meeting; no audio was heard in this span.
    case gap(SegmentTime)
    case failed(CaptionEngineError)
}

protocol CaptionEngine: AnyObject, Sendable {
    func start(sources: Set<Speaker>, onEvent: @escaping @Sendable (CaptionEvent) -> Void) async throws
    func setSource(_ speaker: Speaker, enabled: Bool) async
    func requestCommit(_ speaker: Speaker) async
    func stop() async
}
