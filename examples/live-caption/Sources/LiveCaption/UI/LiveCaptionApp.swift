import AppKit
import SwiftUI

struct LiveCaptionApp: App {
    private let store: CaptionStore
    private let overlayController: OverlayPanelController
    private let coachController: CoachPanelController
    private let meetings: MeetingsModel

    init() {
        let store = CaptionStore(engine: LiveCaptionEngine())
        self.store = store
        overlayController = OverlayPanelController(store: store)
        coachController = CoachPanelController(coach: CoachState(transcript: store.transcript))
        // Recover interrupted meetings and purge old drafts before any capture
        // starts, so the new recording is never touched.
        let library = MeetingLibrary()
        library.runLaunchTasks()
        meetings = MeetingsModel(
            library: library,
            currentMeetingId: { store.recorder.isRecording ? store.recorder.meta?.id : nil }
        )
        if CommandLine.arguments.contains("--autostart") {
            Task { await store.start() }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            ControlPopoverView(store: store)
        } label: {
            Label(
                "Live Caption",
                systemImage: store.isRunning ? "captions.bubble.fill" : "captions.bubble"
            )
            .accessibilityLabel(store.isRunning ? "Live Caption, running" : "Live Caption, not running")
        }
        .menuBarExtraStyle(.window)

        Window("Meetings", id: "meetings") {
            MeetingsView(model: meetings, store: store)
        }
        .defaultSize(width: 900, height: 560)
    }
}
