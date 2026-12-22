import Darwin
import Foundation

/// `--replay <meeting folder> [--speed N]`: runs the live engine (same VAD,
/// buffering and model settings as a real meeting) on the folder's saved
/// `mic.m4a` / `system.m4a` and prints each committed caption as
/// `[offset +duration] You|Them: text`. Offsets are seconds from meeting
/// start, the same scale as `segments.jsonl`, so runs with different
/// settings (e.g. `LIVE_CAPTION_MODEL`, `LIVE_CAPTION_VAD_MODEL`) can be
/// diffed against each other and against the saved transcript.
///
/// `--speed` (default 1) feeds audio faster than real time; above 1 each
/// engine tick sees more than 1 s of audio, which no longer matches live
/// behaviour exactly.
enum ReplayCLI {
    static func run(folderPath: String) -> Never {
        let arguments = CommandLine.arguments
        let speed = arguments.firstIndex(of: "--speed")
            .flatMap { $0 + 1 < arguments.count ? Double(arguments[$0 + 1]) : nil } ?? 1

        Task.detached(priority: .userInitiated) {
            do {
                try await replay(folderPath: folderPath, speed: speed)
                fflush(stdout)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("error: \(error)\n".utf8))
                exit(1)
            }
        }
        while true { sleep(60) }
    }

    private static func replay(folderPath: String, speed: Double) async throws {
        let folder = URL(fileURLWithPath: (folderPath as NSString).expandingTildeInPath, isDirectory: true)
        var channels: [Speaker: [Float]] = [:]
        for speaker in Speaker.allCases {
            let url = MeetingAudioRecorder.url(for: speaker, in: folder)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            channels[speaker] = try FileTranscriptionCLI.readSamples(path: url.path)
        }
        guard !channels.isEmpty else {
            throw CaptionEngineError.captureFailed(
                "No \(MeetingAudioRecorder.micFileName) or \(MeetingAudioRecorder.systemFileName) in \(folder.path)")
        }
        let seconds = Double(channels.values.map(\.count).max() ?? 0) / Double(EngineConfig.sampleRate)
        FileHandle.standardError.write(Data(
            "replaying \(String(format: "%.1f", seconds)) s (\(channels.keys.map(\.rawValue).sorted().joined(separator: "+"))) at \(speed)x\n".utf8))

        let loaded = channels
        let finished = FinishedSignal()
        let engine = LiveCaptionEngine(sourceFactory: { onSample, onFailure in
            FileAudioSource(
                channels: loaded, speed: speed,
                onSample: onSample, onFailure: onFailure,
                onFinished: { finished.signal() }
            )
        })

        try await engine.start(sources: Set(loaded.keys)) { event in
            switch event {
            case let .commit(speaker, text, segment):
                let who = speaker == .me ? "You" : "Them"
                print("[\(String(format: "%7.2f", segment.start)) +\(String(format: "%.2f", segment.duration))] \(who): \(text)")
                fflush(stdout)
            case let .failed(error):
                FileHandle.standardError.write(Data("error: \(error)\n".utf8))
                exit(1)
            case .partial, .activity, .level, .gap:
                break
            }
        }

        await finished.wait()
        // Flushes the utterance in progress, printing the tail.
        await engine.stop()
    }
}
