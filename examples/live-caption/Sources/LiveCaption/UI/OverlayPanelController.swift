import AppKit
import Observation
import SwiftUI

final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class CaptionPanel: NSPanel {
    private let ui: OverlayUIState

    init(contentRect: NSRect, ui: OverlayUIState) {
        self.ui = ui
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Key only while the transcript search field is open, so typing there
    /// works without the panel stealing focus otherwise.
    override var canBecomeKey: Bool { ui.isSearching }

    override func cancelOperation(_ sender: Any?) {
        ui.isSearching = false
    }
}

/// Owns the one caption window. Geometry is `OverlayGeometry` with a single
/// saved position: the bottom-center anchor. Every state change (transcript,
/// coach, font size) re-derives the frame and grows or shrinks upward from
/// the anchor, so the live slot never moves on screen. The window is always
/// interactive; there is no lock.
@MainActor
final class OverlayPanelController: NSObject, ObservableObject {
    private let store: CaptionStore
    private let coach: CoachState
    private let panel: CaptionPanel
    private let hostingView: OverlayHostingView<SpeakerOverlayRoot>
    private let defaults: UserDefaults
    /// Bottom-center point the window is anchored to; the only saved position.
    private var anchor: CGPoint
    /// True while this controller itself moves/resizes the panel, so the
    /// move notification does not overwrite the anchor (clamping may shift
    /// the frame away from it temporarily).
    private var isApplyingFrame = false
    /// A smaller frame waits for the body's fade-out to finish; shrinking at
    /// once cut the fade off (the body was clipped mid-animation).
    private var pendingShrink: DispatchWorkItem?
    /// Matches the `.easeOut(duration: 0.2)` in `SpeakerOverlayRoot`.
    private static let collapseDelay: TimeInterval = 0.22

    private static let anchorKey = "overlay.anchor"

    init(
        store: CaptionStore, coach: CoachState, onToggleCoach: (() -> Void)? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.coach = coach
        self.defaults = defaults
        let saved = defaults.string(forKey: Self.anchorKey).flatMap { NSPointFromString($0) }
        let mainVisible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        self.anchor = saved ?? OverlayGeometry.defaultAnchor(visible: mainVisible)
        let visible = Self.screen(for: anchor)?.visibleFrame ?? mainVisible

        let hosting = OverlayHostingView(
            rootView: SpeakerOverlayRoot(store: store, coach: coach)
        )
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.sizingOptions = []
        self.hostingView = hosting

        let frame = OverlayGeometry.frame(
            state: store.ui,
            fontSize: CaptionAppearance.fontSize(in: defaults),
            anchor: anchor,
            visible: visible
        )
        let panel = CaptionPanel(contentRect: frame, ui: store.ui)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        self.panel = panel

        super.init()

        panel.isMovableByWindowBackground = false

        // Real callbacks once self exists: the header's coach toggle, and a
        // font-size change re-deriving the slot height.
        hostingView.rootView = SpeakerOverlayRoot(
            store: store,
            coach: coach,
            onToggleCoach: onToggleCoach,
            onFontSizeChanged: { [weak self] in self?.fontSizeChanged() }
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidMove(_:)),
            name: NSWindow.didMoveNotification,
            object: panel
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        update()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = store.isRunning
            _ = store.status
            _ = store.overlayVisible
            _ = store.enabledSources
            _ = store.ui.showsTranscript
            _ = store.ui.showsCoach
            _ = store.ui.isSearching
            _ = store.transcript.turns.count
            _ = store.transcript.live
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.update()
                self.observe()
            }
        }
    }

    private func update() {
        guard shouldShowPanel else {
            panel.orderOut(nil)
            return
        }

        applyFrame()
        panel.orderFrontRegardless()
        updateSearchKey()
    }

    /// Hidden unless capturing, or stopped with a transcript to review:
    /// after Stop the window stays in its current state until hidden.
    private var shouldShowPanel: Bool {
        guard store.overlayVisible else { return false }
        if store.isRunning { return true }
        switch store.status {
        case .stopping, .stopped:
            return !store.transcript.turns.isEmpty
        default:
            return false
        }
    }

    private func updateSearchKey() {
        if store.ui.isSearching {
            if panel.isVisible, !panel.isKeyWindow { panel.makeKey() }
        } else if panel.isKeyWindow {
            panel.resignKey()
        }
    }

    /// One frame path: re-derive the window frame from the current state,
    /// keeping the bottom-center anchor. Internal for `--overlay-probe`.
    /// A shrink (body hidden, slot emptied) is deferred by `collapseDelay`
    /// so the content can fade out inside the old frame first; the content
    /// is bottom-aligned, so the extra height above is just transparent.
    /// Growing and moving apply at once.
    func applyFrame(deferShrink: Bool = true) {
        let frame = targetFrame()
        guard panel.frame != frame else {
            pendingShrink?.cancel()
            pendingShrink = nil
            return
        }
        // A collapse in place: shorter, bottom edge unchanged. A move or a
        // re-clamp to another spot applies at once.
        let shrinking = frame.height < panel.frame.height - 0.5 && abs(panel.frame.minY - frame.minY) < 0.5
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if deferShrink, shrinking, !reduceMotion, panel.isVisible {
            guard pendingShrink == nil else { return } // already scheduled; it re-derives then
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingShrink = nil
                self.applyFrame(deferShrink: false)
            }
            pendingShrink = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.collapseDelay, execute: work)
            return
        }
        pendingShrink?.cancel()
        pendingShrink = nil
        isApplyingFrame = true
        panel.setFrame(frame, display: true)
        isApplyingFrame = false
    }

    private func targetFrame() -> NSRect {
        let visible = Self.screen(for: anchor)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return OverlayGeometry.frame(
            state: store.ui,
            fontSize: CaptionAppearance.fontSize(in: defaults),
            anchor: anchor,
            visible: visible,
            hasLiveContent: store.transcript.hasLiveContent
        )
    }

    /// The screen the anchor belongs to (full frame, else nearest); see
    /// `OverlayGeometry.screenIndex`. Never falls back to the main screen
    /// just because the anchor sits over the Dock or menu bar.
    private static func screen(for anchor: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return OverlayGeometry.screenIndex(for: anchor, frames: screens.map(\.frame)).map { screens[$0] }
            ?? NSScreen.main
    }

    /// Debug layout state for `--overlay-probe`; the app itself never reads it.
    var debugLayout: (panelFrame: NSRect, hostingFrame: NSRect, hostingFitting: NSSize) {
        (panel.frame, hostingView.frame, hostingView.fittingSize)
    }

    /// The appearance font size changed: the slot height depends on it.
    private func fontSizeChanged() {
        applyFrame()
    }

    /// A user drag moves the window; save where its bottom-center ended up.
    @objc private func panelDidMove(_ notification: Notification) {
        guard !isApplyingFrame, panel.isVisible else { return }
        anchor = OverlayGeometry.anchor(of: panel.frame)
        defaults.set(NSStringFromPoint(anchor), forKey: Self.anchorKey)
    }

    /// Screen changes (display added/removed, resolution) re-clamp the frame.
    @objc private func screenParametersChanged(_ notification: Notification) {
        guard panel.isVisible else { return }
        applyFrame(deferShrink: false)
    }
}
