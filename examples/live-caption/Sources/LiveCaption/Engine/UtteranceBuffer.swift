import Foundation

struct UtteranceBuffer {
    enum Step: Equatable {
        case idle
        case decode(commit: Bool)
    }

    let speaker: Speaker
    private(set) var samples: [Float] = []
    private(set) var bufferStartTime: HostSeconds?
    private static let continuityTolerance: Double = 0.1

    private var newSamplesSinceStep = 0
    private var newSamplesSinceDecode = 0
    private var trailingSilenceSamples = 0
    private var containsVoice = false
    private var lastPartial: String?

    private let minSamples = EngineConfig.samples(forMs: 300)
    private let stepSamples = EngineConfig.stepSamples
    private let maxSamples = EngineConfig.maxUtteranceSamples
    private let keepSamples = EngineConfig.keepSamples
    private let silenceCommitSamples = EngineConfig.silenceCommitSamples
    private let voiceThreshold: Float

    init(speaker: Speaker) {
        self.speaker = speaker
        self.voiceThreshold = EngineConfig.voiceRMSThreshold(for: speaker)
    }

    var isInUtterance: Bool { containsVoice || lastPartial != nil }

    var audio: [Float] { samples }

    mutating func append(_ newSamples: [Float], at startTime: HostSeconds) {
        guard !newSamples.isEmpty else { return }
        if samples.isEmpty {
            bufferStartTime = startTime
        } else if let start = bufferStartTime {
            // Audio dropped upstream (pending cap) breaks continuity: re-anchor on the new chunk.
            let bufferedSeconds = Double(samples.count) / Double(EngineConfig.sampleRate)
            if abs(start + bufferedSeconds - startTime) > Self.continuityTolerance {
                bufferStartTime = startTime - bufferedSeconds
            }
        }
        samples.append(contentsOf: newSamples)
        newSamplesSinceStep += newSamples.count
        newSamplesSinceDecode += newSamples.count
    }

    /// `voice`: the VAD verdict for the new audio; nil gates on RMS instead.
    mutating func step(voice: Bool? = nil) -> Step {
        let newCount = newSamplesSinceStep
        guard newCount > 0 else { return .idle }
        newSamplesSinceStep = 0

        guard samples.count >= minSamples else { return .idle }
        guard newSamplesSinceDecode > 0 else { return .idle }

        let window = min(stepSamples, newCount)
        let isVoice = voice ?? (Self.rms(samples.suffix(window)) >= voiceThreshold)
        if isVoice {
            containsVoice = true
            trailingSilenceSamples = 0
        } else {
            trailingSilenceSamples += newCount
        }

        let maxUtteranceSamples = EngineConfig.maxUtteranceSamples
        let reachedMaxUtterance = samples.count >= maxUtteranceSamples
        let silenceAfterPartial = trailingSilenceSamples >= silenceCommitSamples && lastPartial != nil
        if reachedMaxUtterance || silenceAfterPartial {
            return .decode(commit: true)
        }

        if containsVoice {
            return .decode(commit: false)
        }

        if lastPartial == nil, samples.count > keepSamples {
            dropSamples(samples.count - keepSamples)
        }
        return .idle
    }

    mutating func finish(_ step: Step, text: String) -> CaptionEvent? {
        guard case let .decode(commit) = step else { return nil }
        newSamplesSinceDecode = 0

        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let segment = segmentTime()

        if commit {
            lastPartial = nil
            trailingSilenceSamples = 0
            containsVoice = false
            let keep = min(keepSamples, samples.count)
            dropSamples(samples.count - keep)

            guard !cleaned.isEmpty else { return nil }
            return .commit(speaker, cleaned, segment)
        }

        guard !cleaned.isEmpty else { return nil }
        guard cleaned != lastPartial else { return nil }
        lastPartial = cleaned
        return .partial(speaker, cleaned, segment)
    }

    mutating func flush() -> Step {
        guard samples.count >= EngineConfig.samples(forMs: 150) else { return .idle }
        guard newSamplesSinceDecode > 0 || lastPartial != nil else { return .idle }
        return .decode(commit: true)
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: false)
        bufferStartTime = nil
        newSamplesSinceStep = 0
        newSamplesSinceDecode = 0
        trailingSilenceSamples = 0
        containsVoice = false
        lastPartial = nil
    }

    private func segmentTime() -> SegmentTime {
        let start = bufferStartTime ?? 0
        return SegmentTime(
            start: start,
            end: start + Double(samples.count) / Double(EngineConfig.sampleRate)
        )
    }

    private mutating func dropSamples(_ count: Int) {
        guard count > 0 else { return }
        samples.removeFirst(count)
        if let start = bufferStartTime {
            bufferStartTime = start + Double(count) / Double(EngineConfig.sampleRate)
        }
    }

    static func rms(_ window: ArraySlice<Float>) -> Float {
        guard !window.isEmpty else { return 0 }
        var sum: Double = 0
        for value in window {
            let sample = Double(value)
            sum += sample * sample
        }
        return Float((sum / Double(window.count)).squareRoot())
    }
}
