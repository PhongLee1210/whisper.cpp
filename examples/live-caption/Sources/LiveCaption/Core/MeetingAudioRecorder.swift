import AVFoundation
import Foundation

/// Saves the audio whisper hears into the meeting folder as `mic.m4a` (`.me`)
/// and `system.m4a` (`.them`): AAC, 16 kHz mono.
///
/// Alignment: sample 0 of each file is the meeting start (`sessionStartHost`),
/// the same origin as `segments.jsonl` offsets. Every chunk carries its
/// host-clock timestamp, so a chunk's place in the file is
/// `(time - sessionStartHost) * 16000`. When a chunk lands after what was
/// written (paused, channel disabled, capture restart, quiet source), the gap
/// is filled with zeros first. Paused or disabled audio never reaches the tap,
/// so it becomes silence here without any pause bookkeeping. Small timestamp
/// jitter (under `tolerance`) is ignored so audio stays contiguous; a chunk
/// that would start more than `tolerance` before the write position (clock
/// drift) has its overlapping head dropped. `finish(at:)` pads both files to
/// the same end, so they match in length.
///
/// All file work runs on a private serial queue: `append` only copies the
/// samples and returns, so the capture path is never blocked by encoding.
/// A crash before `finish` leaves the m4a files unfinalized (unplayable).
final class MeetingAudioRecorder: @unchecked Sendable {
    static let micFileName = "mic.m4a"
    static let systemFileName = "system.m4a"
    static let bitRate = 32_000

    static func fileName(for speaker: Speaker) -> String {
        speaker == .me ? micFileName : systemFileName
    }

    static func url(for speaker: Speaker, in folder: URL) -> URL {
        folder.appendingPathComponent(fileName(for: speaker))
    }

    private let queue = DispatchQueue(label: "com.livecaption.meeting-audio", qos: .utility)
    private let sampleRate: Double
    private let sessionStartHost: HostSeconds
    private let tolerance: Int
    // Touched only on `queue`.
    private var writers: [Speaker: ChannelWriter] = [:]
    private var finished = false
    private var firstError: Error?
    /// First write failure, if any (waits for queued writes).
    var lastError: Error? { queue.sync { firstError } }

    /// Creates both files now so a meeting with one silent channel still gets
    /// two equal-length files.
    init(
        folder: URL,
        sessionStartHost: HostSeconds,
        sampleRate: Int = EngineConfig.sampleRate,
        toleranceSeconds: Double = 0.1
    ) throws {
        self.sampleRate = Double(sampleRate)
        self.sessionStartHost = sessionStartHost
        self.tolerance = Int(toleranceSeconds * Double(sampleRate))
        for speaker in Speaker.allCases {
            writers[speaker] = try ChannelWriter(url: Self.url(for: speaker, in: folder), sampleRate: self.sampleRate)
        }
    }

    /// Queues `samples` (16 kHz mono) stamped at host time `time`. Never blocks.
    func append(_ speaker: Speaker, _ samples: [Float], at time: HostSeconds) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard !finished, let writer = writers[speaker] else { return }
            let expected = max(0, Int(((time - sessionStartHost) * sampleRate).rounded()))
            var chunk = samples[...]
            if expected > writer.written + tolerance {
                record { try writer.writeSilence(expected - writer.written) }
            } else if expected + tolerance < writer.written {
                chunk = chunk.dropFirst(writer.written - expected)
            }
            if !chunk.isEmpty {
                record { try writer.write(chunk) }
            }
        }
    }

    /// Pads both files with silence to `end` (or to the longer file, if that is
    /// later) and closes them. Blocks until every queued chunk is written.
    /// Idempotent; appends after this are ignored.
    func finish(at end: HostSeconds) {
        queue.sync {
            guard !finished else { return }
            finished = true
            let endSample = max(0, Int(((end - sessionStartHost) * sampleRate).rounded()))
            let target = max(endSample, writers.values.map(\.written).max() ?? 0)
            for writer in writers.values {
                record { try writer.writeSilence(target - writer.written) }
                writer.close()
            }
            writers = [:]
        }
    }

    private func record(_ body: () throws -> Void) {
        do { try body() } catch {
            if firstError == nil {
                firstError = error
                Log.engine.error("meeting audio write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// One AAC file fed with float PCM buffers.
    private final class ChannelWriter {
        private let file: AVAudioFile
        private let format: AVAudioFormat
        private(set) var written = 0
        private static let blockFrames = 16_000

        init(url: URL, sampleRate: Double) throws {
            var settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: MeetingAudioRecorder.bitRate,
            ]
            let made: AVAudioFile
            do {
                made = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch {
                // Let the encoder pick its nearest supported bit rate.
                settings[AVEncoderBitRateKey] = nil
                made = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            file = made
            format = made.processingFormat
        }

        func write(_ samples: ArraySlice<Float>) throws {
            var index = samples.startIndex
            while index < samples.endIndex {
                let count = min(Self.blockFrames, samples.endIndex - index)
                let buffer = try makeBuffer(count)
                let channel = buffer.floatChannelData![0]
                samples[index..<(index + count)].withUnsafeBufferPointer { source in
                    channel.update(from: source.baseAddress!, count: count)
                }
                try file.write(from: buffer)
                written += count
                index += count
            }
        }

        func writeSilence(_ frames: Int) throws {
            var remaining = frames
            while remaining > 0 {
                let count = min(Self.blockFrames, remaining)
                let buffer = try makeBuffer(count)
                buffer.floatChannelData![0].initialize(repeating: 0, count: count)
                try file.write(from: buffer)
                written += count
                remaining -= count
            }
        }

        func close() { file.close() }

        private func makeBuffer(_ count: Int) throws -> AVAudioPCMBuffer {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                throw CaptionEngineError.captureFailed("Could not allocate audio buffer")
            }
            buffer.frameLength = AVAudioFrameCount(count)
            return buffer
        }
    }
}
