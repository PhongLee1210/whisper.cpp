import CWhisper
import Foundation

private let silentWhisperLog: @convention(c) (
    _ level: ggml_log_level,
    _ text: UnsafePointer<CChar>?,
    _ userData: UnsafeMutableRawPointer?
) -> Void = { _, _, _ in }

actor WhisperTranscriber {
    private static let configureLogging: Void = {
        whisper_log_set(silentWhisperLog, nil)
        ggml_log_set(silentWhisperLog, nil)
    }()

    private let modelPath: String
    private var context: OpaquePointer?
    private var states: [Speaker: OpaquePointer] = [:]

    init(modelPath: String) {
        self.modelPath = modelPath
    }

    @discardableResult
    func load() -> Bool {
        if context != nil { return true }
        _ = Self.configureLogging

        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        contextParams.flash_attn = true

        guard let ctx = modelPath.withCString({
            whisper_init_from_file_with_params($0, contextParams)
        }) else {
            return false
        }

        var newStates: [Speaker: OpaquePointer] = [:]
        for speaker in Speaker.allCases {
            guard let state = whisper_init_state(ctx) else {
                for loaded in newStates.values {
                    whisper_free_state(loaded)
                }
                whisper_free(ctx)
                return false
            }
            newStates[speaker] = state
        }

        context = ctx
        states = newStates
        return true
    }

    var isLoaded: Bool { context != nil }

    func transcribe(_ samples: [Float], speaker: Speaker) -> String {
        guard let context, let state = states[speaker], !samples.isEmpty else {
            return ""
        }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(EngineConfig.threads)
        params.translate = false
        params.no_context = true
        params.single_segment = true
        params.no_timestamps = true
        params.suppress_blank = true
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.temperature_inc = 0
        params.max_tokens = 0

        let language = EngineConfig.language
        let raw = language.withCString { languagePointer -> String in
            params.language = languagePointer

            return samples.withUnsafeBufferPointer { buffer -> String in
                guard let baseAddress = buffer.baseAddress else { return "" }
                let result = whisper_full_with_state(
                    context,
                    state,
                    params,
                    baseAddress,
                    Int32(buffer.count)
                )
                guard result == 0 else { return "" }

                var output = ""
                let segmentCount = Int(whisper_full_n_segments_from_state(state))
                for index in 0..<segmentCount {
                    guard let text = whisper_full_get_segment_text_from_state(state, Int32(index))
                    else { continue }
                    output += String(cString: text)
                }
                return output
            }
        }

        return Self.clean(raw)
    }

    func close() {
        for state in states.values {
            whisper_free_state(state)
        }
        states.removeAll()
        if let context {
            whisper_free(context)
            self.context = nil
        }
    }

    static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if isWrapped(trimmed, opening: "[", closing: "]")
            || isWrapped(trimmed, opening: "(", closing: ")")
            || isWrapped(trimmed, opening: "*", closing: "*") {
            return ""
        }
        return trimmed
    }

    private static func isWrapped(_ text: String, opening: Character, closing: Character) -> Bool {
        guard text.count >= 2, let first = text.first, let last = text.last else { return false }
        return first == opening && last == closing
    }
}
