import Foundation

/// Self-test for `DiarizationQueue` with a controllable fake diarizer:
/// enqueue → done, a capture starting mid-job cancels back to pending and
/// resumes after Stop, no audio → noAudio, a thrown error → failed.
@MainActor
enum DiarizationQueueSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("enqueue runs the job and writes speakers.json and done", doneCheck()),
            ("a capture starting mid-job cancels back to pending and resumes after Stop", cancelResumeCheck()),
            ("a meeting without system.m4a is marked noAudio", noAudioCheck()),
            ("a thrown diarizer error marks the meeting failed", failedCheck()),
        ]

        var passed = true
        for check in checks {
            if let detail = check.detail {
                print("FAIL \(check.name): \(detail)")
                passed = false
            } else {
                print("PASS \(check.name)")
            }
        }
        return passed
    }

    // MARK: - Fake diarizer

    /// Blocks every `diarize` call while held, then returns `turns` or throws
    /// `failure`. Reports `(3, 10)` progress before blocking, so queue
    /// consumers can show a percentage. A lock-protected class so tests and
    /// snapshots can script it synchronously from the main actor; all lock
    /// use stays inside synchronous helpers (NSLock is unavailable in async
    /// contexts).
    final class FakeDiarizer: Diarizing, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [URL] = []
        private var _turns: [VoiceTurn] = []
        private var _failure: Error?
        private var _released = true

        private func withLock<T>(_ body: () throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body()
        }

        var calls: [URL] { withLock { _calls } }

        func stub(_ turns: [VoiceTurn]) { withLock { _turns = turns } }

        func fail(with error: Error) { withLock { _failure = error } }

        func hold() { withLock { _released = false } }

        func release() { withLock { _released = true } }

        private var isReleased: Bool { withLock { _released } }

        private func recordCall(_ url: URL) { withLock { _calls.append(url) } }

        private func outcome() throws -> [VoiceTurn] {
            try withLock {
                if let _failure { throw _failure }
                return _turns
            }
        }

        func diarize(audio url: URL, progress: (@Sendable (Int, Int) -> Void)?) async throws -> [VoiceTurn] {
            recordCall(url)
            progress?(3, 10)
            while !isReleased {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            return try outcome()
        }
    }

    private struct Boom: Error {}

    // MARK: - Fixtures

    /// A meeting folder with a meta and (unless `withAudio` is false) a
    /// one-byte `system.m4a`, plus a scanned library over it.
    private struct Fixture {
        let root: URL
        let library: MeetingLibrary
        let id: String
        let folder: URL
    }

    private static func makeFixture(withAudio: Bool = true) -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiarizationQueueSelfTest-\(UUID())", isDirectory: true)
        let id = "2026-12-22_1000_ab12"
        let folder = root.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? MeetingStorage.writeMeta(
            MeetingMeta(
                id: id,
                title: "Standup",
                startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                endedAt: nil,
                kept: true,
                interrupted: false,
                participants: [ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You")],
                model: "tiny.en"
            ),
            to: folder
        )
        if withAudio {
            try? Data([0x00]).write(to: MeetingAudioRecorder.url(for: .them, in: folder))
        }
        let library = MeetingLibrary(root: root)
        library.scan()
        return Fixture(root: root, library: library, id: id, folder: folder)
    }

    private static func cleanUp(_ fixture: Fixture) {
        try? FileManager.default.removeItem(at: fixture.root)
    }

    private static func metaState(_ fixture: Fixture) -> DiarizationState? {
        MeetingStorage.readMeta(in: fixture.folder)?.diarization
    }

    /// Spins the main run loop until `condition` holds or `seconds` pass, so
    /// the queue's main-actor tasks (and the fakes behind them) can advance.
    private static func waitUntil(
        _ condition: @MainActor () -> Bool,
        seconds: Double = 2
    ) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    // MARK: - Checks

    private static func doneCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }
        let fake = FakeDiarizer()
        fake.stub([
            VoiceTurn(s: 0, e: 2.9, v: "S1"),
            VoiceTurn(s: 3.06, e: 6.3, v: "S2"),
        ])
        var diarizedIds: [String] = []
        let queue = DiarizationQueue(
            diarizer: fake,
            library: fixture.library,
            isCapturing: { false },
            pollInterval: 0.01
        )
        queue.onDiarized = { diarizedIds.append($0) }

        queue.enqueue(id: fixture.id)
        if !waitUntil({ metaState(fixture) == .done }) {
            return "state \(String(describing: metaState(fixture))), expected done"
        }
        guard let speakers = MeetingStorage.readSpeakers(in: fixture.folder) else {
            return "speakers.json was not written"
        }
        if speakers.turns.count != 2 { return "turns \(speakers.turns.count), expected 2" }
        if speakers.engine != "fluidaudio-0.18.8-offline" { return "engine \(speakers.engine)" }
        if abs(speakers.ranAt.timeIntervalSinceNow) > 60 { return "ranAt \(speakers.ranAt) is not recent" }
        if queue.currentId != nil { return "currentId \(String(describing: queue.currentId)) after done" }
        if !queue.progress.isEmpty { return "progress \(queue.progress) survived the job" }
        if queue.lastDiarized != fixture.id { return "lastDiarized \(String(describing: queue.lastDiarized))" }
        if diarizedIds != [fixture.id] { return "onDiarized saw \(diarizedIds)" }
        let calls = fake.calls
        if calls != [MeetingAudioRecorder.url(for: .them, in: fixture.folder)] {
            return "diarizer calls \(calls)"
        }
        return nil
    }

    private static func cancelResumeCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }
        let fake = FakeDiarizer()
        fake.stub([VoiceTurn(s: 0, e: 5, v: "S1")])
        var capturing = false
        let queue = DiarizationQueue(
            diarizer: fake,
            library: fixture.library,
            isCapturing: { capturing },
            pollInterval: 0.01
        )

        // 1. The job starts (and blocks inside the fake).
        fake.hold()
        queue.enqueue(id: fixture.id)
        if !waitUntil({ queue.currentId == fixture.id && metaState(fixture) == .running }) {
            return "job never started: state \(String(describing: metaState(fixture)))"
        }

        // 2. Capture starts mid-job: back to pending, job requeued.
        capturing = true
        if !waitUntil({ queue.currentId == nil && metaState(fixture) == .pending }) {
            return "mid-job capture did not cancel: state \(String(describing: metaState(fixture)))"
        }

        // 3. Stop: the job reruns. It queues behind the abandoned run inside
        // the actor, so both finish when the gate opens; only the rerun's
        // token is accepted.
        capturing = false
        if !waitUntil({ queue.currentId == fixture.id }) {
            return "job never resumed after Stop"
        }
        fake.release()
        if !waitUntil({ metaState(fixture) == .done }) {
            return "state \(String(describing: metaState(fixture))) after resume, expected done"
        }
        guard let speakers = MeetingStorage.readSpeakers(in: fixture.folder) else {
            return "speakers.json was not written after the rerun"
        }
        if speakers.turns.count != 1 { return "turns \(speakers.turns.count), expected 1" }
        let calls = fake.calls
        if calls.count != 2 { return "diarizer ran \(calls.count) times, expected 2 (abandoned + rerun)" }
        return nil
    }

    private static func noAudioCheck() -> String? {
        let fixture = makeFixture(withAudio: false)
        defer { cleanUp(fixture) }
        let fake = FakeDiarizer()
        let queue = DiarizationQueue(
            diarizer: fake,
            library: fixture.library,
            isCapturing: { false },
            pollInterval: 0.01
        )

        queue.enqueue(id: fixture.id)
        if !waitUntil({ metaState(fixture) == .noAudio }) {
            return "state \(String(describing: metaState(fixture))), expected noAudio"
        }
        if queue.currentId != nil { return "a job was started without audio" }
        let calls = fake.calls
        if !calls.isEmpty { return "diarizer was called without audio" }
        return nil
    }

    private static func failedCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }
        let fake = FakeDiarizer()
        fake.fail(with: Boom())
        let queue = DiarizationQueue(
            diarizer: fake,
            library: fixture.library,
            isCapturing: { false },
            pollInterval: 0.01
        )

        queue.enqueue(id: fixture.id)
        if !waitUntil({ metaState(fixture) == .failed }) {
            return "state \(String(describing: metaState(fixture))), expected failed"
        }
        if MeetingStorage.readSpeakers(in: fixture.folder) != nil {
            return "speakers.json was written despite the failure"
        }
        if queue.currentId != nil { return "currentId survived a failed job" }
        return nil
    }
}
