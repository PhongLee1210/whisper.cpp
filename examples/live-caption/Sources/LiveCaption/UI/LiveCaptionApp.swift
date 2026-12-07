import AppKit
import SwiftUI

struct LiveCaptionApp: App {
    private let store: CaptionStore
    private let overlayController: OverlayPanelController

    init() {
        let store = CaptionStore(engine: LiveCaptionEngine())
        self.store = store
        overlayController = OverlayPanelController(store: store)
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
    }
}
