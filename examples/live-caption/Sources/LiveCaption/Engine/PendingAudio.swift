import Foundation

struct PendingAudio {
    private(set) var samples: [Float] = []
    private(set) var startTime: HostSeconds?

    var count: Int { samples.count }

    /// Appends `newSamples` and trims the buffer down to `cap` samples,
    /// dropping the oldest audio. Returns how many samples this call dropped.
    @discardableResult
    mutating func append(_ newSamples: [Float], at time: HostSeconds, cap: Int) -> Int {
        guard !newSamples.isEmpty else { return 0 }
        if samples.isEmpty {
            startTime = time
        }
        samples.append(contentsOf: newSamples)
        let dropped = samples.count - cap
        if dropped > 0 {
            samples.removeFirst(dropped)
            if let start = startTime {
                startTime = start + Double(dropped) / Double(EngineConfig.sampleRate)
            }
            return dropped
        }
        return 0
    }

    mutating func take() -> (samples: [Float], startTime: HostSeconds)? {
        guard let start = startTime, !samples.isEmpty else { return nil }
        let taken = (samples, start)
        samples = []
        startTime = nil
        return taken
    }
}
