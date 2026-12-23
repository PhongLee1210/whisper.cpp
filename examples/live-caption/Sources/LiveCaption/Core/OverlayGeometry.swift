import CoreGraphics
import Foundation

/// Pure geometry of the one-window overlay. The panel controller and the
/// SwiftUI root both size the window from these numbers, so:
/// - the bottom-center anchor is the only saved position, and every state
///   change grows or shrinks upward from it;
/// - the live slot keeps a fixed height per font size, so incoming words
///   never move a window edge.
///
/// The mock (`.claude/handoffs/live-caption-mockup/Main.dc.html`): 760 pt
/// window, 44 pt header, 330 pt body, live slot = 1 previous line + 2 live
/// lines, 6 pt gaps between the glass parts.
enum OverlayGeometry {
    static let defaultWidth: CGFloat = 760
    static let headerHeight: CGFloat = 44
    static let bodyHeight: CGFloat = 330
    /// Coach drawer width when it sits beside the transcript; it fills the
    /// window width when shown alone.
    static let coachWidth: CGFloat = 290
    /// Gap between the header, body and live-slot glass shapes.
    static let partSpacing: CGFloat = 6
    /// Transparent margin between the window edge and the glass parts, so
    /// Liquid Glass edge highlights never touch (and get clipped by) the
    /// window bounds.
    static let windowInset: CGFloat = 6
    /// The window never spans the last stretch of a narrow screen.
    static let widthMargin: CGFloat = 48
    /// Default anchor height above the bottom of the screen's visible frame.
    static let defaultBottomOffset: CGFloat = 96

    /// Live-slot metrics. The previous line (13 pt text) shows only in the bar
    /// state; the transcript carries older lines otherwise.
    static let slotPaddingTop: CGFloat = 10
    static let slotPaddingBottom: CGFloat = 12
    static let slotSpacing: CGFloat = 6
    static let previousLineHeight: CGFloat = 18
    /// Height of the slot with nothing to say yet: the listening icon row.
    static let emptySlotHeight: CGFloat = 38

    /// Line height of live caption text (24 pt at the mock's 17 pt font).
    static func lineHeight(fontSize: Double) -> CGFloat {
        ceil(CGFloat(fontSize) * 24 / 17)
    }

    /// Fixed height of the live slot for a font size: two live lines of text,
    /// plus the previous line when the transcript panel is hidden. With
    /// nothing to show yet it collapses to the icon row, and grows once (not
    /// per word) when the first caption lands.
    static func slotHeight(fontSize: Double, showsTranscript: Bool, hasLiveContent: Bool = true) -> CGFloat {
        guard hasLiveContent else { return emptySlotHeight }
        let live = 2 * lineHeight(fontSize: fontSize)
        let previous = showsTranscript ? 0 : previousLineHeight + slotSpacing
        return slotPaddingTop + previous + live + slotPaddingBottom
    }

    /// Window width for a screen: 760 pt, clamped to the visible width.
    static func width(visibleWidth: CGFloat) -> CGFloat {
        max(0, min(defaultWidth, visibleWidth - widthMargin))
    }

    /// Window size for a state: inset + header + spacing + optional body +
    /// spacing + live slot + inset. Every part and gap in the window's stack
    /// is accounted for, so the content always fits exactly.
    static func contentSize(
        showsTranscript: Bool,
        showsCoach: Bool,
        fontSize: Double,
        visibleWidth: CGFloat,
        hasLiveContent: Bool = true
    ) -> CGSize {
        let body = (showsTranscript || showsCoach) ? bodyHeight + partSpacing : 0
        let contentHeight = headerHeight + partSpacing + body
            + slotHeight(fontSize: fontSize, showsTranscript: showsTranscript, hasLiveContent: hasLiveContent)
        return CGSize(width: width(visibleWidth: visibleWidth), height: contentHeight + 2 * windowInset)
    }

    /// Window frame for a state: bottom edge pinned to `anchor.y` (AppKit y
    /// grows upward, so the origin is the bottom-left), then clamped fully
    /// inside `visible` so it never leaves the screen. A window larger than
    /// the visible frame keeps its bottom edge on screen.
    static func frame(
        showsTranscript: Bool,
        showsCoach: Bool,
        fontSize: Double,
        anchor: CGPoint,
        visible: CGRect,
        hasLiveContent: Bool = true
    ) -> CGRect {
        let size = contentSize(
            showsTranscript: showsTranscript,
            showsCoach: showsCoach,
            fontSize: fontSize,
            visibleWidth: visible.width,
            hasLiveContent: hasLiveContent
        )
        let maxX = visible.maxX - size.width
        let x = maxX >= visible.minX
            ? min(max(anchor.x - size.width / 2, visible.minX), maxX)
            : visible.minX
        let maxY = visible.maxY - size.height
        let y = maxY >= visible.minY
            ? min(max(anchor.y, visible.minY), maxY)
            : visible.minY
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// Index of the screen the anchor belongs to: the first whose full frame
    /// holds it, else the nearest one. Full frame, not visible frame: an
    /// anchor dropped over the Dock or menu bar must stay on its own screen
    /// (then `frame` clamps it into the visible area), never jump to main.
    static func screenIndex(for anchor: CGPoint, frames: [CGRect]) -> Int? {
        if let hit = frames.firstIndex(where: { $0.contains(anchor) }) { return hit }
        func distance(_ r: CGRect) -> CGFloat {
            let dx = max(r.minX - anchor.x, 0, anchor.x - r.maxX)
            let dy = max(r.minY - anchor.y, 0, anchor.y - r.maxY)
            return hypot(dx, dy)
        }
        return frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }

    /// Bottom-center point of a window frame — the saved position.
    static func anchor(of frame: CGRect) -> CGPoint {
        CGPoint(x: frame.midX, y: frame.minY)
    }

    /// First-launch anchor: bottom center of the visible frame, clear of the Dock.
    static func defaultAnchor(visible: CGRect) -> CGPoint {
        CGPoint(x: visible.midX, y: visible.minY + defaultBottomOffset)
    }

    /// Convenience: the frame for the current window state.
    @MainActor
    static func frame(
        state: OverlayUIState,
        fontSize: Double,
        anchor: CGPoint,
        visible: CGRect,
        hasLiveContent: Bool = true
    ) -> CGRect {
        frame(
            showsTranscript: state.showsTranscript,
            showsCoach: state.showsCoach,
            fontSize: fontSize,
            anchor: anchor,
            visible: visible,
            hasLiveContent: hasLiveContent
        )
    }
}
