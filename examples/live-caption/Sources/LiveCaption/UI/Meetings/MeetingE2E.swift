import AppKit
import SwiftUI

/// `--e2e-meeting <wav> <dir>`: the whole saved-meeting path on a recorded file,
/// with no permissions and nothing written outside `<dir>`:
///
///     wav ─► FileAudioSource ─► LiveCaptionEngine ─► CaptionStore ─► MeetingRecorder
///                                                                       │ <dir>/Meetings/<id>/
///     MeetingsView ◄─ MeetingsModel ◄─ MeetingLibrary ◄─────────────────┘ meta.json + segments.jsonl
///
/// Renders the Meetings window (title bar and toolbar included) while recording
/// and after Stop, the popover's saved row, and the meeting as Markdown; then
/// checks the record on disk and prints `E2E PASS` or `E2E FAIL: …`.
@MainActor
enum MeetingE2E {
    static func run(wav: String, dir: String) async {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: dir).appendingPathComponent("Meetings", isDirectory: true)
        try? fileManager.removeItem(at: root)
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let samples: [Float]
        do { samples = try FileTranscriptionCLI.readSamples(path: wav) } catch {
            finish("cannot read \(wav): \(error)")
        }
        let finished = FinishedSignal()
        let engine = LiveCaptionEngine(sourceFactory: { onSample, onFailure in
            // Host-clock stamps, as live capture uses, so saved offsets start at 0.
            FileAudioSource(samples: samples, speed: 1, timeOrigin: HostClock.now(), onSample: onSample, onFailure: onFailure,
                            onFinished: { finished.signal() })
        })
        let suite = "lc-e2e-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CaptionStore(engine: engine, defaults: defaults, recorder: MeetingRecorder(root: root))
        store.meEnabled = false  // the file feeds the system-audio channel only
        store.overlayVisible = false
        let library = MeetingLibrary(root: root)
        let model = MeetingsModel(
            library: library,
            currentMeetingId: { store.recorder.isRecording ? store.recorder.meta?.id : nil },
            defaults: defaults
        )

        await store.start()
        guard store.isRunning, let currentId = store.recorder.meta?.id else {
            finish("capture did not start: \(store.status)")
        }
        print("recording \(currentId) (\(samples.count / EngineConfig.sampleRate) s of audio, 1x speed)")

        // Mid-meeting: the live recording pinned in the Meetings window.
        try? await Task.sleep(for: .seconds(60))
        model.refresh()
        model.select(currentId)
        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings-recording.png")
        let linesWhileRunning = MeetingStorage.readLines(in: library.folder(for: currentId)).count

        await finished.wait()
        await store.stop()
        guard let saved = store.lastMeeting else { finish("no meeting saved after Stop") }

        Snapshot.png(
            ControlPopoverView(store: store, notes: Snapshot.snapshotNotes(), playbooks: Snapshot.snapshotPlaybooks()),
            NSSize(width: DesignTokens.Popover.width, height: 300), "\(dir)/popover-saved.png"
        )

        model.refresh()
        model.select(saved.id)
        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings.png")
        if let markdown = model.markdown() {
            try? markdown.write(toFile: "\(dir)/meeting.md", atomically: true, encoding: .utf8)
        }

        // The record on disk, read back cold.
        let folder = library.folder(for: saved.id)
        let lines = MeetingStorage.readLines(in: folder)
        guard let meta = MeetingStorage.readMeta(in: folder) else { finish("meta.json unreadable") }
        let segments = lines.filter { if case .segment = $0 { return true } else { return false } }.count
        print("saved \(folder.path)")
        print("lines: \(linesWhileRunning) at 60 s (before Stop), \(lines.count) at end (\(segments) segments)")
        print("meta: title=\"\(meta.title)\" ended=\(meta.endedAt != nil) kept=\(meta.kept) interrupted=\(meta.interrupted)")
        if library.meetings.count != 1 { finish("expected 1 meeting in the library, found \(library.meetings.count)") }
        if linesWhileRunning == 0 { finish("nothing was on disk while recording") }
        if segments == 0 || meta.endedAt == nil || meta.interrupted { finish("incomplete record") }
        if model.transcript?.turns.isEmpty ?? true { finish("the Meetings window loaded no turns") }
        finish(nil)
    }

    private static func finish(_ failure: String?) -> Never {
        print(failure.map { "E2E FAIL: \($0)" } ?? "E2E PASS")
        fflush(stdout)
        exit(failure == nil ? 0 : 1)
    }
}
