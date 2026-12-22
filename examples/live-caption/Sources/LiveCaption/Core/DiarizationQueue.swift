import Foundation
import Observation

/// What the diarization queue runs. `OfflineDiarizer` conforms; self-tests
/// substitute a fake.
protocol Diarizing: Sendable {
    /// Voice turns over the audio file, seconds from its start.
    func diarize(audio url: URL, progress: (@Sendable (Int, Int) -> Void)?) async throws -> [VoiceTurn]
}

/// Runs offline diarization on saved meetings: one job at a time, at utility
/// priority, and never while capture runs.
///
/// * `enqueue(id:)` is called after Stop (via `CaptionStore.onMeetingSaved`)
///   and for every `pending`/`running` meeting at launch
///   (`resumeInterrupted()`; `running` means a crash mid-job).
/// * A job only starts when capture is quiet. Capture starting mid-job
///   cancels it back to `pending`, first in line to rerun after the next
///   Stop or launch. FluidAudio cannot interrupt Core ML mid-run, so the
///   abandoned run merely finishes in the background at utility priority
///   and its result is discarded; a rerun waits for it through the diarizer
///   actor.
/// * On success, `speakers.json` is written *before* the meta flips to
///   `done`, so a crash in between leaves `pending` and the job reruns.
///   `lastDiarized` is published for the UI to refresh.
/// * No retry loop: failures rerun at the next launch or by button.
@MainActor
@Observable
final class DiarizationQueue {
    /// Progress of the running job, keyed by meeting id.
    private(set) var progress: [String: (done: Int, total: Int)] = [:]
    /// Id of the last meeting that finished diarizing.
    private(set) var lastDiarized: String?
    /// The meeting being diarized right now, if any.
    private(set) var currentId: String?
    /// Ids waiting for a turn.
    private(set) var queued: [String] = []

    /// True while a job is running or waiting: the rerun button's off switch.
    var isWorking: Bool { currentId != nil || !queued.isEmpty }

    /// Called on the main actor right after a meeting finishes diarizing
    /// (after `lastDiarized` was set); the app refreshes the Meetings list.
    var onDiarized: (@MainActor (String) -> Void)?

    private let diarizer: any Diarizing
    private let library: MeetingLibrary
    private let isCapturing: @MainActor () -> Bool
    private let pollInterval: TimeInterval

    /// Identity of the active job; completions from cancelled runs do not
    /// match it and are discarded.
    @ObservationIgnored private var jobToken: UUID?
    @ObservationIgnored private var jobTask: Task<Void, Never>?
    @ObservationIgnored private var pumpTask: Task<Void, Never>?

    init(
        diarizer: any Diarizing,
        library: MeetingLibrary,
        isCapturing: @escaping @MainActor () -> Bool,
        pollInterval: TimeInterval = 0.25
    ) {
        self.diarizer = diarizer
        self.library = library
        self.isCapturing = isCapturing
        self.pollInterval = pollInterval
    }

    /// Queues one meeting for diarization. A meeting without `system.m4a`
    /// is marked `noAudio` and never queued. Safe to call repeatedly.
    func enqueue(id: String) {
        let audio = MeetingAudioRecorder.url(for: .them, in: library.folder(for: id))
        guard FileManager.default.fileExists(atPath: audio.path) else {
            setDiarization(id: id, .noAudio)
            return
        }
        guard currentId != id, !queued.contains(id) else { return }
        setDiarization(id: id, .pending)
        queued.append(id)
        ensurePump()
    }

    /// Requeues every meeting whose meta still says `pending` (never run) or
    /// `running` (crash mid-job). Called once at launch, after the library
    /// has scanned.
    func resumeInterrupted() {
        for meta in library.meetings
        where meta.diarization == .pending || meta.diarization == .running {
            enqueue(id: meta.id)
        }
    }

    // MARK: - Job lifecycle

    /// The single coordinator: while anything is queued or running, watches
    /// capture state — canceling a job that capture interrupts, starting the
    /// next job once quiet. Cheap (one main-actor wakeup per interval).
    private func ensurePump() {
        guard pumpTask == nil else { return }
        pumpTask = Task { @MainActor [weak self] in
            while let self, self.currentId != nil || !self.queued.isEmpty {
                if self.currentId != nil, self.isCapturing() {
                    self.cancelRunningJob()
                }
                if self.currentId == nil, !self.queued.isEmpty, !self.isCapturing() {
                    self.spawnNext()
                }
                try? await Task.sleep(for: .seconds(self.pollInterval))
            }
            self?.pumpTask = nil
        }
    }

    private func spawnNext() {
        guard jobTask == nil, currentId == nil, let id = queued.first else { return }
        queued.removeFirst()
        currentId = id
        progress[id] = (done: 0, total: 0)
        let token = UUID()
        jobToken = token
        setDiarization(id: id, .running)
        let audio = MeetingAudioRecorder.url(for: .them, in: library.folder(for: id))
        let diarizer = diarizer
        jobTask = Task.detached(priority: .utility) { [weak self] in
            let queue = self
            var turns: [VoiceTurn]?
            var failure: String?
            do {
                turns = try await diarizer.diarize(audio: audio) { done, total in
                    Task { @MainActor in
                        queue?.reportProgress(token: token, id: id, done: done, total: total)
                    }
                }
            } catch {
                failure = error.localizedDescription
            }
            await queue?.finish(token: token, id: id, turns: turns, failure: failure)
        }
    }

    private func reportProgress(token: UUID, id: String, done: Int, total: Int) {
        guard token == jobToken else { return }
        progress[id] = (done: done, total: total)
    }

    /// Applies a finished job; completions of cancelled (superseded) runs do
    /// not match the token and are dropped.
    private func finish(token: UUID, id: String, turns: [VoiceTurn]?, failure: String?) {
        guard token == jobToken else { return }
        jobToken = nil
        jobTask = nil
        currentId = nil
        progress[id] = nil
        if let turns {
            succeed(id: id, turns: turns)
        } else {
            fail(id: id, failure ?? "unknown error")
        }
    }

    /// Capture started mid-job: drop the job back to `pending`, first in
    /// line to rerun after Stop.
    private func cancelRunningJob() {
        guard let id = currentId, jobToken != nil else { return }
        jobTask?.cancel()
        jobTask = nil
        jobToken = nil
        currentId = nil
        progress[id] = nil
        setDiarization(id: id, .pending)
        queued.insert(id, at: 0)
    }

    private func succeed(id: String, turns: [VoiceTurn]) {
        do {
            try MeetingStorage.writeSpeakers(
                MeetingSpeakers(engine: Self.engine, ranAt: Date(), turns: turns),
                to: library.folder(for: id)
            )
        } catch {
            fail(id: id, "could not write speakers.json: \(error.localizedDescription)")
            return
        }
        // speakers.json first, meta second: a crash in between leaves
        // `pending` and the job reruns.
        setDiarization(id: id, .done)
        lastDiarized = id
        onDiarized?(id)
    }

    private func fail(id: String, _ message: String) {
        setDiarization(id: id, .failed)
        Log.diarization.error("diarization failed for \(id, privacy: .public): \(message, privacy: .public)")
    }

    private func setDiarization(id: String, _ state: DiarizationState) {
        let folder = library.folder(for: id)
        guard var meta = MeetingStorage.readMeta(in: folder), meta.diarization != state else { return }
        meta.diarization = state
        do {
            try library.save(meta)
        } catch {
            Log.diarization.error(
                "could not update meta of \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let engine = "fluidaudio-0.18.8-offline"
}
