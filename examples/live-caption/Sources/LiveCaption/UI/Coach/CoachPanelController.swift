import AppKit
import Observation
import SwiftUI

/// Hosting view that takes the panel's first click: without
/// acceptsFirstMouse, the first click on the non-activating panel only brings
/// it forward, and the chip or item press is lost.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Floating, non-activating panel for the reply coach. Shown and hidden by the hotkey;
/// never takes focus from the meeting app. Drag anywhere on the card to move it.
@MainActor
final class CoachPanelController {
    private let coach: CoachState
    private let panel: NSPanel
    private let hosting: ClickThroughHostingView<CoachCardView>
    private var hotKey: GlobalHotKey?
    private static let originKey = "coach.origin"

    init(coach: CoachState) {
        self.coach = coach
        let hotKeyLabel = GlobalHotKey.coach.label
        hosting = ClickThroughHostingView(rootView: CoachCardView(coach: coach, hotKeyLabel: hotKeyLabel))
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.sizingOptions = []

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: CoachCardView.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.contentView = hosting

        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                UserDefaults.standard.set(NSStringFromPoint(self.topLeft), forKey: Self.originKey)
            }
        }

        let key = GlobalHotKey.coach
        hotKey = GlobalHotKey(keyCode: key.keyCode, modifiers: key.modifiers) { [weak coach] in
            coach?.toggle()
        }
        observe()
    }

    private var topLeft: CGPoint {
        CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    private func observe() {
        withObservationTracking {
            _ = coach.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.update()
                self?.observe()
            }
        }
    }

    private func update() {
        guard coach.isVisible else {
            panel.orderOut(nil)
            return
        }
        let wasVisible = panel.isVisible
        let size = hosting.fittingSize
        let anchor = wasVisible ? topLeft : savedOrDefaultTopLeft(height: size.height)
        panel.setFrame(NSRect(x: anchor.x, y: anchor.y - size.height, width: size.width, height: size.height), display: true)
        if !wasVisible { panel.orderFrontRegardless() }
    }

    /// Last position if still on a screen, else top-right of the screen under the mouse.
    private func savedOrDefaultTopLeft(height: CGFloat) -> CGPoint {
        if let saved = UserDefaults.standard.string(forKey: Self.originKey).map(NSPointFromString),
           NSScreen.screens.contains(where: { $0.visibleFrame.contains(CGPoint(x: saved.x + 20, y: saved.y - 20)) }) {
            return saved
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: frame.maxX - CoachCardView.width - 24, y: frame.maxY - 24)
    }
}
