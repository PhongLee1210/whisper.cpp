import Foundation

enum EngineSelfTest {
    static func run() -> Bool {
        var passed = true
        passed = testPendingAudio() && passed
        passed = testUtteranceBuffer() && passed
        passed = testFlushJobs() && passed
        passed = testCaptureRestarter() && passed
        passed = testVoiceDetector() && passed
        print(passed ? "EngineSelfTest: PASS" : "EngineSelfTest: FAIL")
        return passed
    }

    /// Silero on real speech (samples/jfk.wav) and on silence, fed in uneven
    /// 1 s-ish chunks as capture delivers them. Skipped without model or wav.
    private static func testVoiceDetector() -> Bool {
        let root = "../.."
        let vadPath = ProcessInfo.processInfo.environment["LIVE_CAPTION_VAD_MODEL"]
            ?? "\(root)/models/\(EngineConfig.vadModelFileName)"
        let wav = "\(root)/samples/jfk.wav"
        guard FileManager.default.fileExists(atPath: vadPath),
              let speech = try? FileTranscriptionCLI.readSamples(path: wav) else {
            print("SKIP voice detector: no VAD model or jfk.wav")
            return true
        }
        guard let detector = VoiceDetector(modelPath: vadPath) else {
            print("FAIL voice detector: model did not load")
            return false
        }
        func verdicts(_ samples: [Float]) -> [Bool] {
            var out: [Bool] = []
            var i = 0
            while i < samples.count {
                let end = min(i + 16_123, samples.count)  // not a multiple of 512
                if let v = detector.containsSpeech(Array(samples[i..<end])) { out.append(v) }
                i = end
            }
            return out
        }
        let speechVerdicts = verdicts(speech)
        detector.reset()
        let silenceVerdicts = verdicts([Float](repeating: 0, count: 16_000 * 3))
        let speechHits = speechVerdicts.filter { $0 }.count
        var ok = true
        if speechHits * 2 < speechVerdicts.count {
            print("FAIL voice detector: speech in only \(speechHits)/\(speechVerdicts.count) jfk chunks")
            ok = false
        }
        if silenceVerdicts.contains(true) {
            print("FAIL voice detector: silence flagged as speech")
            ok = false
        }
        if ok { print("PASS voice detector: jfk \(speechHits)/\(speechVerdicts.count) chunks speech, silence none") }
        return ok
    }

    private static func testPendingAudio() -> Bool {
        var pending = PendingAudio()
        let firstDropped = pending.append(
            [Float](repeating: 0.1, count: EngineConfig.sampleRate * 3),
            at: 100,
            cap: EngineConfig.sampleRate * 2
        )
        guard firstDropped == 16_000 else {
            print("FAIL PendingAudio: 3 s into a 2 s cap dropped \(firstDropped), expected 16_000")
            return false
        }

        guard let start = pending.startTime, abs(start - 101) < 1e-6, pending.count == 32_000 else {
            print("FAIL PendingAudio: startTime \(String(describing: pending.startTime)), count \(pending.count)")
            return false
        }

        guard let taken = pending.take(),
              taken.samples.count == 32_000,
              abs(taken.startTime - 101) < 1e-6
        else {
            print("FAIL PendingAudio: take() returned \(pending.count) samples")
            return false
        }
        guard pending.count == 0, pending.take() == nil else {
            print("FAIL PendingAudio: take() left \(pending.count) samples behind")
            return false
        }

        let cap = EngineConfig.pendingCapSamples
        let half = EngineConfig.sampleRate / 2
        let noneDropped = pending.append(
            [Float](repeating: 0.1, count: half),
            at: 200,
            cap: cap
        )
        guard noneDropped == 0, pending.count == half,
              let halfStart = pending.startTime, abs(halfStart - 200) < 1e-6
        else {
            print("FAIL PendingAudio: 0.5 s into an empty cap dropped \(noneDropped), count \(pending.count)")
            return false
        }

        let overflowDropped = pending.append(
            [Float](repeating: 0.1, count: EngineConfig.sampleRate * 10),
            at: 200.5,
            cap: cap
        )
        guard overflowDropped == 8_000, pending.count == cap,
              let advancedStart = pending.startTime, abs(advancedStart - 200.5) < 1e-6
        else {
            print(
                "FAIL PendingAudio: 10 s onto 0.5 s dropped \(overflowDropped), count \(pending.count), start \(String(describing: pending.startTime))"
            )
            return false
        }

        print("PASS PendingAudio")
        return true
    }

    private static func testUtteranceBuffer() -> Bool {
        let rate = Double(EngineConfig.sampleRate)
        let chunk = EngineConfig.sampleRate
        let silence = [Float](repeating: 0, count: chunk)
        let voice = [Float](repeating: 0.2, count: chunk)

        var buffer = UtteranceBuffer(speaker: .them)
        var events: [(start: HostSeconds, isCommit: Bool, duration: Double, bufferLength: Double)] = []

        func feed(_ samples: [Float], at time: HostSeconds) {
            buffer.append(samples, at: time)
            let step = buffer.step()
            guard case .decode = step else { return }
            let bufferLength = Double(buffer.audio.count) / rate
            guard let event = buffer.finish(step, text: "hello") else { return }
            switch event {
            case let .commit(_, _, segment):
                events.append((segment.start, true, segment.duration, bufferLength))
            case let .partial(_, _, segment):
                events.append((segment.start, false, segment.duration, bufferLength))
            default:
                break
            }
        }

        feed(silence, at: 50)
        feed(voice, at: 51)
        feed(voice, at: 52)
        feed(silence, at: 53)

        guard let commit = events.first(where: { $0.isCommit }) else {
            print("FAIL UtteranceBuffer: no commit event after silence following voice")
            return false
        }
        guard commit.start >= 50 else {
            print("FAIL UtteranceBuffer: commit starts at \(commit.start), before the first sample at 50")
            return false
        }
        guard abs(commit.duration - commit.bufferLength) < 1e-6 else {
            print("FAIL UtteranceBuffer: commit duration \(commit.duration) != buffer length \(commit.bufferLength)")
            return false
        }

        var latestCommitStart: HostSeconds?
        for event in events {
            if let commitStart = latestCommitStart, event.start < commitStart {
                print("FAIL UtteranceBuffer: event starting at \(event.start) precedes a commit at \(commitStart)")
                return false
            }
            if event.isCommit {
                latestCommitStart = event.start
            }
        }

        print("PASS UtteranceBuffer")
        return true
    }

    private static func testFlushJobs() -> Bool {
        let rate = EngineConfig.sampleRate
        let silence = [Float](repeating: 0, count: rate)
        let voice = [Float](repeating: 0.2, count: rate)
        let halfVoice = [Float](repeating: 0.2, count: rate / 2)
        let tailVoice = [Float](repeating: 0.2, count: rate / 5)

        // Build the state Stop() finds: a partial in progress plus audio that
        // arrived after the last step, split between buffer and pending.
        var buffer = UtteranceBuffer(speaker: .them)

        func feed(_ samples: [Float], at time: HostSeconds) -> CaptionEvent? {
            buffer.append(samples, at: time)
            let step = buffer.step()
            guard case .decode = step else { return nil }
            return buffer.finish(step, text: "hello")
        }

        _ = feed(silence, at: 10)
        guard case .partial = feed(voice, at: 11) else {
            print("FAIL FlushJobs: feeding voice after silence produced no partial")
            return false
        }
        buffer.append(halfVoice, at: 12)

        var buffers: [Speaker: UtteranceBuffer] = [.them: buffer]
        var pending: [Speaker: PendingAudio] = [:]
        var tail = PendingAudio()
        tail.append(tailVoice, at: 12.5, cap: rate * 10)
        pending[.them] = tail

        let jobs = LiveCaptionEngine.makeFlushJobs(buffers: &buffers, pending: &pending, enabled: [.them])

        guard jobs.count == 1 else {
            print("FAIL FlushJobs: expected 1 job, got \(jobs.count)")
            return false
        }
        let job = jobs[0]
        guard job.speaker == .them else {
            print("FAIL FlushJobs: job speaker is \(job.speaker)")
            return false
        }
        guard job.step == .decode(commit: true) else {
            print("FAIL FlushJobs: job step is \(job.step)")
            return false
        }
        guard pending[.them]?.take() == nil, (pending[.them]?.count ?? 0) == 0 else {
            print("FAIL FlushJobs: pending audio left behind")
            return false
        }

        guard var flushed = buffers[.them] else {
            print("FAIL FlushJobs: no buffer written back for .them")
            return false
        }
        guard let event = flushed.finish(job.step, text: "hello world"), case .commit = event else {
            print("FAIL FlushJobs: finish(flush step) did not commit")
            return false
        }
        buffers[.them] = flushed

        let again = LiveCaptionEngine.makeFlushJobs(buffers: &buffers, pending: &pending, enabled: [.them])
        guard again.isEmpty else {
            print("FAIL FlushJobs: second flush produced \(again.count) jobs")
            return false
        }

        let disabled = LiveCaptionEngine.makeFlushJobs(buffers: &buffers, pending: &pending, enabled: [])
        guard disabled.isEmpty else {
            print("FAIL FlushJobs: disabled speaker produced \(disabled.count) jobs")
            return false
        }

        print("PASS FlushJobs")
        return true
    }

    /// CaptureRestarter.restart is async, so each check runs on a detached
    /// task and this synchronous test blocks on it with a 5 s timeout.
    private static func runAsyncCheck(
        _ label: String,
        _ body: @escaping @Sendable () async -> Bool
    ) -> Bool {
        let check = AsyncCheck()
        Task.detached {
            check.finish(await body())
        }
        guard let passed = check.awaitResult(seconds: 5) else {
            print("FAIL CaptureRestarter: \(label) timed out")
            return false
        }
        return passed
    }

    private static func testCaptureRestarter() -> Bool {
        let delays: [Duration] = [.milliseconds(10), .milliseconds(10), .milliseconds(10)]

        // Fails once, then succeeds: the second source comes back started,
        // the failed one was stopped, and make() ran exactly twice.
        let failThenSucceed = runAsyncCheck("fail then succeed") {
            let make = MakeLog(failStarts: [true, false])
            let source = await CaptureRestarter.restart(
                delays: delays,
                meEnabled: true,
                shouldContinue: { true },
                make: { make.make() }
            )
            let sources = make.sources
            guard make.callCount == 2 else {
                print("FAIL CaptureRestarter: expected 2 make() calls, got \(make.callCount)")
                return false
            }
            guard let returned = source, sources.count == 2, returned === sources[1],
                  sources[1].started, !sources[1].stopped
            else {
                print("FAIL CaptureRestarter: did not return the second, started source")
                return false
            }
            guard sources[0].stopped else {
                print("FAIL CaptureRestarter: the failed source was not stopped")
                return false
            }
            return true
        }

        // Always fails: nil after exactly three attempts.
        let alwaysFails = runAsyncCheck("fail every attempt") {
            let make = MakeLog(failStarts: [true])
            let source = await CaptureRestarter.restart(
                delays: delays,
                meEnabled: false,
                shouldContinue: { true },
                make: { make.make() }
            )
            guard source == nil else {
                print("FAIL CaptureRestarter: expected nil when every start() throws")
                return false
            }
            guard make.callCount == 3 else {
                print("FAIL CaptureRestarter: expected 3 make() calls, got \(make.callCount)")
                return false
            }
            return true
        }

        // shouldContinue false from the start: nil without ever building a source.
        let neverContinues = runAsyncCheck("shouldContinue false") {
            let make = MakeLog(failStarts: [false])
            let source = await CaptureRestarter.restart(
                delays: delays,
                meEnabled: false,
                shouldContinue: { false },
                make: { make.make() }
            )
            guard source == nil, make.callCount == 0 else {
                print("FAIL CaptureRestarter: expected nil with 0 make() calls, got \(make.callCount)")
                return false
            }
            return true
        }

        let passed = failThenSucceed && alwaysFails && neverContinues
        if passed {
            print("PASS CaptureRestarter")
        }
        return passed
    }
}

/// A source whose start() can be made to throw, recording what happened to it.
private final class FakeSource: AudioSource, @unchecked Sendable {
    let failStart: Bool
    var started = false
    var stopped = false

    init(failStart: Bool) {
        self.failStart = failStart
    }

    func start(meEnabled: Bool) async throws {
        if failStart {
            throw CaptionEngineError.captureFailed("fake")
        }
        started = true
    }

    func stop() async {
        stopped = true
    }
}

/// Lock-protected log of the sources a restarter's make() built: how many
/// times it was called, and what it handed out. Past the end of the script
/// the last entry repeats, so a runaway restarter still terminates.
private final class MakeLog: @unchecked Sendable {
    private let lock = NSLock()
    private let failStarts: [Bool]
    private var calls = 0
    private var made: [FakeSource] = []

    init(failStarts: [Bool]) {
        self.failStarts = failStarts
    }

    var callCount: Int { lock.withLock { calls } }
    var sources: [FakeSource] { lock.withLock { made } }

    func make() -> FakeSource {
        lock.withLock {
            let index = min(calls, failStarts.count - 1)
            calls += 1
            let source = FakeSource(failStart: failStarts[index])
            made.append(source)
            return source
        }
    }
}

/// Bridges one detached async check back to the synchronous self-test: stores
/// the result and signals completion, both behind a lock.
private final class AsyncCheck: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var result: Bool?

    func finish(_ value: Bool) {
        lock.withLock {
            if result == nil { result = value }
        }
        semaphore.signal()
    }

    /// Blocks up to `seconds`; nil means the check never finished.
    func awaitResult(seconds: Double) -> Bool? {
        guard semaphore.wait(timeout: .now() + seconds) != .timedOut else { return nil }
        return lock.withLock { result }
    }
}
