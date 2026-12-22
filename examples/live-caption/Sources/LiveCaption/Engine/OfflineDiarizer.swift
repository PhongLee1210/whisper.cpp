import Foundation
import FluidAudio

/// The only FluidAudio caller. Models are cached in Application Support.
actor OfflineDiarizer {
    /// Stages of one `run`, reported as they finish so callers can show
    /// progress or timing. The CLI prints them; later callers can ignore them.
    enum Phase: Sendable {
        /// Models became ready: downloaded and compiled on the first run,
        /// loaded from the cache afterwards.
        case modelsReady(TimeInterval)
        /// Diarization of the audio finished.
        case diarized(TimeInterval)
    }

    static var modelsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveCaption/Models/diarizer", isDirectory: true)
    }

    // The manager is a non-Sendable CoreML holder, so it cannot be actor
    // state; it is created per run from this Sendable config instead
    // (creation is cheap, models are cached on disk).
    private let config: OfflineDiarizerConfig

    init(numSpeakers: Int? = nil) {
        var config = OfflineDiarizerConfig()
        // One voice at a time makes overlap matching unambiguous.
        config.postProcessing.exclusiveSegments = true
        if let numSpeakers { config.clustering.numSpeakers = numSpeakers }
        self.config = config
    }

    func run(audio url: URL,
             progress: (@Sendable (Int, Int) -> Void)? = nil,
             onPhase: (@Sendable (Phase) -> Void)? = nil) async throws -> [VoiceTurn] {
        let manager = OfflineDiarizerManager(config: config)
        let modelsStart = Date()
        try await manager.prepareModels(directory: Self.modelsDirectory)
        onPhase?(.modelsReady(Date().timeIntervalSince(modelsStart)))
        let diarizeStart = Date()
        let result = try await manager.process(url, progressCallback: progress)
        onPhase?(.diarized(Date().timeIntervalSince(diarizeStart)))
        return result.segments.map {
            VoiceTurn(s: Double($0.startTimeSeconds), e: Double($0.endTimeSeconds), v: $0.speakerId)
        }
    }
}

extension OfflineDiarizer: Diarizing {
    func diarize(audio url: URL, progress: (@Sendable (Int, Int) -> Void)?) async throws -> [VoiceTurn] {
        try await run(audio: url, progress: progress)
    }
}
