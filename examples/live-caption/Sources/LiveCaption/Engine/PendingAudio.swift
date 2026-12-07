import Foundation

struct PendingAudio {
    private(set) var samples: [Float] = []
    private(set) var startTime: HostSeconds?

    var count: Int { samples.count }

    mutating func append(_ newSamples: [Float], at time: HostSeconds, cap: Int) {
        guard !newSamples.isEmpty else { return }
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
        }
    }

    mutating func take() -> (samples: [Float], startTime: HostSeconds)? {
        guard let start = startTime, !samples.isEmpty else { return nil }
        let taken = (samples, start)
        samples = []
        startTime = nil
        return taken
    }
}
