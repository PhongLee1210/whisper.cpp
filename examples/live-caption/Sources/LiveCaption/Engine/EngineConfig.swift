import Foundation

enum EngineConfig {

    static let modelFileName = "ggml-small.bin"
    static let modelResourceName = "ggml-small"

    static let language = "en"
    static let stepMs = 1000
    static let maxUtteranceMs = 5000
    static let keepMs = 200
    static let silenceCommitMs = 700
    static let pendingCapMs = 10_000
    static let voiceRMSThreshold: Float = 0.02
    static let micVoiceRMSThreshold: Float = 0.008

    /// Silero VAD (whisper.cpp built-in). A chunk is speech when at least
    /// `vadMinSpeechWindows` 32 ms windows reach `vadThreshold` (~100 ms).
    /// Without the model file the RMS thresholds above are used instead.
    static let vadModelFileName = "ggml-silero-v6.2.0.bin"
    static let vadModelResourceName = "ggml-silero-v6.2.0"
    static let vadThreshold: Float = 0.5
    static let vadMinSpeechWindows = 3

    static func voiceRMSThreshold(for speaker: Speaker) -> Float {
        speaker == .me ? micVoiceRMSThreshold : voiceRMSThreshold
    }

    static let noAudioTimeout = Duration.seconds(3)
    static let statsLogInterval = Duration.seconds(5)
    /// Backoff before each attempt to bring a dead capture back, in order.
    static let restartDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(5)]
    static let sampleRate = 16_000
    static let threads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))

    static let captureSampleRate = 48_000
    static let captureChannelCount = 1
    static let captureQueueDepth = 3

    static func samples(forMs milliseconds: Int) -> Int {
        sampleRate * milliseconds / 1000
    }

    static var stepSamples: Int { samples(forMs: stepMs) }
    static var maxUtteranceSamples: Int { samples(forMs: maxUtteranceMs) }
    static var keepSamples: Int { samples(forMs: keepMs) }
    static var silenceCommitSamples: Int { samples(forMs: silenceCommitMs) }
    static var pendingCapSamples: Int { samples(forMs: pendingCapMs) }

    /// nil when no VAD model is available: the engine then gates on RMS.
    static func resolveVADModelPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main
    ) -> String? {
        if let raw = environment["LIVE_CAPTION_VAD_MODEL"], !raw.isEmpty {
            let path = (raw as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        return bundle.url(forResource: vadModelResourceName, withExtension: "bin")?.path
    }

    static func resolveModelPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main
    ) throws -> String {
        let fileManager = FileManager.default
        var tried: [String] = []

        if let raw = environment["LIVE_CAPTION_MODEL"], !raw.isEmpty {
            let path = (raw as NSString).expandingTildeInPath
            if fileManager.fileExists(atPath: path) {
                return path
            }
            tried.append(path)
        }

        if let url = bundle.url(forResource: modelResourceName, withExtension: "bin") {
            return url.path
        }
        tried.append("<app bundle>/\(modelFileName)")

        throw CaptionEngineError.modelMissing(tried.joined(separator: " or "))
    }
}
