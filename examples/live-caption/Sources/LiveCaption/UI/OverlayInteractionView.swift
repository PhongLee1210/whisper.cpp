import AppKit

@MainActor
final class OverlayInteractionView: NSView {
    enum Zone: Equatable {
        case drag
        case resize(NSCursor.FrameResizePosition)
        case content
    }

    struct Edges: OptionSet {
        let rawValue: UInt8
        static let left = Edges(rawValue: 1 << 0)
        static let right = Edges(rawValue: 1 << 1)
        static let top = Edges(rawValue: 1 << 2)
        static let bottom = Edges(rawValue: 1 << 3)
    }

    static let edgeWidth: CGFloat = 6

    var isInteractive = false {
        didSet {
            guard isInteractive != oldValue else { return }
            if !isInteractive {
                operation = nil
                restoreDefaultCursor()
            }
        }
    }

    var allowedEdges: Edges = []
    var widthRange: ClosedRange<CGFloat> = 240...420
    var heightRange: ClosedRange<CGFloat> = 220...560
    var dragRect: CGRect = .zero

    var onResize: ((CGFloat, _ keepRightEdge: Bool) -> Void)?
    var onResizeHeight: ((CGFloat, _ keepTopEdge: Bool) -> Void)?
    var onResizeEnded: (() -> Void)?

    private enum Operation {
        case move(startMouse: NSPoint, startOrigin: NSPoint)
        case resizeWidth(position: NSCursor.FrameResizePosition, startMouse: NSPoint, startWidth: CGFloat)
        case resizeHeight(position: NSCursor.FrameResizePosition, startMouse: NSPoint, startHeight: CGFloat)
    }

    private var operation: Operation?
    private var trackingArea: NSTrackingArea?
    private var cursorIsCustom = false

    init(content: NSView) {
        super.init(frame: .zero)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractive else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if zone(at: local) == .content { return super.hitTest(point) }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func zone(at point: NSPoint) -> Zone {
        if let edge = resizeEdge(at: point) { return .resize(edge) }
        if !dragRect.isEmpty, dragRect.contains(point) { return .drag }
        return .content
    }

    private func resizeEdge(at point: NSPoint) -> NSCursor.FrameResizePosition? {
        if allowedEdges.contains(.left), point.x <= Self.edgeWidth { return .left }
        if allowedEdges.contains(.right), point.x >= bounds.width - Self.edgeWidth { return .right }
        if allowedEdges.contains(.top), point.y >= bounds.height - Self.edgeWidth { return .top }
        if allowedEdges.contains(.bottom), point.y <= Self.edgeWidth { return .bottom }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        updateHoverCursor(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        updateHoverCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard operation == nil else { return }
        restoreDefaultCursor()
    }

    private func updateHoverCursor(for event: NSEvent) {
        guard isInteractive, operation == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else {
            restoreDefaultCursor()
            return
        }
        setCursor(cursor(for: zone(at: point)))
    }

    private func cursor(for zone: Zone) -> NSCursor {
        switch zone {
        case .content:
            return .arrow
        case .drag:
            return .openHand
        case let .resize(position):
            return NSCursor.frameResize(position: position, directions: allowedDirections(for: position))
        }
    }

    private func allowedDirections(for position: NSCursor.FrameResizePosition) -> NSCursor.FrameResizeDirection.Set {
        switch position {
        case .left, .right:
            let width = window?.frame.width ?? bounds.width
            if width <= widthRange.lowerBound + 0.5 { return .outward }
            if width >= widthRange.upperBound - 0.5 { return .inward }
        case .top, .bottom:
            let height = window?.frame.height ?? bounds.height
            if height <= heightRange.lowerBound + 0.5 { return .outward }
            if height >= heightRange.upperBound - 0.5 { return .inward }
        default:
            break
        }
        return .all
    }

    private func setCursor(_ cursor: NSCursor) {
        if NSCursor.current != cursor { cursor.set() }
        cursorIsCustom = true
    }

    private func restoreDefaultCursor() {
        guard cursorIsCustom else { return }
        NSCursor.arrow.set()
        cursorIsCustom = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive, let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let mouse = NSEvent.mouseLocation

        switch zone(at: point) {
        case .content:
            break
        case .drag:
            operation = .move(startMouse: mouse, startOrigin: window.frame.origin)
            setCursor(.closedHand)
        case let .resize(position):
            operation = resizeOperation(position: position, mouse: mouse, window: window)
        }
    }

    private func resizeOperation(
        position: NSCursor.FrameResizePosition,
        mouse: NSPoint,
        window: NSWindow
    ) -> Operation? {
        switch position {
        case .left, .right:
            return .resizeWidth(position: position, startMouse: mouse, startWidth: window.frame.width)
        case .top, .bottom:
            return .resizeHeight(position: position, startMouse: mouse, startHeight: window.frame.height)
        default:
            return nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractive, let window, let operation else { return }
        let mouse = NSEvent.mouseLocation

        switch operation {
        case let .move(startMouse, startOrigin):
            window.setFrameOrigin(NSPoint(
                x: startOrigin.x + mouse.x - startMouse.x,
                y: startOrigin.y + mouse.y - startMouse.y
            ))
        case let .resizeWidth(position, startMouse, startWidth):
            let delta = mouse.x - startMouse.x
            let isLeft = position == .left
            let proposed = isLeft ? startWidth - delta : startWidth + delta
            let width = min(max(proposed, widthRange.lowerBound), widthRange.upperBound)
            onResize?(width, isLeft)
            setCursor(cursor(for: .resize(position)))
        case let .resizeHeight(position, startMouse, startHeight):
            let delta = mouse.y - startMouse.y
            let isTop = position == .top
            let proposed = isTop ? startHeight + delta : startHeight - delta
            let height = min(max(proposed, heightRange.lowerBound), heightRange.upperBound)
            onResizeHeight?(height, !isTop)
            setCursor(cursor(for: .resize(position)))
        }
    }

    override func mouseUp(with event: NSEvent) {
        let ended = operation
        operation = nil
        if case .resizeWidth = ended { onResizeEnded?() }
        if case .resizeHeight = ended { onResizeEnded?() }

        let point = convert(event.locationInWindow, from: nil)
        if isInteractive, bounds.contains(point) {
            setCursor(cursor(for: zone(at: point)))
        } else {
            restoreDefaultCursor()
        }
    }
}
