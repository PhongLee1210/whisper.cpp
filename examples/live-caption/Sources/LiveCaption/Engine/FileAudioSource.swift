import Foundation

/// Feeds pre-decoded 16 kHz mono samples into the caption engine in real time.
///
/// Chunks are paced against an absolute deadline (not a fixed interval per
/// chunk), so a long run cannot drift from the requested speed; when several
/// chunks are already due they are all sent in a single wakeup, which is what
/// makes `speed > 1` finish faster.
final class FileAudioSource: AudioSource, @unchecked Sendable {
    /// 10 ms of audio at 16 kHz.
    private static let chunkSamples = 160
    private static let chunkSeconds = Double(chunkSamples) / Double(EngineConfig.sampleRate)

    /// Per-channel audio, fed side by side on the same timeline.
    private let channels: [Speaker: [Float]]
    private let speed: Double
    /// Added to every chunk time: 0 for file-relative stamps, or a host-clock
    /// time to stamp chunks like live capture does.
    private let timeOrigin: Double
    private let onSample: AudioCaptureService.SampleHandler
    private let onFailure: AudioCaptureService.FailureHandler
    private let onFinished: @Sendable () -> Void

    private let lock = NSLock()
    private var feedTask: Task<Void, Never>?
    private var finished = false

    convenience init(
        samples: [Float],
        speed: Double,
        timeOrigin: Double = 0,
        onSample: @escaping AudioCaptureService.SampleHandler,
        onFailure: @escaping AudioCaptureService.FailureHandler,
        onFinished: @escaping @Sendable () -> Void
    ) {
        self.init(
            channels: [.them: samples], speed: speed, timeOrigin: timeOrigin,
            onSample: onSample, onFailure: onFailure, onFinished: onFinished
        )
    }

    /// Several channels (e.g. a saved meeting's mic and system files), each
    /// chunk stamped with the same file-relative time on every channel.
    init(
        channels: [Speaker: [Float]],
        speed: Double,
        timeOrigin: Double = 0,
        onSample: @escaping AudioCaptureService.SampleHandler,
        onFailure: @escaping AudioCaptureService.FailureHandler,
        onFinished: @escaping @Sendable () -> Void
    ) {
        self.channels = channels
        self.speed = speed > 0 ? speed : 1
        self.timeOrigin = timeOrigin
        self.onSample = onSample
        self.onFailure = onFailure
        self.onFinished = onFinished
    }

    func start(meEnabled: Bool) async throws {
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.feed()
        }

        let accepted = lock.withLock { () -> Bool in
            guard feedTask == nil else { return false }
            feedTask = task
            return true
        }
        if !accepted {
            task.cancel()
        }
    }

    func stop() async {
        let task = lock.withLock { () -> Task<Void, Never>? in
            let current = feedTask
            feedTask = nil
            return current
        }
        task?.cancel()
    }

    /// Chunk `k` is due at `start + k * 10ms / speed` and is stamped with the
    /// file-relative time `Double(offset) / 16000`, starting at 0.
    private func feed() async {
        let start = ContinuousClock.now
        let interval = Self.chunkSeconds / speed

        let total = channels.values.map(\.count).max() ?? 0
        var offset = 0
        while offset < total {
            if Task.isCancelled { return }

            let chunkIndex = offset / Self.chunkSamples
            let due = start + Duration.seconds(Double(chunkIndex) * interval)
            if due > ContinuousClock.now {
                do {
                    try await Task.sleep(until: due)
                } catch {
                    return
                }
            }

            let time = timeOrigin + Double(offset) / Double(EngineConfig.sampleRate)
            for speaker in [Speaker.them, .me] {
                guard let samples = channels[speaker], offset < samples.count else { continue }
                let end = min(offset + Self.chunkSamples, samples.count)
                onSample(speaker, Array(samples[offset..<end]), time)
            }
            offset += Self.chunkSamples
        }

        signalFinished()
    }

    /// `onFinished` fires exactly once, and only when playback ran to the end
    /// (a cancelled feed is a stop, not a finish).
    private func signalFinished() {
        let call = lock.withLock { () -> Bool in
            guard !finished else { return false }
            finished = true
            return true
        }
        if call {
            onFinished()
        }
    }
}
