import AVFoundation
import Darwin
import Foundation

/// `--diarize <meeting folder> [--speakers N]`: runs the offline diarizer
/// (FluidAudio, pyannote + VBx, Core ML) on the folder's saved `system.m4a`,
/// then prints the voice turns, per-voice totals, and a dry-run preview of
/// the labels the meeting would load with. Changes no files; the
/// `speakers.json` sidecar arrives in Phase 1 (speaker-separation-plan.md).
enum DiarizeCLI {
    static func run(folderPath: String) -> Never {
        let arguments = CommandLine.arguments
        let numSpeakers = arguments.firstIndex(of: "--speakers")
            .flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil }

        Task.detached(priority: .utility) {
            do {
                try await diarize(folderPath: folderPath, numSpeakers: numSpeakers)
                fflush(stdout)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("error: \(error)\n".utf8))
                exit(1)
            }
        }
        while true { sleep(60) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func diarize(folderPath: String, numSpeakers: Int?) async throws {
        let folder = URL(fileURLWithPath: (folderPath as NSString).expandingTildeInPath, isDirectory: true)
        let audio = MeetingAudioRecorder.url(for: .them, in: folder)
        guard FileManager.default.fileExists(atPath: audio.path) else {
            throw Failure(description: "no \(MeetingAudioRecorder.systemFileName) in \(folder.path)")
        }

        let audioSeconds = (try? AVAudioFile(forReading: audio))
            .map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        let firstRun = !FileManager.default.fileExists(atPath: OfflineDiarizer.modelsDirectory.path)

        let turns = try await OfflineDiarizer(numSpeakers: numSpeakers).run(
            audio: audio,
            progress: { done, total in
                guard total > 0, done % max(1, total / 10) == 0 || done == total else { return }
                FileHandle.standardError.write(Data(
                    "progress: \(Int(Double(done) / Double(total) * 100))% (\(done)/\(total) chunks)\n".utf8))
            },
            onPhase: { phase in
                switch phase {
                case .modelsReady(let seconds):
                    print("models: ready in \(format(seconds))s\(firstRun ? " (first run downloads)" : "")")
                    fflush(stdout)
                case .diarized(let seconds):
                    let speed = audioSeconds > 0 ? audioSeconds / max(seconds, .ulpOfOne) : 0
                    print("audio: \(format(audioSeconds))s  diarize: \(format(seconds))s  "
                        + "(\(String(format: "%.0f", speed))x real time)  "
                        + "peak RSS: \(String(format: "%.0f", peakRSSMB())) MB")
                    fflush(stdout)
                }
            }
        )

        let speech = Dictionary(grouping: turns, by: \.v)
            .mapValues { $0.reduce(0) { $0 + $1.e - $1.s } }
        let totalSpeech = speech.values.reduce(0, +)
        print("voices: \(speech.count)")
        for (voice, seconds) in speech.sorted(by: { $0.value > $1.value }) {
            let percent = totalSpeech > 0 ? 100 * seconds / totalSpeech : 0
            print("  \(voice)  \(format(seconds))s  \(String(format: "%.0f%%", percent))")
        }

        print("turns:")
        for turn in turns {
            print("  [\(String(format: "%7.2f", turn.s))-\(String(format: "%7.2f", turn.e))] \(turn.v)")
        }

        print("lines (dry run, needs segments.jsonl):")
        previewLines(folder: folder, turns: turns)
    }

    /// Per-remote-line preview via `SpeakerRelabeler`: exactly what loading the
    /// meeting would show after Phase 1 — `remote-N` for relabelled lines,
    /// the saved label for the rest.
    private static func previewLines(folder: URL, turns: [VoiceTurn]) {
        let lines = MeetingStorage.readLines(in: folder)
        if lines.isEmpty {
            print("  (no \(MeetingStorage.segmentsFileName) in \(folder.path))")
            return
        }

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)
        let names = out.participants.map(\.displayName).joined(separator: ", ")
        print("  participants: \(names.isEmpty ? "-" : names)")

        var remote = 0, relabelled = 0, kept = 0
        for (original, result) in zip(lines, out.lines) {
            guard case .segment(let before) = original,
                  case .segment(let after) = result,
                  before.ch == Speaker.them.rawValue
            else { continue }
            remote += 1
            if before.spk != after.spk {
                relabelled += 1
            } else {
                kept += 1
            }
            let prefix = "  [\(String(format: "%6.1f", before.t)) +\(String(format: "%4.1f", before.d))]"
            print("\(prefix) \(after.spk)  \"\(preview(before.text))\"")
        }
        print("summary: \(remote) remote lines, \(relabelled) relabelled, \(kept) kept saved label")
    }

    private static func preview(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count > 60 ? String(collapsed.prefix(60)) + "…" : collapsed
    }

    /// `ru_maxrss` is in bytes on macOS (kilobytes on Linux).
    private static func peakRSSMB() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_000_000
    }

    private static func format(_ seconds: TimeInterval) -> String {
        String(format: "%.1f", seconds)
    }
}
