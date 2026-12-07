import CoreGraphics
import Foundation
import Observation

@MainActor
@Observable
final class CaptionStore {

    var themEnabled: Bool { didSet { persist(themEnabled, Keys.them); sourceChanged(.them, themEnabled) } }
    var meEnabled: Bool { didSet { persist(meEnabled, Keys.me); sourceChanged(.me, meEnabled) } }
    var overlayVisible: Bool { didSet { persist(overlayVisible, Keys.overlayVisible) } }
    var overlayLocked: Bool { didSet { persist(overlayLocked, Keys.overlayLocked) } }
    var overlayOrigin: CGPoint? {
        didSet {
            if let p = overlayOrigin {
                defaults.set(NSStringFromPoint(p), forKey: Keys.overlayOrigin)
            } else {
                defaults.removeObject(forKey: Keys.overlayOrigin)
            }
        }
    }

    private(set) var status: CaptureStatus = .stopped

    /// Speaker-attributed transcript for the caption window. Kept after Stop, cleared on the next Start.
    let transcript = TranscriptStore()
    let ui: OverlayUIState
    @ObservationIgnored private(set) var resolver: SpeakerResolver

    var isBusy: Bool { status == .starting || status == .stopping }
    var isRunning: Bool { status == .running }
    var enabledSources: Set<Speaker> {
        var s = Set<Speaker>()
        if themEnabled { s.insert(.them) }
        if meEnabled { s.insert(.me) }
        return s
    }
    var canStart: Bool { !enabledSources.isEmpty && !isBusy }

    func isEnabled(_ speaker: Speaker) -> Bool { speaker == .them ? themEnabled : meEnabled }
    func setEnabled(_ speaker: Speaker, _ on: Bool) {
        if speaker == .them { themEnabled = on } else { meEnabled = on }
    }

    private let engine: CaptionEngine
    private let defaults: UserDefaults

    init(
        engine: CaptionEngine,
        resolver: SpeakerResolver = ChannelSpeakerResolver(),
        defaults: UserDefaults = .standard
    ) {
        self.engine = engine
        self.resolver = resolver
        self.defaults = defaults
        self.ui = OverlayUIState(defaults: defaults)
        defaults.register(defaults: [
            Keys.them: true, Keys.me: true, Keys.overlayVisible: true, Keys.overlayLocked: true,
        ])
        themEnabled = defaults.bool(forKey: Keys.them)
        meEnabled = defaults.bool(forKey: Keys.me)
        overlayVisible = defaults.bool(forKey: Keys.overlayVisible)
        overlayLocked = defaults.bool(forKey: Keys.overlayLocked)
        overlayOrigin = defaults.string(forKey: Keys.overlayOrigin).map { NSPointFromString($0) }
    }

    func toggleCapture() {
        switch status {
        case .running: Task { await stop() }
        case .stopped, .failed, .permissionNeeded: Task { await start() }
        case .starting, .stopping: break
        }
    }

    func start() async {
        guard canStart else { return }
        status = .starting
        transcript.begin(at: HostClock.now())
        ui.reset()
        do {
            try await engine.start(sources: enabledSources) { [weak self] event in
                Task { @MainActor in self?.handle(event) }
            }
            status = .running
        } catch let error as CaptionEngineError {
            await engine.stop()
            apply(error)
        } catch {
            await engine.stop()
            status = .failed(error.localizedDescription)
        }
    }

    func stop() async {
        guard status == .running else { return }
        status = .stopping
        await engine.stop()
        transcript.clearLive()
        status = .stopped
    }

    func shutdown() async {
        if status == .running || status == .starting { await engine.stop() }
        status = .stopped
    }

    private func handle(_ event: CaptionEvent) {
        guard status == .running else { return }
        switch event {
        case let .partial(speaker, text, segment):
            let who = resolver.resolve(speaker, segment: segment)
            transcript.applyPartial(speaker, text: text, segment: segment, speaker: who)
            transcript.syncRoster(resolver.roster)
        case let .commit(speaker, text, segment):
            let who = resolver.resolve(speaker, segment: segment)
            transcript.applyCommit(speaker, text: text, segment: segment, speaker: who)
            transcript.syncRoster(resolver.roster)
        case .activity:
            break
        case let .level(speaker, level):
            let id = speaker == .me ? ParticipantIDs.you : resolver.activeRemote?.id
            if let id { transcript.applyLevel(level, for: id) }
        case let .failed(error):
            transcript.clearLive()
            apply(error)
        }
    }

    private func apply(_ error: CaptionEngineError) {
        switch error {
        case let .permissionDenied(kind): status = .permissionNeeded(kind)
        case let .modelMissing(path): status = .failed("Speech model not found at \(path).")
        case let .captureFailed(message): status = .failed(message)
        }
    }

    private func sourceChanged(_ speaker: Speaker, _ enabled: Bool) {
        transcript.clearLive(speaker)
        guard status == .running else { return }
        if enabledSources.isEmpty {
            Task { await stop() }
        } else {
            Task { await engine.setSource(speaker, enabled: enabled) }
        }
    }

    private func persist(_ value: Bool, _ key: String) { defaults.set(value, forKey: key) }

    private enum Keys {
        static let them = "source.them"
        static let me = "source.me"
        static let overlayVisible = "overlay.visible"
        static let overlayLocked = "overlay.locked"
        static let overlayOrigin = "overlay.origin"
    }
}
