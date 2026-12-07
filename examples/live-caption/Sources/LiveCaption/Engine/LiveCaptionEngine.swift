import Foundation

final class LiveCaptionEngine: CaptionEngine, @unchecked Sendable {
    private struct State {
        var running = false
        var enabled: Set<Speaker> = []
        var buffers: [Speaker: UtteranceBuffer] = [:]
        var pending: [Speaker: PendingAudio] = [:]
        var transcriber: WhisperTranscriber?
        var capture: AudioCaptureService?
        var onEvent: (@Sendable (CaptionEvent) -> Void)?
        var processingTask: Task<Void, Never>?
        var lastSampleAt: [Speaker: ContinuousClock.Instant] = [:]
        var activity: [Speaker: SourceActivity] = [:]
        var stats: [Speaker: LevelStats] = [:]
        var lastLevelAt: [Speaker: HostSeconds] = [:]
        var commitRequested: Set<Speaker> = []
        var lastStatsLog: ContinuousClock.Instant = .now
    }

    private struct LevelStats {
        var samples = 0
        var peakRMS: Float = 0
        var decodes = 0
    }

    private let lock = NSLock()
    private var state = State()

    init() {}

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

        do {
            try await AudioCaptureService.ensurePermissions(for: sources)
        } catch {
            await transcriber.close()
            throw error
        }

        let capture = AudioCaptureService(
            onSample: { [weak self] speaker, samples, time in
                self?.enqueue(speaker, samples, time)
            },
            onFailure: { [weak self] error in
                self?.handleCaptureFailure(error)
            }
        )

        lock.withLock {
            state.enabled = sources
            state.buffers = Self.makeBuffers()
            state.pending = [:]
            state.transcriber = transcriber
            state.capture = capture
            state.onEvent = onEvent
            state.running = true
            let now = ContinuousClock.now
            state.lastSampleAt = Dictionary(uniqueKeysWithValues: sources.map { ($0, now) })
            state.activity = [:]
            state.stats = [:]
            state.lastLevelAt = [:]
            state.commitRequested = []
            state.lastStatsLog = now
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

    func stop() async {
        let snapshot = lock.withLock {
            () -> (Task<Void, Never>?, AudioCaptureService?, WhisperTranscriber?) in
            let current = (state.processingTask, state.capture, state.transcriber)
            state.running = false
            state.processingTask = nil
            state.capture = nil
            state.transcriber = nil
            state.enabled = []
            state.pending = [:]
            state.buffers = [:]
            state.onEvent = nil
            state.lastSampleAt = [:]
            state.activity = [:]
            state.stats = [:]
            state.lastLevelAt = [:]
            state.commitRequested = []
            return current
        }

        snapshot.0?.cancel()
        if let capture = snapshot.1 {
            await capture.stop()
        }
        if let transcriber = snapshot.2 {
            await transcriber.close()
        }
    }

    private func enqueue(_ speaker: Speaker, _ samples: [Float], _ time: HostSeconds) {
        guard !samples.isEmpty else { return }
        let rms = UtteranceBuffer.rms(samples[...])

        let level: CaptionEvent? = lock.withLock {
            guard state.running, state.enabled.contains(speaker) else { return nil }
            state.lastSampleAt[speaker] = .now

            var pending = state.pending[speaker] ?? PendingAudio()
            pending.append(samples, at: time, cap: EngineConfig.sampleRate * 2)
            state.pending[speaker] = pending

            let now = HostClock.now()
            if let last = state.lastLevelAt[speaker], now - last < 0.1 {
                return nil
            }
            state.lastLevelAt[speaker] = now
            return .level(speaker, rms)
        }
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
                reportMissingAudio(speaker)
                continue
            }
            recordLevel(speaker, chunk.samples)

            let prepared = prepareDecode(speaker: speaker, audio: chunk.samples, startTime: chunk.startTime)
            guard let job = prepared.job else {
                setActivity(speaker, prepared.inUtterance ? .speech : .listening)
                continue
            }
            setActivity(speaker, .speech)

            let text = await job.transcriber.transcribe(job.samples, speaker: speaker)

            guard lock.withLock({ state.running && state.enabled.contains(speaker) }) else {
                continue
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

        logStatsIfDue()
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
        let summary = lock.withLock { () -> String? in
            let now = ContinuousClock.now
            guard now - state.lastStatsLog >= EngineConfig.statsLogInterval else { return nil }
            state.lastStatsLog = now
            let parts = Speaker.allCases.filter { state.enabled.contains($0) }.map { speaker -> String in
                let stats = state.stats[speaker] ?? LevelStats()
                let seconds = Double(stats.samples) / Double(EngineConfig.sampleRate)
                return "\(speaker.rawValue): \(String(format: "%.1f", seconds))s audio, peak RMS \(String(format: "%.3f", stats.peakRMS)), \(stats.decodes) decodes"
            }
            state.stats = [:]
            return parts.joined(separator: " | ")
        }
        if let summary {
            Log.engine.info("\(summary, privacy: .public)")
        }
    }

    private struct DecodeJob {
        let transcriber: WhisperTranscriber
        let step: UtteranceBuffer.Step
        let samples: [Float]
    }

    private func prepareDecode(
        speaker: Speaker, audio: [Float], startTime: HostSeconds
    ) -> (job: DecodeJob?, inUtterance: Bool) {
        lock.withLock {
            guard state.running,
                  state.enabled.contains(speaker),
                  let transcriber = state.transcriber,
                  var buffer = state.buffers[speaker]
            else { return (nil, false) }

            buffer.append(audio, at: startTime)
            let commitRequested = state.commitRequested.remove(speaker) != nil
            let step = commitRequested && !buffer.audio.isEmpty ? buffer.flush() : buffer.step()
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

    private func handleCaptureFailure(_ error: Error) {
        let shouldReport = lock.withLock { () -> Bool in
            guard state.running else { return false }
            state.running = false
            return true
        }
        guard shouldReport else { return }

        emit(.failed(.captureFailed(error.localizedDescription)))

        Task { [weak self] in
            await self?.stop()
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
}
