import AppKit
import Observation
import SwiftUI

struct LiveCaptionApp: App {
    private let store: CaptionStore
    private let overlayController: OverlayPanelController
    /// The reply coach: its card is the overlay window's coach drawer now;
    /// ⌃⌥K toggles the drawer (and shows the window if hidden).
    private let coach: CoachState
    private var coachHotKey: GlobalHotKey?
    /// The current meeting note and its agenda, shared by the coach, the note
    /// window and the recap.
    private let notes: NoteStore
    private let agenda: AgendaTracker
    /// Playbooks resolved once at launch; the note's `playbook:` line picks.
    private let playbookList: [Playbook]
    /// Retained on purpose: it drives the note/agenda attach on capture start.
    private let noteSession: NoteSessionController
    private let meetings: MeetingsModel
    /// Diarizes saved meetings after Stop and reruns interrupted jobs at
    /// launch; never while capture runs.
    private let diarization: DiarizationQueue

    init() {
        let store = CaptionStore(engine: LiveCaptionEngine())
        self.store = store
        notes = NoteStore()
        agenda = AgendaTracker()
        playbookList = PlaybookLibrary().all()
        let coach = CoachState(
            transcript: store.transcript,
            notes: notes,
            agenda: agenda,
            playbooks: PlaybookLibrary()
        )
        self.coach = coach
        // One coach toggle everywhere: ⌃⌥K, the header bubble, both flip the
        // drawer; opening refreshes the card (coach.toggle() semantics).
        let toggleCoach: @MainActor () -> Void = { [weak store, weak coach] in
            guard let store, let coach else { return }
            let opening = !store.ui.showsCoach
            store.ui.showsCoach = opening
            if opening { coach.refresh() }
            store.overlayVisible = true
        }
        overlayController = OverlayPanelController(store: store, coach: coach, onToggleCoach: toggleCoach)
        let hotKey = GlobalHotKey.coach
        coachHotKey = GlobalHotKey(keyCode: hotKey.keyCode, modifiers: hotKey.modifiers, action: toggleCoach)
        // Recover interrupted meetings and purge old drafts before any capture
        // starts, so the new recording is never touched.
        let library = MeetingLibrary()
        library.runLaunchTasks()
        // Speaker separation: diarize each saved meeting in the background,
        // one at a time, never while capture runs. A crash mid-job leaves
        // `running` on disk and is rerun by `resumeInterrupted()` here.
        let diarizationQueue = DiarizationQueue(
            diarizer: OfflineDiarizer(),
            library: library,
            isCapturing: { store.isRunning }
        )
        let meetingsModel = MeetingsModel(
            library: library,
            currentMeetingId: { store.recorder.isRecording ? store.recorder.meta?.id : nil }
        )
        diarizationQueue.onDiarized = { [weak meetingsModel] id in
            meetingsModel?.diarizationDidChange(id: id)
        }
        store.onMeetingSaved = { [diarizationQueue] id in
            diarizationQueue.enqueue(id: id)
        }
        diarizationQueue.resumeInterrupted()
        meetings = meetingsModel
        diarization = diarizationQueue
        // Any other quit (Dock, logout) skips shutdown(); still close the
        // audio files so the m4a stays playable. Meta is recovered on launch.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { store.finishAudioForTermination() }
        }
        noteSession = NoteSessionController(store: store, notes: notes, agenda: agenda)
        if CommandLine.arguments.contains("--autostart") {
            Task { await store.start() }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            ControlPopoverView(store: store, notes: notes, playbooks: playbookList)
        } label: {
            Label(
                "Live Caption",
                systemImage: store.isRunning ? "captions.bubble.fill" : "captions.bubble"
            )
            .accessibilityLabel(store.isRunning ? "Live Caption, running" : "Live Caption, not running")
        }
        .menuBarExtraStyle(.window)

        Window("Meeting note", id: "note") {
            NoteWindowView(notes: notes, playbooks: playbookList)
        }
        .defaultSize(width: 540, height: 620)

        Window("Meetings", id: "meetings") {
            MeetingsView(model: meetings, store: store)
        }
        .defaultSize(width: 900, height: 560)
    }
}

/// When captions start, the note is attached to the meeting folder (written
/// as `note.md` and kept in sync) and the agenda is rebuilt from the note's
/// items. When captions stop, the agenda is saved and both detach; the note
/// draft itself stays for the next meeting.
@MainActor
private final class NoteSessionController {
    private let store: CaptionStore
    private let notes: NoteStore
    private let agenda: AgendaTracker

    init(store: CaptionStore, notes: NoteStore, agenda: AgendaTracker) {
        self.store = store
        self.notes = notes
        self.agenda = agenda
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = store.isRunning
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.sync()
                self?.observe()
            }
        }
    }

    private func sync() {
        if store.isRunning, let folder = store.recorder.folder {
            let note = notes.parsed
            agenda.reset(items: note.items, sessionStart: store.transcript.sessionStart)
            agenda.attach(to: folder)
            notes.attach(to: folder)
        } else if !store.isRunning {
            agenda.save()
            agenda.detach()
            notes.detach()
        }
    }
}
