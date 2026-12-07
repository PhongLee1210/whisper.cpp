import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Finds the meeting window to read speaker information from.
/// v1 targets the Teams desktop app only; the bundle IDs can be overridden for calibration.
enum MeetingWindowLocator {
    static let defaultBundleIDs: Set<String> = ["com.microsoft.teams2", "com.microsoft.teams"]

    /// Smallest window worth reading. Teams' mini call window is about 300 pt wide.
    static let minimumSize = CGSize(width: 280, height: 180)

    struct WindowInfo: Sendable, Equatable {
        let windowID: CGWindowID
        let bundleID: String
        let appName: String
        let title: String
        let frame: CGRect
        let isOnScreen: Bool
    }

    /// Lists every sizable window, for `--probe-speaker --list`. Output stays on the local terminal.
    static func listWindows() async throws -> [WindowInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return content.windows
            .filter { $0.frame.width >= minimumSize.width && $0.frame.height >= minimumSize.height }
            .map(info(for:))
            .sorted { $0.bundleID == $1.bundleID ? area($0.frame) > area($1.frame) : $0.bundleID < $1.bundleID }
    }

    /// Returns the largest window of the meeting app, preferring windows that are on screen.
    /// Searching with `onScreenWindowsOnly: false` also finds windows in other Spaces.
    static func locate(bundleIDs: Set<String> = defaultBundleIDs) async throws -> (SCWindow, WindowInfo)? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let candidates = content.windows.filter { window in
            guard let bundleID = window.owningApplication?.bundleIdentifier,
                  bundleIDs.contains(bundleID) else { return false }
            return window.frame.width >= minimumSize.width && window.frame.height >= minimumSize.height
        }
        let best = candidates.max { lhs, rhs in
            if lhs.isOnScreen != rhs.isOnScreen { return !lhs.isOnScreen }
            return area(lhs.frame) < area(rhs.frame)
        }
        return best.map { ($0, info(for: $0)) }
    }

    private static func info(for window: SCWindow) -> WindowInfo {
        WindowInfo(
            windowID: window.windowID,
            bundleID: window.owningApplication?.bundleIdentifier ?? "?",
            appName: window.owningApplication?.applicationName ?? "?",
            title: window.title ?? "",
            frame: window.frame,
            isOnScreen: window.isOnScreen
        )
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.width * rect.height }
}
