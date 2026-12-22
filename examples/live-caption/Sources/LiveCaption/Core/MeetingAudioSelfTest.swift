import Foundation

/// Self-test for `MeetingAudioRecorder`: files are readable m4a of the
/// expected length, silence padding keeps sample 0 = meeting start, small
/// timestamp jitter does not insert or drop audio, and both files end equal.
enum MeetingAudioSelfTest {
    static func run() -> Bool {
        var passed = true

        func report(_ name: String, _ detail: String?) {
            if let detail {
                print("FAIL \(name): \(detail)")
                passed = false
            } else {
                print("PASS \(name)")
            }
        }

        report("meeting audio: padded files are readable, aligned and equal length", alignmentCheck())
        report("meeting audio: jittered timestamps keep audio contiguous", jitterCheck())
        return passed
    }

    private static let rate = Double(EngineConfig.sampleRate)

    private static func tempFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingAudioSelfTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func tone(seconds: Double) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(0.3 * sin(2 * Double.pi * 440 * Double($0) / rate)) }
    }

    private static func rms(_ samples: [Float], from: Double, to: Double) -> Float {
        let lo = max(0, Int(from * rate)), hi = min(samples.count, Int(to * rate))
        guard hi > lo else { return -1 }
        return UtteranceBuffer.rms(samples[lo..<hi])
    }

    /// them: tone 0–1 s. me: nothing until 1 s (paused/disabled), tone
    /// 1.0–1.5 s. finish at 2 s. Both files 2 s; silence where nothing came.
    private static func alignmentCheck() -> String? {
        do {
            let folder = try tempFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let start: HostSeconds = 500
            let audio = try MeetingAudioRecorder(folder: folder, sessionStartHost: start)
            audio.append(.them, tone(seconds: 1), at: start)
            audio.append(.me, tone(seconds: 0.5), at: start + 1)
            audio.finish(at: start + 2)
            audio.finish(at: start + 9) // idempotent
            audio.append(.me, tone(seconds: 1), at: start + 3) // ignored after finish
            if let error = audio.lastError { return "write error \(error)" }

            let them = try FileTranscriptionCLI.readSamples(
                path: MeetingAudioRecorder.url(for: .them, in: folder).path)
            let me = try FileTranscriptionCLI.readSamples(
                path: MeetingAudioRecorder.url(for: .me, in: folder).path)
            let themSeconds = Double(them.count) / rate, meSeconds = Double(me.count) / rate
            if abs(themSeconds - 2) > 0.05 { return "system.m4a is \(themSeconds) s, expected 2" }
            if abs(meSeconds - 2) > 0.05 { return "mic.m4a is \(meSeconds) s, expected 2" }
            if rms(me, from: 0.05, to: 0.9) > 0.01 { return "mic.m4a not silent before 1 s" }
            if rms(me, from: 1.1, to: 1.4) < 0.1 { return "mic.m4a tone missing at 1.1–1.4 s" }
            if rms(me, from: 1.6, to: 1.95) > 0.01 { return "mic.m4a not silent after 1.5 s" }
            if rms(them, from: 0.1, to: 0.9) < 0.1 { return "system.m4a tone missing at 0.1–0.9 s" }
            if rms(them, from: 1.1, to: 1.95) > 0.01 { return "system.m4a not silent after 1 s" }
            return nil
        } catch {
            return "threw \(error)"
        }
    }

    /// 300 × 10 ms chunks with ±5 ms timestamp jitter: 3 s of tone, no
    /// inserted silence and no dropped audio.
    private static func jitterCheck() -> String? {
        do {
            let folder = try tempFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let start: HostSeconds = 10
            let audio = try MeetingAudioRecorder(folder: folder, sessionStartHost: start)
            let samples = tone(seconds: 3)
            var offset = 0, index = 0
            while offset < samples.count {
                let jitter = (index % 2 == 0 ? 1.0 : -1.0) * 0.005
                let time = start + Double(offset) / rate + (offset == 0 ? 0 : jitter)
                audio.append(.them, Array(samples[offset..<(offset + 160)]), at: time)
                offset += 160
                index += 1
            }
            audio.finish(at: start + 1) // earlier than written: files keep the full 3 s
            if let error = audio.lastError { return "write error \(error)" }

            let them = try FileTranscriptionCLI.readSamples(
                path: MeetingAudioRecorder.url(for: .them, in: folder).path)
            let me = try FileTranscriptionCLI.readSamples(
                path: MeetingAudioRecorder.url(for: .me, in: folder).path)
            let themSeconds = Double(them.count) / rate, meSeconds = Double(me.count) / rate
            if abs(themSeconds - 3) > 0.05 { return "system.m4a is \(themSeconds) s, expected 3" }
            if abs(meSeconds - 3) > 0.05 { return "mic.m4a is \(meSeconds) s, expected 3 (padded to match)" }
            // No silent hole anywhere: every 100 ms window carries the tone.
            var t = 0.05
            while t + 0.1 < 2.95 {
                if rms(them, from: t, to: t + 0.1) < 0.1 { return "gap in tone at \(t) s" }
                t += 0.1
            }
            return nil
        } catch {
            return "threw \(error)"
        }
    }
}
