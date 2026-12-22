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
    /// Opt-in: also save `mic.m4a` / `system.m4a` into the meeting folder.
    /// Read at Start, so a change applies to the next meeting.
    var saveAudio: Bool { didSet { persist(saveAudio, Keys.saveAudio) } }
    var overlayOrigin: CGPoint? {
        didSet {
            if let p = overlayOrigin {
                defaults.set(NSStringFromPoint(p), forKey: Keys.overlayOrigin)
            } else {
                defaults.removeObject(forKey: Keys.overlayOrigin)
            }
        }
    }

    private(set) var status: CaptureStatus = .stopped {
        didSet { if status != .running { isPaused = false } }
    }
    /// Running but not listening: audio is dropped until resumed.
    private(set) var isPaused = false
    /// Why this meeting is not being saved to disk, if saving failed; capture keeps running.
    private(set) var recorderError: String?
    /// The meeting just saved by the last Stop; nil while a meeting runs.
    private(set) var lastMeeting: MeetingMeta?
    /// Editable title for `lastMeeting`, seeded from it on save and
    /// submitted through `renameLastMeeting(_:)`.
    var meetingTitleDraft = ""
    /// Set by the app: called with the meeting folder id right after a
    /// meeting is saved by Stop, so diarization can be queued. Nil when the
    /// app has not wired a queue (tests).
    var onMeetingSaved: (@MainActor (String) -> Void)?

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
    /// Saves the meeting to disk while capture runs.
    @ObservationIgnored let recorder: MeetingRecorder
    /// Folder created by this run's `recorder.begin`; the only folder `discardRecording()` ever removes.
    @ObservationIgnored private var draftFolder: URL?
    /// Writes this run's audio when `saveAudio` was on at Start.
    @ObservationIgnored private var audioRecorder: MeetingAudioRecorder?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var eventContinuation: AsyncStream<CaptionEvent>.Continuation?

    init(
        engine: CaptionEngine,
        resolver: SpeakerResolver = ChannelSpeakerResolver(),
        defaults: UserDefaults = .standard,
        recorder: MeetingRecorder = MeetingRecorder()
    ) {
        self.engine = engine
        self.resolver = resolver
        self.defaults = defaults
        self.recorder = recorder
        self.ui = OverlayUIState(defaults: defaults)
        defaults.register(defaults: [
            Keys.them: true, Keys.me: true, Keys.overlayVisible: true, Keys.overlayLocked: true,
            // On by default so diarization has audio to work with. A value
            // the user already set explicitly still wins, by UserDefaults rules.
            Keys.saveAudio: true,
        ])
        themEnabled = defaults.bool(forKey: Keys.them)
        meEnabled = defaults.bool(forKey: Keys.me)
        overlayVisible = defaults.bool(forKey: Keys.overlayVisible)
        overlayLocked = defaults.bool(forKey: Keys.overlayLocked)
        saveAudio = defaults.bool(forKey: Keys.saveAudio)
        overlayOrigin = defaults.string(forKey: Keys.overlayOrigin).map { NSPointFromString($0) }
    }

    func toggleCapture() {
        switch status {
        case .running: Task { await stop() }
        case .stopped, .failed, .permissionNeeded: Task { await start() }
        case .starting, .stopping: break
        }
    }

    func togglePause() {
        guard status == .running else { return }
        isPaused.toggle()
        let paused = isPaused
        // Chained so fast taps reach the engine in tap order.
        let previous = pauseTask
        pauseTask = Task { [engine] in
            await previous?.value
            await engine.setPaused(paused)
        }
    }
    @ObservationIgnored private var pauseTask: Task<Void, Never>?

    func start() async {
        guard canStart else { return }
        status = .starting
        // The overlay's close button persists "hidden"; a new recording must
        // never run invisibly, so starting always brings the overlay back.
        overlayVisible = true
        // A capture failure leaves the previous stream open (only stop/shutdown
        // close it); finish it here so its consumer task can end.
        await closeEvents()
        let t0 = HostClock.now()
        transcript.begin(at: t0)
        // A fresh meeting draft; a recorder failure only loses the save.
        recorderError = nil
        lastMeeting = nil
        do {
            try recorder.begin(startedAt: Date(), sessionStartHost: t0, model: EngineConfig.modelFileName)
            draftFolder = recorder.folder
        } catch {
            draftFolder = nil
            recorderFailed(error)
        }
        startAudioRecording(sessionStartHost: t0)
        ui.reset()
        let events = openEvents()
        do {
            try await engine.start(sources: enabledSources) { event in
                events.yield(event)
            }
            status = .running
        } catch let error as CaptionEngineError {
            await engine.stop()
            await closeEvents()
            discardRecording()
            apply(error)
        } catch {
            await engine.stop()
            await closeEvents()
            discardRecording()
            status = .failed(error.localizedDescription)
        }
    }

    func stop() async {
        guard status == .running else { return }
        status = .stopping
        // stop() flushes the utterance in progress and emits its commit.
        await engine.stop()
        // All queued events, including the flush commit, are handled here.
        await closeEvents()
        // With every event recorded, the meeting on disk can be ended.
        finishRecording()
        transcript.clearLive()
        status = .stopped
    }

    func shutdown() async {
        if status == .running || status == .starting { await engine.stop() }
        await closeEvents()
        finishRecording()
        status = .stopped
    }

    /// Ends the current recording and publishes the saved meeting as
    /// `lastMeeting`; an empty meeting (nothing was said) is discarded.
    private func finishRecording() {
        finishAudioRecording()
        guard recorder.isRecording else { return }
        recorder.updateParticipants(
            transcript.participants.map { ParticipantSnapshot(id: $0.id, displayName: $0.displayName) }
        )
        if recorder.lineCount == 0 {
            discardRecording()
            lastMeeting = nil
            return
        }
        do {
            try recorder.end(at: Date())
        } catch {
            recorderFailed(error)
        }
        draftFolder = nil
        lastMeeting = recorder.meta
        if let meeting = lastMeeting {
            meetingTitleDraft = meeting.title
            onMeetingSaved?(meeting.id)
        }
    }

    /// Ends the draft meeting and deletes its folder. Only ever removes the
    /// folder this run's `recorder.begin` created.
    private func discardRecording() {
        finishAudioRecording()
        guard recorder.isRecording else { return }
        try? recorder.end(at: Date())
        if let folder = draftFolder, folder == recorder.folder {
            try? FileManager.default.removeItem(at: folder)
        }
        draftFolder = nil
    }

    /// Marks the meeting saved by the last Stop as kept. No-op without one.
    func keepLastMeeting() {
        guard lastMeeting != nil else { return }
        do {
            try recorder.keep()
        } catch {
            recorderFailed(error)
        }
        lastMeeting = recorder.meta
    }

    /// Renames the meeting saved by the last Stop and marks it kept. No-op
    /// without one.
    func renameLastMeeting(_ title: String) {
        guard lastMeeting != nil else { return }
        do {
            try recorder.rename(title)
        } catch {
            recorderFailed(error)
        }
        lastMeeting = recorder.meta
    }

    /// Opens the audio files in this run's meeting folder and taps the engine.
    /// Needs `saveAudio` and a meeting folder; a failure only loses the audio.
    private func startAudioRecording(sessionStartHost: HostSeconds) {
        audioRecorder = nil
        engine.setAudioTap(nil)
        guard saveAudio, let folder = draftFolder else { return }
        do {
            let audio = try MeetingAudioRecorder(folder: folder, sessionStartHost: sessionStartHost)
            audioRecorder = audio
            engine.setAudioTap { speaker, samples, time in
                audio.append(speaker, samples, at: time)
            }
        } catch {
            recorderError = "Can't save meeting audio: \(error.localizedDescription)"
        }
    }

    /// Synchronous audio close for app termination, where `shutdown()` cannot be awaited.
    func finishAudioForTermination() { finishAudioRecording() }

    /// Detaches the tap, pads both files to now and closes them so they play.
    /// Runs before the folder is ended or deleted. Idempotent.
    private func finishAudioRecording() {
        engine.setAudioTap(nil)
        guard let audio = audioRecorder else { return }
        audioRecorder = nil
        audio.finish(at: HostClock.now())
        if let error = audio.lastError {
            recorderError = "Can't save meeting audio: \(error.localizedDescription)"
        }
    }

    /// Records a failure of the on-disk meeting; capture itself continues.
    private func recorderFailed(_ error: Error) {
        recorderError = "Can't save this meeting: \(error.localizedDescription)"
    }

    /// Opens a single ordered stream delivering engine events to `handle`.
    private func openEvents() -> AsyncStream<CaptionEvent>.Continuation {
        let (stream, continuation) = AsyncStream.makeStream(of: CaptionEvent.self)
        eventContinuation = continuation
        eventTask = Task { @MainActor [weak self] in
            for await event in stream { self?.handle(event) }
        }
        return continuation
    }

    /// Finishes the stream and waits until every queued event is handled.
    private func closeEvents() async {
        eventContinuation?.finish()
        eventContinuation = nil
        await eventTask?.value
        eventTask = nil
    }

    private func handle(_ event: CaptionEvent) {
        guard status == .running || status == .stopping else { return }
        switch event {
        case let .partial(speaker, text, segment):
            let who = resolver.resolve(speaker, segment: segment)
            transcript.applyPartial(speaker, text: text, segment: segment, speaker: who)
            transcript.syncRoster(resolver.roster)
        case let .commit(speaker, text, segment):
            let who = resolver.resolve(speaker, segment: segment)
            transcript.applyCommit(speaker, text: text, segment: segment, speaker: who)
            transcript.syncRoster(resolver.roster)
            do {
                try recorder.appendSegment(segment, channel: speaker, speakerId: who.id, text: text)
            } catch {
                recorderFailed(error)
            }
        case .activity:
            break
        case let .gap(span):
            transcript.addGap(span)
            do {
                try recorder.appendGap(start: span.start, end: span.end)
            } catch {
                recorderFailed(error)
            }
        case let .level(speaker, level):
            let id = speaker == .me ? ParticipantIDs.you : resolver.activeRemote?.id
            if let id { transcript.applyLevel(level, for: id) }
        case let .failed(error):
            transcript.clearLive()
            apply(error)
            finishRecording()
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
        static let saveAudio = "meeting.saveAudio"
    }
}
