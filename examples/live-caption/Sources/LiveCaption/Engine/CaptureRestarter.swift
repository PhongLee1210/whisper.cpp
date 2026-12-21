import Foundation

/// Brings a failed capture back without ending the meeting: one attempt per
/// delay, each attempt on a freshly built source.
enum CaptureRestarter {
    /// Tries to bring capture back: for each delay, sleep it, then (if
    /// `shouldContinue()` is still true) build a fresh source with `make()` and
    /// `try await start(meEnabled:)`.
    ///
    /// Returns the first source that started, or nil after all attempts failed
    /// or `shouldContinue()` went false. A source whose `start()` threw gets
    /// `await stop()` before the next attempt. If `shouldContinue()` turns
    /// false right after a successful start, stop that source and return nil.
    static func restart(
        delays: [Duration],
        meEnabled: Bool,
        shouldContinue: @Sendable () -> Bool,
        make: @Sendable () -> AudioSource
    ) async -> AudioSource? {
        for delay in delays {
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return nil }
            guard shouldContinue() else { return nil }

            let source = make()
            do {
                try await source.start(meEnabled: meEnabled)
            } catch {
                // This source is unusable; release it before the next attempt.
                await source.stop()
                continue
            }
            guard shouldContinue() else {
                await source.stop()
                return nil
            }
            return source
        }
        return nil
    }
}
