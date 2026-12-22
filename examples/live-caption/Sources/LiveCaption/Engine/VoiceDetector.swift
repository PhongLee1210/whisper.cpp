import CWhisper
import Foundation

/// Streaming Silero VAD for one audio channel (whisper.cpp's built-in VAD).
/// Keeps the LSTM state across chunks and feeds the model whole 512-sample
/// windows only, carrying the remainder into the next call, so a chunk
/// boundary never inserts zero padding into the stream.
/// Not thread-safe: the engine's processing loop is its only caller.
final class VoiceDetector: @unchecked Sendable {
    /// Silero's window at 16 kHz (32 ms); whisper.cpp does not expose it.
    static let windowSamples = 512

    private let context: OpaquePointer
    private var carry: [Float] = []

    /// nil when the model cannot be loaded; the caller falls back to RMS.
    init?(modelPath: String) {
        _ = WhisperTranscriber.configureLogging
        var params = whisper_vad_default_context_params()
        params.n_threads = 1
        params.use_gpu = false
        guard let ctx = modelPath.withCString({ whisper_vad_init_from_file_with_params($0, params) }) else {
            return nil
        }
        context = ctx
    }

    deinit { whisper_vad_free(context) }

    /// Speech probability per 32 ms window covered by `samples` plus any
    /// carried remainder; empty when less than one window is available.
    func probabilities(_ samples: [Float]) -> [Float] {
        carry.append(contentsOf: samples)
        let usable = carry.count - carry.count % Self.windowSamples
        guard usable > 0 else { return [] }
        let ok = carry.withUnsafeBufferPointer {
            whisper_vad_detect_speech_no_reset(context, $0.baseAddress, Int32(usable))
        }
        carry.removeFirst(usable)
        guard ok else { return [] }
        let count = Int(whisper_vad_n_probs(context))
        guard count > 0, let probs = whisper_vad_probs(context) else { return [] }
        return Array(UnsafeBufferPointer(start: probs, count: count))
    }

    /// True when enough windows of the chunk are speech. nil when the chunk
    /// was shorter than one window (no verdict yet).
    func containsSpeech(_ samples: [Float]) -> Bool? {
        let probs = probabilities(samples)
        guard !probs.isEmpty else { return nil }
        let speechWindows = probs.filter { $0 >= EngineConfig.vadThreshold }.count
        return speechWindows >= min(EngineConfig.vadMinSpeechWindows, probs.count)
    }

    func reset() {
        whisper_vad_reset_state(context)
        carry.removeAll()
    }
}
