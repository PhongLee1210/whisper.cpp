import AVFoundation
import Darwin
import Foundation

/// `--diarize <meeting folder> [--speakers N]`: runs the offline diarizer
/// (FluidAudio, pyannote + VBx, Core ML) on the folder's saved `system.m4a`,
/// then prints the voice turns, per-voice totals, and a dry-run preview of
/// how saved remote lines would relabel. Changes no files; the
/// `speakers.json` sidecar arrives in Phase 1 (speaker-separation-plan.md).
///
/// The line preview is a throwaway overlap loop; Phase 1 swaps it for
/// `SpeakerRelabeler`.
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

    /// Per-remote-line overlap preview. A line is "clear" when one voice
    /// covers >= 70% of it, "mixed" when it has overlap but no 70% majority
    /// (two significant voices shown as `S1/S2 mixed 55/45`), "no-overlap"
    /// when essentially nothing overlaps.
    private static func previewLines(folder: URL, turns: [VoiceTurn]) {
        let lines = MeetingStorage.readLines(in: folder)
        if lines.isEmpty {
            print("  (no \(MeetingStorage.segmentsFileName) in \(folder.path))")
            return
        }

        var remote = 0, clear = 0, mixed = 0, none = 0
        for line in lines {
            guard case .segment(let segment) = line, segment.ch == Speaker.them.rawValue else { continue }
            remote += 1
            let prefix = "  [\(String(format: "%6.1f", segment.t)) +\(String(format: "%4.1f", segment.d))]"
            let text = "  \"\(preview(segment.text))\""

            let shares = voiceShares(of: segment, turns: turns)
            let overlap = shares.reduce(0) { $0 + $1.seconds }
            let duration = max(segment.d, .ulpOfOne)

            if overlap < 0.01 * duration {
                none += 1
                print("\(prefix) --\(text)")
            } else if shares[0].seconds / duration >= 0.70 {
                clear += 1
                print("\(prefix) \(shares[0].voice)  \(String(format: "%.0f%%", 100 * shares[0].seconds / duration))\(text)")
            } else {
                mixed += 1
                if shares.count > 1, shares[1].seconds / duration >= 0.30 {
                    let a = Int((100 * shares[0].seconds / duration).rounded())
                    let b = Int((100 * shares[1].seconds / duration).rounded())
                    print("\(prefix) \(shares[0].voice)/\(shares[1].voice) mixed \(a)/\(b)\(text)")
                } else {
                    print("\(prefix) \(shares[0].voice)  \(String(format: "%.0f%%", 100 * shares[0].seconds / duration))\(text)")
                }
            }
        }
        print("summary: \(remote) remote lines, \(clear) clear (>=70% one voice), \(mixed) mixed, \(none) no-overlap")
    }

    /// Overlap of `[segment.t, segment.t + segment.d]` with each voice, most first.
    private static func voiceShares(of segment: SegmentLine, turns: [VoiceTurn]) -> [(voice: String, seconds: Double)] {
        let start = segment.t, end = segment.t + segment.d
        var secondsByVoice: [String: Double] = [:]
        for turn in turns where turn.e > start && turn.s < end {
            secondsByVoice[turn.v, default: 0] += min(turn.e, end) - max(turn.s, start)
        }
        return secondsByVoice.map { (voice: $0.key, seconds: $0.value) }
            .sorted { $0.seconds > $1.seconds }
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
