import Foundation

enum EngineSelfTest {
    static func run() -> Bool {
        var passed = true
        passed = testPendingAudio() && passed
        passed = testUtteranceBuffer() && passed
        print(passed ? "EngineSelfTest: PASS" : "EngineSelfTest: FAIL")
        return passed
    }

    private static func testPendingAudio() -> Bool {
        var pending = PendingAudio()
        pending.append(
            [Float](repeating: 0.1, count: EngineConfig.sampleRate * 3),
            at: 100,
            cap: EngineConfig.sampleRate * 2
        )

        guard let start = pending.startTime, abs(start - 101) < 1e-6, pending.count == 32_000 else {
            print("FAIL PendingAudio: startTime \(String(describing: pending.startTime)), count \(pending.count)")
            return false
        }

        guard let taken = pending.take(),
              taken.samples.count == 32_000,
              abs(taken.startTime - 101) < 1e-6
        else {
            print("FAIL PendingAudio: take() returned \(pending.count) samples")
            return false
        }
        guard pending.count == 0, pending.take() == nil else {
            print("FAIL PendingAudio: take() left \(pending.count) samples behind")
            return false
        }

        print("PASS PendingAudio")
        return true
    }

    private static func testUtteranceBuffer() -> Bool {
        let rate = Double(EngineConfig.sampleRate)
        let chunk = EngineConfig.sampleRate
        let silence = [Float](repeating: 0, count: chunk)
        let voice = [Float](repeating: 0.2, count: chunk)

        var buffer = UtteranceBuffer(speaker: .them)
        var events: [(start: HostSeconds, isCommit: Bool, duration: Double, bufferLength: Double)] = []

        func feed(_ samples: [Float], at time: HostSeconds) {
            buffer.append(samples, at: time)
            let step = buffer.step()
            guard case .decode = step else { return }
            let bufferLength = Double(buffer.audio.count) / rate
            guard let event = buffer.finish(step, text: "hello") else { return }
            switch event {
            case let .commit(_, _, segment):
                events.append((segment.start, true, segment.duration, bufferLength))
            case let .partial(_, _, segment):
                events.append((segment.start, false, segment.duration, bufferLength))
            default:
                break
            }
        }

        feed(silence, at: 50)
        feed(voice, at: 51)
        feed(voice, at: 52)
        feed(silence, at: 53)

        guard let commit = events.first(where: { $0.isCommit }) else {
            print("FAIL UtteranceBuffer: no commit event after silence following voice")
            return false
        }
        guard commit.start >= 50 else {
            print("FAIL UtteranceBuffer: commit starts at \(commit.start), before the first sample at 50")
            return false
        }
        guard abs(commit.duration - commit.bufferLength) < 1e-6 else {
            print("FAIL UtteranceBuffer: commit duration \(commit.duration) != buffer length \(commit.bufferLength)")
            return false
        }

        var latestCommitStart: HostSeconds?
        for event in events {
            if let commitStart = latestCommitStart, event.start < commitStart {
                print("FAIL UtteranceBuffer: event starting at \(event.start) precedes a commit at \(commitStart)")
                return false
            }
            if event.isCommit {
                latestCommitStart = event.start
            }
        }

        print("PASS UtteranceBuffer")
        return true
    }
}
