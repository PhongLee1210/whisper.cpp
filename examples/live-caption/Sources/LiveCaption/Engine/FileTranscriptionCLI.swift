import AVFoundation
import Darwin
import Foundation

enum FileTranscriptionCLI {
    static func run(path: String) {
        let arguments = CommandLine.arguments
        let realtime = arguments.contains("--realtime")
        let speed = flagValue(of: "--speed", in: arguments).flatMap(Double.init) ?? 1

        let semaphore = DispatchSemaphore(value: 0)

        Task.detached(priority: .userInitiated) {
            do {
                if realtime {
                    try await transcribeRealtime(path: path, speed: speed)
                } else {
                    try await transcribeFile(path: path)
                }
                fflush(stdout)
                exit(0)
            } catch {
                let message = "error: \(error)\n"
                FileHandle.standardError.write(Data(message.utf8))
                exit(1)
            }
        }

        semaphore.wait()
    }

    /// Value following `flag` in `arguments`, if any.
    private static func flagValue(of flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }

    /// `--realtime`: decode the file up front, then feed it through a live
    /// engine paced at `speed` and print each committed caption as one JSON
    /// line: `{"t":start,"d":duration,"ch":"them","text":"..."}`.
    private static func transcribeRealtime(path: String, speed: Double) async throws {
        let samples = try readSamples(path: path)
        let finished = FinishedSignal()

        let engine = LiveCaptionEngine(
            sourceFactory: { onSample, onFailure in
                FileAudioSource(
                    samples: samples,
                    speed: speed,
                    onSample: onSample,
                    onFailure: onFailure,
                    onFinished: { finished.signal() }
                )
            }
        )

        try await engine.start(sources: [.them]) { event in
            switch event {
            case let .commit(speaker, text, segment):
                printCommitJSON(speaker: speaker, text: text, segment: segment)
            case let .failed(error):
                let message = "error: \(error)\n"
                FileHandle.standardError.write(Data(message.utf8))
                exit(1)
            case .partial, .activity, .level, .gap:
                break
            }
        }

        await finished.wait()

        // stop() flushes the utterance still in progress and emits its commit
        // before returning, so the callback above prints the tail of the file.
        await engine.stop()

        // Stderr-only diagnostics so stdout stays pure JSONL.
        let dropped = engine.droppedSampleCounts()
        let droppedLine = "dropped them=\(dropped[.them] ?? 0) me=\(dropped[.me] ?? 0)\n"
        FileHandle.standardError.write(Data(droppedLine.utf8))
    }

    private static func printCommitJSON(speaker: Speaker, text: String, segment: SegmentTime) {
        let line: [String: Any] = [
            "t": rounded2(segment.start),
            "d": rounded2(segment.duration),
            "ch": speaker.rawValue,
            "text": text,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: line),
              let json = String(data: data, encoding: .utf8)
        else { return }
        print(json)
        fflush(stdout)
    }

    private static func rounded2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    private static func transcribeFile(path: String) async throws {
        let samples = try readSamples(path: path)

        let modelPath = try EngineConfig.resolveModelPath()
        let transcriber = WhisperTranscriber(modelPath: modelPath)
        guard await transcriber.load() else {
            throw CaptionEngineError.captureFailed("Could not load speech model")
        }

        var buffer = UtteranceBuffer(speaker: .them)
        let stepSamples = EngineConfig.stepSamples
        var offset = 0

        while offset < samples.count {
            let end = min(offset + stepSamples, samples.count)
            let chunkStart = Double(offset) / Double(EngineConfig.sampleRate)
            buffer.append(Array(samples[offset..<end]), at: chunkStart)
            offset = end

            let step = buffer.step()
            guard case .decode = step else { continue }

            let text = await transcriber.transcribe(buffer.audio, speaker: .them)
            if let event = buffer.finish(step, text: text) {
                printEvent(event)
            }
        }

        let flushStep = buffer.flush()
        if case .decode = flushStep {
            let text = await transcriber.transcribe(buffer.audio, speaker: .them)
            if let event = buffer.finish(flushStep, text: text) {
                printEvent(event)
            }
        }

        await transcriber.close()
    }

    private static func printEvent(_ event: CaptionEvent) {
        switch event {
        case let .partial(speaker, text, segment):
            print("[partial \(format(segment))] \(speaker.rawValue): \(text)")
        case let .commit(speaker, text, segment):
            print("[commit \(format(segment))] \(speaker.rawValue): \(text)")
        case .failed, .activity, .level, .gap:
            break
        }
        fflush(stdout)
    }

    private static func format(_ segment: SegmentTime) -> String {
        "\(String(format: "%.2f", segment.start))-\(String(format: "%.2f", segment.end))"
    }

    static func readSamples(path: String) throws -> [Float] {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw CaptionEngineError.captureFailed(
                "Could not read audio file \(expanded): \(error.localizedDescription)"
            )
        }

        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0 else {
            throw CaptionEngineError.captureFailed("Audio file is empty: \(expanded)")
        }

        let sourceFormat = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount) else {
            throw CaptionEngineError.captureFailed("Could not allocate audio buffer")
        }
        try file.read(into: input, frameCount: frameCount)

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(EngineConfig.sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw CaptionEngineError.captureFailed("Could not create 16 kHz mono format")
        }

        if isSameLayout(sourceFormat, targetFormat) {
            guard let channel = input.floatChannelData?[0] else {
                throw CaptionEngineError.captureFailed("Audio buffer has no float channel")
            }
            return Array(UnsafeBufferPointer(start: channel, count: Int(input.frameLength)))
        }

        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw CaptionEngineError.captureFailed("Could not convert audio to 16 kHz mono")
        }

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw CaptionEngineError.captureFailed("Could not allocate converted audio buffer")
        }

        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if supplied {
                outStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return input
        }

        if status == .error {
            let message = conversionError?.localizedDescription ?? "unknown conversion error"
            throw CaptionEngineError.captureFailed("Audio conversion failed: \(message)")
        }

        guard output.frameLength > 0, let channel = output.floatChannelData?[0] else {
            throw CaptionEngineError.captureFailed("Audio conversion produced no samples")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    private static func isSameLayout(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.isInterleaved == rhs.isInterleaved
            && lhs.commonFormat == rhs.commonFormat
    }
}

/// One-shot bridge from FileAudioSource's synchronous `onFinished` callback to
/// an async await point.
final class FinishedSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func signal() {
        let resume = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard !signalled else { return nil }
            signalled = true
            let continuation = continuation
            self.continuation = nil
            return continuation
        }
        resume?.resume()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadySignalled = lock.withLock { () -> Bool in
                if signalled { return true }
                self.continuation = continuation
                return false
            }
            if alreadySignalled {
                continuation.resume()
            }
        }
    }
}
