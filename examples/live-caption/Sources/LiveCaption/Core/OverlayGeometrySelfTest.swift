import CoreGraphics
import Foundation

/// `--selftest` checks for the one-window overlay: anchor stability, screen
/// clamping, slot metrics and the Log/Compact mode migration.
@MainActor
enum OverlayGeometrySelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("the bottom-center anchor is kept through every state change", anchorCheck()),
            ("the frame stays inside a small screen", clampCheck()),
            ("window height accounts for every part and gap", stackHeightCheck()),
            ("the empty slot is compact and grows with content", emptySlotCheck()),
            ("slot height grows monotonically with font size", monotonicCheck()),
            ("width clamps to the visible screen", widthCheck()),
            ("legacy overlay.mode log migrates to a shown transcript", migrationLogCheck()),
            ("legacy overlay.mode compact migrates to the bar", migrationCompactCheck()),
            ("an explicit new key wins over the legacy mode", migrationNewKeyWinsCheck()),
            ("following live again clears the new-lines count", newLinesResetCheck()),
            ("an anchor over the Dock or off-screen keeps its own screen", screenIndexCheck()),
        ]
        var passed = true
        for check in checks {
            if let detail = check.detail {
                print("FAIL \(check.name): \(detail)")
                passed = false
            } else {
                print("PASS \(check.name)")
            }
        }
        return passed
    }

    private static let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private static let anchor = CGPoint(x: 620, y: 150)

    /// Every state's frame must sit on the same bottom-center point, and the
    /// bar must be the shortest state.
    private static func anchorCheck() -> String? {
        let states: [(Bool, Bool)] = [
            (false, false), (true, false), (false, true), (true, true),
        ]
        let barHeight = OverlayGeometry.contentSize(
            showsTranscript: false,
            showsCoach: false,
            fontSize: 16,
            visibleWidth: visible.width
        ).height
        for (transcript, coach) in states {
            let frame = OverlayGeometry.frame(
                showsTranscript: transcript,
                showsCoach: coach,
                fontSize: 16,
                anchor: anchor,
                visible: visible
            )
            if OverlayGeometry.anchor(of: frame) != anchor {
                return "state (\(transcript), \(coach)) anchor moved to \(OverlayGeometry.anchor(of: frame))"
            }
            if transcript || coach {
                if frame.height <= barHeight {
                    return "body state \(frame.height) not taller than bar \(barHeight)"
                }
            } else if frame.height != barHeight {
                return "bar height \(frame.height) != \(barHeight)"
            }
        }
        return nil
    }

    private static func clampCheck() -> String? {
        let small = CGRect(x: 0, y: 0, width: 600, height: 520)
        let corner = CGPoint(x: 10, y: 5)
        let frame = OverlayGeometry.frame(
            showsTranscript: true,
            showsCoach: false,
            fontSize: 16,
            anchor: corner,
            visible: small
        )
        guard small.contains(frame) else { return "frame \(frame) escapes visible \(small)" }
        if frame.width != 600 - OverlayGeometry.widthMargin {
            return "width \(frame.width) not clamped to \(600 - OverlayGeometry.widthMargin)"
        }
        return nil
    }

    /// Regression for the 6 pt bug: the window height must be the sum of
    /// every part, gap and inset the stack actually renders.
    private static func stackHeightCheck() -> String? {
        func expected(transcript: Bool, coach: Bool) -> CGFloat {
            let body = (transcript || coach) ? OverlayGeometry.bodyHeight + OverlayGeometry.partSpacing : 0
            return 2 * OverlayGeometry.windowInset
                + OverlayGeometry.headerHeight
                + OverlayGeometry.partSpacing
                + body
                + OverlayGeometry.slotHeight(fontSize: 16, showsTranscript: transcript)
        }
        for (t, c) in [(false, false), (true, false), (false, true), (true, true)] {
            let size = OverlayGeometry.contentSize(
                showsTranscript: t, showsCoach: c, fontSize: 16, visibleWidth: 1440
            )
            if size.height != expected(transcript: t, coach: c) {
                return "state (\(t),\(c)): \(size.height), expected \(expected(transcript: t, coach: c))"
            }
        }
        return nil
    }

    private static func emptySlotCheck() -> String? {
        let empty = OverlayGeometry.slotHeight(fontSize: 16, showsTranscript: false, hasLiveContent: false)
        if empty != OverlayGeometry.emptySlotHeight { return "empty slot \(empty) != \(OverlayGeometry.emptySlotHeight)" }
        let full = OverlayGeometry.slotHeight(fontSize: 16, showsTranscript: false, hasLiveContent: true)
        if empty >= full { return "empty slot \(empty) not compact next to \(full)" }
        let emptyWindow = OverlayGeometry.contentSize(
            showsTranscript: false, showsCoach: false, fontSize: 16, visibleWidth: 1440, hasLiveContent: false
        )
        let fullWindow = OverlayGeometry.contentSize(
            showsTranscript: false, showsCoach: false, fontSize: 16, visibleWidth: 1400
        )
        if emptyWindow.height >= fullWindow.height { return "empty window not shorter" }
        return nil
    }

    private static func monotonicCheck() -> String? {
        var previous: CGFloat = 0
        for size in stride(from: 14.0, through: 28.0, by: 1.0) {
            let height = OverlayGeometry.slotHeight(fontSize: size, showsTranscript: true)
            if height <= previous { return "slot height \(height) at \(size) pt did not grow" }
            previous = height
        }
        let bar = OverlayGeometry.slotHeight(fontSize: 16, showsTranscript: false)
        let log = OverlayGeometry.slotHeight(fontSize: 16, showsTranscript: true)
        if bar <= log { return "bar slot \(bar) should be taller than transcript slot \(log)" }
        return nil
    }

    private static func widthCheck() -> String? {
        if OverlayGeometry.width(visibleWidth: 2000) != OverlayGeometry.defaultWidth {
            return "wide screen did not get \(OverlayGeometry.defaultWidth)"
        }
        if OverlayGeometry.width(visibleWidth: 400) != 400 - OverlayGeometry.widthMargin {
            return "narrow screen did not clamp"
        }
        return nil
    }

    private static func freshDefaults(_ name: String) -> UserDefaults {
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private static func screenIndexCheck() -> String? {
        // Main 1920x1080 at the origin, portrait 1080x1920 to its right.
        let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: 1920, y: -400, width: 1080, height: 1920)]
        let cases: [(CGPoint, Int, String)] = [
            (CGPoint(x: 2400, y: 600), 1, "inside portrait"),
            (CGPoint(x: 2400, y: -390), 1, "portrait Dock area"),
            (CGPoint(x: 2400, y: -450), 1, "below portrait"),
            (CGPoint(x: 3100, y: 200), 1, "right of portrait"),
            (CGPoint(x: 900, y: -20), 0, "below main"),
        ]
        for (point, want, name) in cases {
            let got = OverlayGeometry.screenIndex(for: point, frames: screens)
            if got != want { return "\(name): screen \(got.map(String.init) ?? "nil"), want \(want)" }
        }
        if OverlayGeometry.screenIndex(for: .zero, frames: []) != nil { return "no screens should give nil" }
        return nil
    }

    private static func newLinesResetCheck() -> String? {
        let ui = OverlayUIState(defaults: freshDefaults("overlay-new-lines-reset"))
        ui.followLive = false
        ui.newLinesSinceUnfollow = 3
        ui.followLive = true
        if ui.newLinesSinceUnfollow != 0 { return "count \(ui.newLinesSinceUnfollow) after followLive = true" }
        return nil
    }

    private static func migrationLogCheck() -> String? {
        let defaults = freshDefaults("overlay-geometry-migration-log")
        defaults.set("log", forKey: "overlay.mode")
        let ui = OverlayUIState(defaults: defaults)
        if !ui.showsTranscript { return "log did not migrate to showsTranscript" }
        if ui.showsCoach { return "showsCoach on by default" }
        return nil
    }

    private static func migrationCompactCheck() -> String? {
        let defaults = freshDefaults("overlay-geometry-migration-compact")
        defaults.set("compact", forKey: "overlay.mode")
        let ui = OverlayUIState(defaults: defaults)
        if ui.showsTranscript { return "compact did not migrate to the bar" }
        return nil
    }

    private static func migrationNewKeyWinsCheck() -> String? {
        let defaults = freshDefaults("overlay-geometry-migration-newkey")
        defaults.set("compact", forKey: "overlay.mode")
        defaults.set(true, forKey: "overlay.transcript")
        let ui = OverlayUIState(defaults: defaults)
        if !ui.showsTranscript { return "explicit overlay.transcript=true lost to legacy mode" }
        return nil
    }
}
