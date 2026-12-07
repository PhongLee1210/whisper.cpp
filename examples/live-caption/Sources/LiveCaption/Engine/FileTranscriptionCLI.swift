import AVFoundation
import Darwin
import Foundation

enum FileTranscriptionCLI {
    static func run(path: String) {
        let semaphore = DispatchSemaphore(value: 0)

        Task.detached(priority: .userInitiated) {
            do {
                try await transcribeFile(path: path)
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
        case .failed, .activity, .level:
            break
        }
        fflush(stdout)
    }

    private static func format(_ segment: SegmentTime) -> String {
        "\(String(format: "%.2f", segment.start))-\(String(format: "%.2f", segment.end))"
    }

    private static func readSamples(path: String) throws -> [Float] {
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
