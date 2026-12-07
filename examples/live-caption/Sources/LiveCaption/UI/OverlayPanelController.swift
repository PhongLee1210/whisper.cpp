import AppKit
import Combine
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

    override var canBecomeKey: Bool { ui.isSearching }

    override func cancelOperation(_ sender: Any?) {
        ui.isSearching = false
    }
}

@MainActor
final class OverlayPanelController: NSObject, ObservableObject {
    private enum Metrics {
        static let logWidth: CGFloat = 400
        static let compactWidth: CGFloat = 460
        static let logDefaultHeight: CGFloat = 560
        static let minLogHeight: CGFloat = 220
        static let screenMargin: CGFloat = 48
        static let compactScreenFraction: CGFloat = 0.4
        static let compactBottomOffset: CGFloat = 96
        static let logScreenInset: CGFloat = 24
    }

    private let store: CaptionStore
    private let panel: CaptionPanel
    private let hostingView: OverlayHostingView<SpeakerOverlayRoot>
    private let interactionView: OverlayInteractionView
    private var logHeight: CGFloat
    private var logOrigin: CGPoint?
    private var compactOrigin: CGPoint?
    private var contentHeight: CGFloat = 48
    private var shrinkTask: Task<Void, Never>?
    private static let shrinkDelay: Duration = .milliseconds(1200)

    private static let logOriginKey = "overlay.log.origin"
    private static let logHeightKey = "overlay.log.height"
    private static let compactOriginKey = "overlay.compact.origin"

    init(store: CaptionStore) {
        self.store = store
        let defaults = UserDefaults.standard

        let savedLogHeight = defaults.double(forKey: Self.logHeightKey)
        self.logHeight = savedLogHeight > 0 ? CGFloat(savedLogHeight) : Metrics.logDefaultHeight
        self.logOrigin = defaults.string(forKey: Self.logOriginKey).flatMap { NSPointFromString($0) }
        self.compactOrigin = defaults.string(forKey: Self.compactOriginKey).flatMap { NSPointFromString($0) }

        let hosting = OverlayHostingView(rootView: SpeakerOverlayRoot(store: store))
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.sizingOptions = []
        self.hostingView = hosting
        let interaction = OverlayInteractionView(content: hosting)
        self.interactionView = interaction

        let panel = CaptionPanel(
            contentRect: NSRect(x: 0, y: 0, width: Metrics.logWidth, height: Metrics.logDefaultHeight),
            ui: store.ui
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = interaction
        self.panel = panel

        super.init()

        hosting.rootView = SpeakerOverlayRoot(
            store: store,
            onDragRect: { [weak self] rect in self?.dragRectChanged(rect) },
            onContentHeight: { [weak self] height in
                Task { @MainActor [weak self] in self?.contentHeightChanged(height) }
            }
        )

        panel.isMovableByWindowBackground = false
        interaction.onResizeHeight = { [weak self] height, keepTopEdge in
            self?.userResizedHeight(to: height, keepTopEdge: keepTopEdge)
        }
        interaction.onResizeEnded = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(Double(self.logHeight), forKey: Self.logHeightKey)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidMove(_:)),
            name: NSWindow.didMoveNotification,
            object: panel
        )
        update()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = store.isRunning
            _ = store.status
            _ = store.overlayVisible
            _ = store.overlayLocked
            _ = store.enabledSources
            _ = store.ui.mode
            _ = store.ui.isSearching
            _ = store.transcript.turns.count
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.update()
                self.observe()
            }
        }
    }

    private func update() {
        panel.ignoresMouseEvents = store.overlayLocked
        interactionView.isInteractive = !store.overlayLocked

        guard shouldShowPanel else {
            panel.orderOut(nil)
            return
        }

        applyModeGeometry()
        panel.orderFrontRegardless()
        updateSearchKey()
    }

    private var shouldShowPanel: Bool {
        guard store.overlayVisible else { return false }
        if store.isRunning { return true }
        switch store.status {
        case .stopping, .stopped:
            return store.ui.mode == .log && !store.transcript.turns.isEmpty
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

    private func applyModeGeometry() {
        switch store.ui.mode {
        case .log:
            interactionView.allowedEdges = [.top, .bottom]
            interactionView.heightRange = logHeightRange
            apply(NSSize(width: Metrics.logWidth, height: clampedLogHeight))
            positionPanel()
        case .compact:
            interactionView.allowedEdges = []
            resizeCompact()
            positionPanel()
        }
    }

    private func dragRectChanged(_ frame: CGRect) {
        guard !frame.isEmpty else {
            interactionView.dragRect = .zero
            return
        }
        interactionView.dragRect = interactionView.convert(frame, from: hostingView)
    }

    private func contentHeightChanged(_ height: CGFloat) {
        let rounded = ceil(height)
        guard rounded != contentHeight else { return }
        contentHeight = rounded
        guard panel.isVisible, store.ui.mode == .compact else { return }
        resizeCompact()
    }

    private var logHeightRange: ClosedRange<CGFloat> {
        let available = (targetScreen()?.visibleFrame.height ?? 800) - Metrics.screenMargin
        return Metrics.minLogHeight...max(Metrics.minLogHeight, available)
    }

    private var clampedLogHeight: CGFloat {
        min(max(logHeight, logHeightRange.lowerBound), logHeightRange.upperBound)
    }

    private func resizeCompact() {
        let visible = targetScreen()?.visibleFrame
        let maxHeight = (visible?.height ?? 800) * Metrics.compactScreenFraction
        let height = min(contentHeight, maxHeight)
        let size = NSSize(width: Metrics.compactWidth, height: height)

        let current = panel.frame.size
        if height < current.height, current.width == Metrics.compactWidth {
            scheduleShrink()
            return
        }
        shrinkTask?.cancel()
        apply(size)
    }

    private func userResizedHeight(to height: CGFloat, keepTopEdge: Bool) {
        let clamped = min(max(height, logHeightRange.lowerBound), logHeightRange.upperBound)
        logHeight = clamped
        let frame = panel.frame
        guard frame.height != clamped else { return }
        let y = keepTopEdge ? frame.maxY - clamped : frame.minY
        panel.setFrame(NSRect(x: frame.minX, y: y, width: frame.width, height: clamped), display: true)
    }

    private func scheduleShrink() {
        guard shrinkTask == nil else { return }
        shrinkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.shrinkDelay)
            guard let self, !Task.isCancelled else { return }
            self.shrinkTask = nil
            let height = min(self.contentHeight, self.panel.frame.height)
            self.apply(NSSize(width: self.panel.frame.width, height: height))
        }
    }

    private func apply(_ size: NSSize) {
        shrinkTask?.cancel()
        shrinkTask = nil
        guard panel.frame.size != size else { return }
        let origin = panel.frame.origin
        panel.setContentSize(size)
        panel.setFrameOrigin(origin)
    }

    private func positionPanel() {
        let size = panel.frame.size
        guard let screen = targetScreen() else { return }
        let visible = screen.visibleFrame

        let origin: CGPoint
        switch store.ui.mode {
        case .log:
            if let saved = logOrigin, visible.contains(saved) {
                origin = saved
            } else {
                origin = CGPoint(
                    x: visible.maxX - Metrics.logWidth - Metrics.logScreenInset,
                    y: visible.maxY - size.height - Metrics.logScreenInset
                )
            }
        case .compact:
            if let saved = compactOrigin, visible.contains(saved) {
                origin = saved
            } else {
                origin = CGPoint(
                    x: visible.midX - Metrics.compactWidth / 2,
                    y: visible.minY + Metrics.compactBottomOffset
                )
            }
        }

        if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
        }
    }

    private func targetScreen() -> NSScreen? {
        let anchor: CGPoint
        switch store.ui.mode {
        case .log:
            anchor = logOrigin ?? panel.frame.origin
        case .compact:
            anchor = compactOrigin ?? panel.frame.origin
        }
        if let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(anchor) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    @objc private func panelDidMove(_ notification: Notification) {
        let origin = panel.frame.origin
        switch store.ui.mode {
        case .log:
            logOrigin = origin
            UserDefaults.standard.set(NSStringFromPoint(origin), forKey: Self.logOriginKey)
        case .compact:
            compactOrigin = origin
            UserDefaults.standard.set(NSStringFromPoint(origin), forKey: Self.compactOriginKey)
        }
    }
}
