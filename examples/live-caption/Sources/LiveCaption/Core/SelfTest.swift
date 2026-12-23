import Darwin
import Foundation

/// `--selftest`: runs every logic check without permissions, audio or a meeting window.
enum SelfTest {
    @MainActor
    static func run() -> Never {
        var passed = true
        passed = EngineSelfTest.run() && passed
        passed = CoreSelfTest.run() && passed
        passed = OverlayGeometrySelfTest.run() && passed
        passed = VisionSelfTest.run() && passed
        passed = CoachSelfTest.run() && passed
        passed = PlaybookSelfTest.run() && passed
        passed = NoteSelfTest.run() && passed
        passed = MoveSelectorSelfTest.run() && passed
        passed = RecapperSelfTest.run() && passed
        passed = MeetingAudioSelfTest.run() && passed
        print(passed ? "SELFTEST PASS" : "SELFTEST FAIL")
        fflush(stdout)
        exit(passed ? 0 : 1)
    }
}
