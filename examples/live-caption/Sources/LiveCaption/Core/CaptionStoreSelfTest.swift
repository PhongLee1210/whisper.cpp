import Foundation

/// Drives `CaptionStore` without audio: it records the event callback that
/// `start` registered so the test can emit events by hand. (Distinctly named
/// from the snapshot renderer's `FakeEngine` in the same module.)
final class CaptionStoreTestEngine: CaptionEngine, @unchecked Sendable {
    var onEvent: (@Sendable (CaptionEvent) -> Void)?
    var failStart = false
    var pausedCalls: [Bool] = []

    func start(sources: Set<Speaker>, onEvent: @escaping @Sendable (CaptionEvent) -> Void) async throws {
        if failStart { throw CaptionEngineError.captureFailed("fake") }
        self.onEvent = onEvent
    }

    func setSource(_ speaker: Speaker, enabled: Bool) async {}
    func requestCommit(_ speaker: Speaker) async {}
    func setPaused(_ paused: Bool) async { pausedCalls.append(paused) }
    func stop() async {}
}

/// Self-test for the `CaptionStore` to `MeetingRecorder` wiring: a meeting
/// is saved to disk incrementally while capture runs, an empty meeting is
/// discarded, a failed capture start leaves no folder behind, and a rename
/// after Stop keeps the meeting.
@MainActor
enum CaptionStoreSelfTest {
    static func run() -> Bool {
        var passed = true

        func report(_ name: String, _ detail: String?) {
            if let detail {
                print("FAIL \(name): \(detail)")
                passed = false
            } else {
                print("PASS \(name)")
            }
        }

        report("a meeting is saved while it runs", savedWhileRunningCheck())
        report("an empty meeting is discarded", emptyMeetingCheck())
        report("a failed start discards the draft", failedStartCheck())
        report("rename after stop keeps the meeting", renameAfterStopCheck())
        report("pause, resume and stop", pauseCheck())
        report("saveAudio defaults to on and an explicit choice wins", saveAudioDefaultCheck())

        return passed
    }

    /// One check's world: a temp meetings root, a throwaway defaults suite,
    /// and a store wired to a fake engine and a fresh recorder.
    private struct Fixture {
        let root: URL
        let suiteName: String
        let defaults: UserDefaults
        let engine: CaptionStoreTestEngine
        let recorder: MeetingRecorder
        let store: CaptionStore
        /// Host-clock time just before `start()` runs; event times are
        /// expressed relative to it.
        let t0: HostSeconds
    }

    private static func makeFixture() -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CaptionStoreSelfTest-\(UUID())", isDirectory: true)
        let suiteName = "CaptionStoreSelfTest-\(UUID())"
        let defaults = UserDefaults(suiteName: suiteName)!
        let engine = CaptionStoreTestEngine()
        let recorder = MeetingRecorder(root: root)
        let store = CaptionStore(
            engine: engine,
            resolver: ChannelSpeakerResolver(),
            defaults: defaults,
            recorder: recorder
        )
        return Fixture(
            root: root,
            suiteName: suiteName,
            defaults: defaults,
            engine: engine,
            recorder: recorder,
            store: store,
            t0: HostClock.now()
        )
    }

    private static func cleanUp(_ fixture: Fixture) {
        try? FileManager.default.removeItem(at: fixture.root)
        fixture.defaults.removePersistentDomain(forName: fixture.suiteName)
    }

    /// Runs `body` as a main-actor task and spins the main run loop until it
    /// returns or a 5 s deadline passes: the main-actor work the body awaits
    /// (the store's event task, task continuations) is drained by that run
    /// loop. A semaphore would deadlock here; the run loop does not.
    private static func drive(_ body: @escaping @MainActor () async -> String?) -> String? {
        var failure: String?
        var done = false
        Task { @MainActor in
            failure = await body()
            done = true
        }
        let deadline = Date().addingTimeInterval(5)
        while !done && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return done ? failure : "the main-actor check did not finish within 5 s"
    }

    /// Starts capture, emits one commit and one gap at `t0`-relative times,
    /// and yields until the store has handled both. Returns a failure detail
    /// or nil.
    private static func startAndEmitOneExchange(_ fixture: Fixture) async -> String? {
        await fixture.store.start()
        guard fixture.store.status == .running else { return "status \(fixture.store.status) after start" }
        guard let emit = fixture.engine.onEvent else { return "the engine has no event callback" }

        let t0 = fixture.t0
        emit(.commit(.them, "hello", SegmentTime(start: t0 + 1, end: t0 + 2)))
        emit(.gap(SegmentTime(start: t0 + 3, end: t0 + 5)))

        // The events are consumed by the store's own main-actor task; yield
        // to it until both have been handled.
        let deadline = Date().addingTimeInterval(2)
        while (fixture.store.transcript.turns.isEmpty || fixture.store.transcript.gaps.isEmpty)
            && Date() < deadline {
            await Task.yield()
        }
        if fixture.store.transcript.turns.isEmpty { return "the commit was never handled" }
        if fixture.store.transcript.gaps.isEmpty { return "the gap was never handled" }
        return nil
    }

    /// Check 1: start, one commit and one gap, stop. Both lines are on disk
    /// before Stop (the save is incremental), and the ended meta describes
    /// the meeting and its participants.
    private static func savedWhileRunningCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }

        return drive {
            if let failure = await startAndEmitOneExchange(fixture) { return failure }

            guard let folder = fixture.recorder.folder else { return "recorder.folder is nil" }
            let lines = MeetingStorage.readLines(in: folder)
            if lines.count != 2 { return "expected 2 lines before stop, got \(lines.count)" }
            guard case let .segment(segment) = lines[0] else { return "line 0 is not a segment" }
            if !(0...10).contains(segment.t) { return "segment t \(segment.t) is not within 0...10 s" }
            if abs(segment.d - 1.0) > 0.01 { return "segment d \(segment.d) is not 1.0" }
            guard case let .gap(gap) = lines[1] else { return "line 1 is not a gap" }
            if !(0...10).contains(gap.gap) { return "gap offset \(gap.gap) is not within 0...10 s" }
            if abs(gap.d - 2.0) > 0.01 { return "gap d \(gap.d) is not 2.0" }

            await fixture.store.stop()
            if fixture.store.status != .stopped { return "status \(fixture.store.status) after stop" }

            guard let meta = MeetingStorage.readMeta(in: folder) else { return "meta.json does not decode after stop" }
            if meta.endedAt == nil { return "meta.endedAt is nil" }
            if !meta.participants.contains(where: { $0.id == ParticipantIDs.you }) {
                return "participants \(meta.participants.map(\.id)) do not include you"
            }
            if fixture.store.lastMeeting == nil { return "lastMeeting is nil after stop" }
            if fixture.store.lastMeeting?.endedAt == nil { return "lastMeeting.endedAt is nil" }
            if let error = fixture.store.recorderError { return "recorderError \(error)" }
            return nil
        }
    }

    /// Check 2: start then stop with no events; the empty draft folder is
    /// removed and no meeting is published.
    private static func emptyMeetingCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }

        return drive {
            await fixture.store.start()
            guard fixture.store.status == .running else { return "status \(fixture.store.status) after start" }

            await fixture.store.stop()
            if fixture.store.status != .stopped { return "status \(fixture.store.status) after stop" }

            guard let folder = fixture.recorder.folder else { return "recorder.folder is nil" }
            if FileManager.default.fileExists(atPath: folder.path) {
                return "the empty meeting folder \(folder.lastPathComponent) still exists"
            }
            if fixture.store.lastMeeting != nil { return "lastMeeting is not nil" }
            return nil
        }
    }

    /// Check 3: the engine fails to start; the just-created draft folder is
    /// removed and nothing is left in the meetings root.
    private static func failedStartCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }
        fixture.engine.failStart = true

        return drive {
            await fixture.store.start()
            guard case .failed = fixture.store.status else {
                return "status \(fixture.store.status) after a failed start"
            }
            let leftovers = (try? FileManager.default.contentsOfDirectory(
                at: fixture.root, includingPropertiesForKeys: nil)) ?? []
            if !leftovers.isEmpty {
                return "the meetings root still contains \(leftovers.map(\.lastPathComponent))"
            }
            if fixture.store.lastMeeting != nil { return "lastMeeting is not nil" }
            return nil
        }
    }

    /// Check 4: after a saved meeting, `renameLastMeeting` rewrites the meta
    /// on disk with the new title and kept = true.
    private static func renameAfterStopCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }

        return drive {
            if let failure = await startAndEmitOneExchange(fixture) { return failure }
            await fixture.store.stop()
            if fixture.store.status != .stopped { return "status \(fixture.store.status) after stop" }

            fixture.store.renameLastMeeting("Standup")

            guard let folder = fixture.recorder.folder else { return "recorder.folder is nil" }
            guard let meta = MeetingStorage.readMeta(in: folder) else { return "meta.json does not decode after rename" }
            if meta.title != "Standup" { return "meta title \(meta.title)" }
            if !meta.kept { return "meta kept is false" }
            if fixture.store.lastMeeting?.title != "Standup" {
                return "lastMeeting title \(fixture.store.lastMeeting?.title ?? "nil")"
            }
            return nil
        }
    }

    /// Check 5: start re-shows a hidden overlay; pause and resume reach the
    /// engine; stop clears the paused flag.
    private static func pauseCheck() -> String? {
        let fixture = makeFixture()
        defer { cleanUp(fixture) }
        let store = fixture.store

        return drive {
            store.overlayVisible = false
            await store.start()
            if !store.overlayVisible { return "start left the overlay hidden" }
            store.togglePause()
            if !store.isPaused { return "not paused after togglePause" }
            store.togglePause()
            if store.isPaused { return "still paused after second togglePause" }
            store.togglePause()
            let deadline = Date().addingTimeInterval(2)
            while fixture.engine.pausedCalls.count < 3 && Date() < deadline { await Task.yield() }
            if fixture.engine.pausedCalls != [true, false, true] {
                return "engine saw \(fixture.engine.pausedCalls)"
            }
            await store.stop()
            if store.isPaused { return "still paused after stop" }
            store.togglePause()
            if store.isPaused { return "paused while stopped" }
            return nil
        }
    }

    /// Check 6: `saveAudio` is on for a fresh defaults suite, and a value the
    /// user already set explicitly is not overridden by the registered default.
    private static func saveAudioDefaultCheck() -> String? {
        let fresh = makeFixture()
        defer { cleanUp(fresh) }
        if !fresh.store.saveAudio { return "a fresh suite starts with saveAudio off" }

        let chosen = makeFixture()
        defer { cleanUp(chosen) }
        chosen.defaults.set(false, forKey: "meeting.saveAudio")
        let reread = CaptionStore(
            engine: chosen.engine,
            resolver: ChannelSpeakerResolver(),
            defaults: chosen.defaults,
            recorder: chosen.recorder
        )
        if reread.saveAudio { return "an explicit false was overridden by the default" }
        return nil
    }
}
