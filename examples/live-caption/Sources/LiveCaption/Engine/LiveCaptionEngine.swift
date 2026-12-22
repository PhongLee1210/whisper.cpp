import Foundation

final class LiveCaptionEngine: CaptionEngine, @unchecked Sendable {
    private struct State {
        var running = false
        var paused = false
        var enabled: Set<Speaker> = []
        var buffers: [Speaker: UtteranceBuffer] = [:]
        var pending: [Speaker: PendingAudio] = [:]
        var transcriber: WhisperTranscriber?
        /// Per-channel Silero VAD; empty when the model is missing (RMS gate).
        var vad: [Speaker: VoiceDetector] = [:]
        var capture: AudioSource?
        var onEvent: (@Sendable (CaptionEvent) -> Void)?
        var processingTask: Task<Void, Never>?
        var lastSampleAt: [Speaker: ContinuousClock.Instant] = [:]
        var activity: [Speaker: SourceActivity] = [:]
        var stats: [Speaker: LevelStats] = [:]
        var lastLevelAt: [Speaker: HostSeconds] = [:]
        var commitRequested: Set<Speaker> = []
        var lastStatsLog: ContinuousClock.Instant = .now
        /// Samples dropped by the pending-audio cap since the last start().
        /// Unlike per-tick `stats`, this survives stop() so a caller can read
        /// the final total after the engine halts.
        var droppedTotal: [Speaker: Int] = [:]
        var restarting = false
        var restartTask: Task<Void, Never>?
        var makeCapture: (@Sendable () -> AudioSource)?
        /// Survives start()/stop(); its owner sets and clears it.
        var audioTap: AudioTap?
    }

    private struct LevelStats {
        var samples = 0
        var peakRMS: Float = 0
        var decodes = 0
        var dropped = 0
    }

    private let lock = NSLock()
    private var state = State()
    private let sourceFactory: AudioSourceFactory?

    init(sourceFactory: AudioSourceFactory? = nil) {
        self.sourceFactory = sourceFactory
    }

    func start(sources: Set<Speaker>, onEvent: @escaping @Sendable (CaptionEvent) -> Void) async throws {
        guard !sources.isEmpty else {
            throw CaptionEngineError.captureFailed("No audio source enabled.")
        }

        await stop()

        let modelPath = try EngineConfig.resolveModelPath()
        let transcriber = WhisperTranscriber(modelPath: modelPath)
        guard await transcriber.load() else {
            throw CaptionEngineError.captureFailed("Could not load speech model")
        }

        var vad: [Speaker: VoiceDetector] = [:]
        if let vadPath = EngineConfig.resolveVADModelPath() {
            for speaker in Speaker.allCases {
                vad[speaker] = VoiceDetector(modelPath: vadPath)
            }
        }
        if vad.count == Speaker.allCases.count {
            Log.engine.info("voice detection: Silero VAD")
        } else {
            vad = [:]
            Log.engine.error("voice detection: Silero VAD unavailable, using RMS gate")
        }

        let onSample: AudioCaptureService.SampleHandler = { [weak self] speaker, samples, time in
            self?.enqueue(speaker, samples, time)
        }
        let onFailure: AudioCaptureService.FailureHandler = { [weak self] error in
            self?.handleCaptureFailure(error)
        }

        // Built once per run so a restart can make a fresh capture mid-meeting
        // without re-checking permissions (they were granted below).
        let makeCapture: @Sendable () -> AudioSource
        if let sourceFactory {
            // An injected source feeds the same pipeline; it is responsible for
            // its own setup, so live-capture permissions are not needed.
            makeCapture = { sourceFactory(onSample, onFailure) }
        } else {
            do {
                try await AudioCaptureService.ensurePermissions(for: sources)
            } catch {
                await transcriber.close()
                throw error
            }

            makeCapture = { AudioCaptureService(onSample: onSample, onFailure: onFailure) }
        }

        let capture = makeCapture()

        lock.withLock {
            state.enabled = sources
            state.buffers = Self.makeBuffers()
            state.pending = [:]
            state.transcriber = transcriber
            state.vad = vad
            state.capture = capture
            state.onEvent = onEvent
            state.running = true
            state.paused = false
            let now = ContinuousClock.now
            state.lastSampleAt = Dictionary(uniqueKeysWithValues: sources.map { ($0, now) })
            state.activity = [:]
            state.stats = [:]
            state.lastLevelAt = [:]
            state.commitRequested = []
            state.droppedTotal = [:]
            state.lastStatsLog = now
            state.makeCapture = makeCapture
        }

        do {
            try await capture.start(meEnabled: sources.contains(.me))
        } catch {
            lock.withLock {
                state.running = false
                state.enabled = []
                state.pending = [:]
                state.buffers = [:]
                state.transcriber = nil
                state.capture = nil
                state.onEvent = nil
                state.lastLevelAt = [:]
                state.commitRequested = []
                state.makeCapture = nil
            }
            await transcriber.close()
            throw error
        }

        startProcessing()
    }

    func setSource(_ speaker: Speaker, enabled: Bool) async {
        lock.withLock {
            guard state.running else { return }
            if enabled {
                state.enabled.insert(speaker)
                if state.buffers[speaker] == nil {
                    state.buffers[speaker] = UtteranceBuffer(speaker: speaker)
                }
                state.lastSampleAt[speaker] = .now
                state.activity[speaker] = nil
            } else {
                state.enabled.remove(speaker)
                state.pending[speaker] = nil
                state.commitRequested.remove(speaker)
                if var buffer = state.buffers[speaker] {
                    buffer.reset()
                    state.buffers[speaker] = buffer
                }
            }
        }
    }

    func requestCommit(_ speaker: Speaker) async {
        lock.withLock {
            guard state.running else { return }
            state.commitRequested.insert(speaker)
        }
    }

    func setPaused(_ paused: Bool) async {
        lock.withLock {
            guard state.running, state.paused != paused else { return }
            state.paused = paused
            if paused {
                // Flush what was already heard; new samples are dropped.
                state.commitRequested.formUnion(state.enabled)
            } else {
                // The silence while paused is not a dead source.
                let now = ContinuousClock.now
                for speaker in state.enabled { state.lastSampleAt[speaker] = now }
                state.activity = [:]
            }
        }
    }

    func setAudioTap(_ tap: AudioTap?) {
        lock.withLock { state.audioTap = tap }
    }

    /// Samples dropped by the pending-audio cap per speaker since the last
    /// start(). Not cleared by stop(), so it is readable after a run ends.
    func droppedSampleCounts() -> [Speaker: Int] {
        lock.withLock { state.droppedTotal }
    }

    private struct FlushWork {
        var jobs: [FlushJob] = []
        var buffers: [Speaker: UtteranceBuffer] = [:]
        var transcriber: WhisperTranscriber?
        var onEvent: (@Sendable (CaptionEvent) -> Void)?
    }

    func stop() async {
        // Phase 1: stop intake. Nothing can add audio once `running` is false.
        let intake = lock.withLock { () -> (Task<Void, Never>?, AudioSource?, Task<Void, Never>?) in
            let task = state.processingTask
            let capture = state.capture
            let restartTask = state.restartTask
            state.running = false
            state.processingTask = nil
            state.capture = nil
            state.restartTask = nil
            state.restarting = false
            return (task, capture, restartTask)
        }

        // Cancelled, never awaited: the restart task may itself be inside
        // stop()'s failure branch below. A restart that finishes after this
        // sees `running` false and stops whatever source it produced.
        intake.2?.cancel()

        // Cancel and await so no tick is mid-decode when the flush below runs.
        if let task = intake.0 {
            task.cancel()
            await task.value
        }
        if let capture = intake.1 {
            await capture.stop()
        }

        // Phase 2: flush the utterance in progress. These fields move out of
        // state atomically, so a concurrent second stop() finds nothing and
        // only the first caller decodes. A tick that finished decoding after
        // `running` went false discarded its result and left the audio in the
        // buffer, so the flush re-decodes it instead of duplicating a commit.
        let flush = lock.withLock { () -> FlushWork in
            var buffers = state.buffers
            var pending = state.pending
            let jobs = Self.makeFlushJobs(buffers: &buffers, pending: &pending, enabled: state.enabled)
            let work = FlushWork(
                jobs: jobs,
                buffers: buffers,
                transcriber: state.transcriber,
                onEvent: state.onEvent
            )
            state.buffers = [:]
            state.pending = [:]
            state.enabled = []
            state.transcriber = nil
            state.vad = [:]
            state.onEvent = nil
            state.makeCapture = nil
            return work
        }

        if let transcriber = flush.transcriber {
            for job in flush.jobs {
                let text = await transcriber.transcribe(job.samples, speaker: job.speaker)
                guard var buffer = flush.buffers[job.speaker] else { continue }
                if let event = buffer.finish(job.step, text: text) {
                    // state.onEvent is already cleared, so call the taken
                    // handler directly instead of emit().
                    flush.onEvent?(event)
                }
            }
        }

        // Phase 3: clear the remaining fields and release the model.
        lock.withLock {
            state.lastSampleAt = [:]
            state.activity = [:]
            state.stats = [:]
            state.lastLevelAt = [:]
            state.commitRequested = []
        }
        await flush.transcriber?.close()
    }

    private func enqueue(_ speaker: Speaker, _ samples: [Float], _ time: HostSeconds) {
        guard !samples.isEmpty else { return }
        let rms = UtteranceBuffer.rms(samples[...])

        let (level, tap) = lock.withLock { () -> (CaptionEvent?, AudioTap?) in
            guard state.running, !state.paused, state.enabled.contains(speaker) else { return (nil, nil) }
            state.lastSampleAt[speaker] = .now
            let tap = state.audioTap

            var pending = state.pending[speaker] ?? PendingAudio()
            let dropped = pending.append(samples, at: time, cap: EngineConfig.pendingCapSamples)
            state.pending[speaker] = pending
            if dropped > 0 {
                state.stats[speaker, default: LevelStats()].dropped += dropped
                state.droppedTotal[speaker, default: 0] += dropped
            }

            let now = HostClock.now()
            if let last = state.lastLevelAt[speaker], now - last < 0.1 {
                return (nil, tap)
            }
            state.lastLevelAt[speaker] = now
            return (.level(speaker, rms), tap)
        }
        // Outside the lock: the tap only hands the chunk to its own queue.
        tap?(speaker, samples, time)
        if let level {
            emit(level)
        }
    }

    private func startProcessing() {
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.runProcessingLoop()
        }

        let retained = lock.withLock { () -> Bool in
            guard state.running, state.processingTask == nil else { return false }
            state.processingTask = task
            return true
        }
        if !retained { task.cancel() }
    }

    private func runProcessingLoop() async {
        let stepDuration = Duration.milliseconds(EngineConfig.stepMs)

        while !Task.isCancelled {
            guard lock.withLock({ state.running }) else { return }

            let tickStart = ContinuousClock.now
            await processTick()

            guard !Task.isCancelled else { return }
            let elapsed = ContinuousClock.now - tickStart
            if elapsed < stepDuration {
                try? await Task.sleep(for: stepDuration - elapsed)
            }
        }
    }

    private func processTick() async {
        var pending = takePending()

        for speaker in [Speaker.them, .me] {
            guard lock.withLock({ state.running && state.enabled.contains(speaker) }) else { continue }

            guard let chunk = pending[speaker]?.take() else {
                // No audio arrived this tick. A commit request still flushes
                // the buffer (capture may have died mid-utterance); without
                // one the speaker is simply quiet.
                let (commit, paused) = lock.withLock { (state.commitRequested.contains(speaker), state.paused) }
                if commit {
                    await decode(speaker: speaker, audio: [], startTime: 0)
                } else if !paused {
                    reportMissingAudio(speaker)
                }
                continue
            }
            recordLevel(speaker, chunk.samples)
            // VAD runs here, off the lock; only this loop touches the detectors.
            let voice: Bool? = lock.withLock { state.vad[speaker] }
                .map { $0.containsSpeech(chunk.samples) ?? false }
            await decode(speaker: speaker, audio: chunk.samples, startTime: chunk.startTime, voice: voice)
        }

        logStatsIfDue()
    }

    /// Appends `audio` to the speaker's buffer, decodes when the buffer asks,
    /// and emits the resulting caption. `audio` may be empty: that is the
    /// no-new-audio path a commit request takes so `prepareDecode` flushes
    /// what is already buffered.
    private func decode(speaker: Speaker, audio: [Float], startTime: HostSeconds, voice: Bool? = nil) async {
        let prepared = prepareDecode(speaker: speaker, audio: audio, startTime: startTime, voice: voice)
        guard let job = prepared.job else {
            setActivity(speaker, prepared.inUtterance ? .speech : .listening)
            return
        }
        setActivity(speaker, .speech)

        let text = await job.transcriber.transcribe(job.samples, speaker: speaker)

        guard lock.withLock({ state.running && state.enabled.contains(speaker) }) else {
            return
        }

        let result = lock.withLock { () -> (CaptionEvent?, Bool) in
            guard var buffer = state.buffers[speaker] else { return (nil, false) }
            let event = buffer.finish(job.step, text: text)
            state.buffers[speaker] = buffer
            state.stats[speaker, default: LevelStats()].decodes += 1
            return (event, buffer.isInUtterance)
        }
        if let event = result.0 {
            emit(event)
        }
        setActivity(speaker, result.1 ? .speech : .listening)
    }

    private func setActivity(_ speaker: Speaker, _ activity: SourceActivity) {
        let changed = lock.withLock { () -> Bool in
            guard state.running, state.activity[speaker] != activity else { return false }
            state.activity[speaker] = activity
            return true
        }
        if changed {
            emit(.activity(speaker, activity))
        }
    }

    private func reportMissingAudio(_ speaker: Speaker) {
        let silentFor = lock.withLock { () -> Duration? in
            state.lastSampleAt[speaker].map { ContinuousClock.now - $0 }
        }
        if let silentFor, silentFor >= EngineConfig.noAudioTimeout {
            setActivity(speaker, .noAudio)
        }
    }

    private func recordLevel(_ speaker: Speaker, _ audio: [Float]) {
        let rms = UtteranceBuffer.rms(audio[...])
        lock.withLock {
            var stats = state.stats[speaker, default: LevelStats()]
            stats.samples += audio.count
            stats.peakRMS = max(stats.peakRMS, rms)
            state.stats[speaker] = stats
        }
    }

    private func logStatsIfDue() {
        let summary = lock.withLock { () -> (text: String, dropped: Int)? in
            let now = ContinuousClock.now
            guard now - state.lastStatsLog >= EngineConfig.statsLogInterval else { return nil }
            state.lastStatsLog = now
            let speakers = Speaker.allCases.filter { state.enabled.contains($0) }
            let parts = speakers.map { speaker -> String in
                let stats = state.stats[speaker] ?? LevelStats()
                let seconds = Double(stats.samples) / Double(EngineConfig.sampleRate)
                return "\(speaker.rawValue): \(String(format: "%.1f", seconds))s audio, peak RMS \(String(format: "%.3f", stats.peakRMS)), \(stats.decodes) decodes, dropped \(stats.dropped)"
            }
            let dropped = speakers.reduce(0) { $0 + (state.stats[$1]?.dropped ?? 0) }
            state.stats = [:]
            return (parts.joined(separator: " | "), dropped)
        }
        if let summary {
            if summary.dropped > 0 {
                Log.engine.error("\(summary.text, privacy: .public)")
            } else {
                Log.engine.info("\(summary.text, privacy: .public)")
            }
        }
    }

    private struct DecodeJob {
        let transcriber: WhisperTranscriber
        let step: UtteranceBuffer.Step
        let samples: [Float]
    }

    private func prepareDecode(
        speaker: Speaker, audio: [Float], startTime: HostSeconds, voice: Bool?
    ) -> (job: DecodeJob?, inUtterance: Bool) {
        lock.withLock {
            guard state.running,
                  state.enabled.contains(speaker),
                  let transcriber = state.transcriber,
                  var buffer = state.buffers[speaker]
            else { return (nil, false) }

            buffer.append(audio, at: startTime)
            let commitRequested = state.commitRequested.remove(speaker) != nil
            let step = commitRequested && !buffer.audio.isEmpty ? buffer.flush() : buffer.step(voice: voice)
            let samples = buffer.audio
            state.buffers[speaker] = buffer

            guard case .decode = step, !samples.isEmpty else { return (nil, buffer.isInUtterance) }
            return (DecodeJob(transcriber: transcriber, step: step, samples: samples), true)
        }
    }

    private func takePending() -> [Speaker: PendingAudio] {
        lock.withLock {
            let pending = state.pending
            state.pending = [:]
            return pending
        }
    }

    /// Whether a run is live; the restart loop's shouldContinue polls this.
    private var isRunning: Bool {
        lock.withLock { state.running }
    }

    /// What handleCaptureFailure needs to attempt an in-meeting restart.
    private struct RestartInfo: Sendable {
        let oldCapture: AudioSource?
        let makeCapture: @Sendable () -> AudioSource
        let failedAt: HostSeconds
        let meEnabled: Bool
    }

    private func handleCaptureFailure(_ error: Error) {
        // Claim the restart (only one in flight at a time) and detach the dead
        // capture, all under the lock. Removing it from state means a stop()
        // racing this cannot double-stop it: the restart task owns that.
        let info = lock.withLock { () -> RestartInfo? in
            guard state.running, !state.restarting, let makeCapture = state.makeCapture else {
                return nil
            }
            state.restarting = true
            let oldCapture = state.capture
            state.capture = nil
            let failedAt = HostClock.now()
            let meEnabled = state.enabled.contains(.me)
            return RestartInfo(
                oldCapture: oldCapture,
                makeCapture: makeCapture,
                failedAt: failedAt,
                meEnabled: meEnabled
            )
        }
        guard let info else { return }

        Log.engine.error("capture failed: \(error.localizedDescription, privacy: .public); restarting")

        // Ask every enabled speaker to commit what it already holds; no audio
        // is arriving, so processTick flushes through the commit-requested
        // path instead.
        lock.withLock { state.commitRequested.formUnion(state.enabled) }

        // The restart task only needs the error as a description for the
        // final failure event.
        let failure = error.localizedDescription

        let restartTask = Task { [weak self] in
            await info.oldCapture?.stop()
            guard let self else { return }

            let source = await CaptureRestarter.restart(
                delays: EngineConfig.restartDelays,
                meEnabled: info.meEnabled,
                shouldContinue: { [weak self] in self?.isRunning ?? false },
                make: info.makeCapture
            )

            if let source {
                // Install only while this restart is still the live one: a
                // stop() clears `restarting`, and a source produced after that
                // must not outlive the meeting.
                let resumed = lock.withLock { () -> Bool in
                    guard state.running, state.restarting else { return false }
                    state.capture = source
                    state.restarting = false
                    state.restartTask = nil
                    let now = ContinuousClock.now
                    for speaker in state.enabled {
                        state.lastSampleAt[speaker] = now
                    }
                    return true
                }
                if resumed {
                    emit(.gap(SegmentTime(start: info.failedAt, end: HostClock.now())))
                } else {
                    await source.stop()
                }
            } else if lock.withLock({ state.running && state.restarting }) {
                // All attempts failed and the meeting is still going: give up.
                emit(.failed(.captureFailed(failure)))
                await self.stop()
            }
        }

        // Register the task only while the restart is still pending, so a task
        // that already finished (or lost a race with stop()) leaves nothing
        // behind for a later stop() to find.
        lock.withLock {
            if state.restarting { state.restartTask = restartTask }
        }
    }

    private func emit(_ event: CaptionEvent) {
        let handler = lock.withLock { state.onEvent }
        handler?(event)
    }

    private static func makeBuffers() -> [Speaker: UtteranceBuffer] {
        var buffers: [Speaker: UtteranceBuffer] = [:]
        for speaker in Speaker.allCases {
            buffers[speaker] = UtteranceBuffer(speaker: speaker)
        }
        return buffers
    }

    struct FlushJob {
        let speaker: Speaker
        let step: UtteranceBuffer.Step
        let samples: [Float]
    }

    /// Appends any pending audio to its buffer, then asks each enabled buffer
    /// to flush. Returns one job per buffer whose flush() returned .decode.
    /// Mutates buffers in place.
    static func makeFlushJobs(
        buffers: inout [Speaker: UtteranceBuffer],
        pending: inout [Speaker: PendingAudio],
        enabled: Set<Speaker>
    ) -> [FlushJob] {
        var jobs: [FlushJob] = []
        for speaker in [Speaker.them, .me] where enabled.contains(speaker) {
            var buffer = buffers[speaker] ?? UtteranceBuffer(speaker: speaker)
            if let chunk = pending[speaker]?.take() {
                buffer.append(chunk.samples, at: chunk.startTime)
            }
            let step = buffer.flush()
            if case .decode = step, !buffer.audio.isEmpty {
                jobs.append(FlushJob(speaker: speaker, step: step, samples: buffer.audio))
            }
            buffers[speaker] = buffer
        }
        return jobs
    }
}
