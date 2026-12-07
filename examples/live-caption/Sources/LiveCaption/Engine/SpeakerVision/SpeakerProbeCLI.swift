import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Calibration probe for speaker vision: watches the meeting window, prints
/// ring detection and OCR results per frame, and a summary at the end. Run it
/// during a real call to tune `--ring-hue` and decide go/no-go.
enum SpeakerProbeCLI {
    static func run(arguments: [String]) {
        let semaphore = DispatchSemaphore(value: 0)

        Task.detached(priority: .userInitiated) {
            let code = await probe(arguments: arguments)
            fflush(stdout)
            exit(code)
        }

        semaphore.wait()
    }

    // MARK: Run loop

    private static func probe(arguments: [String]) async -> Int32 {
        guard CGPreflightScreenCaptureAccess() else {
            return fail(3, "Screen Recording permission is needed for the terminal app. Grant it in System Settings > Privacy & Security > Screen Recording for the terminal, then rerun.")
        }

        let options: Options
        do {
            options = try Options(arguments: arguments)
        } catch {
            return fail(1, "error: \(error)")
        }

        if options.list {
            do {
                for window in try await MeetingWindowLocator.listWindows() {
                    print("\(window.bundleID) | \(window.appName) | \(window.isOnScreen) | \(Int(window.frame.width))x\(Int(window.frame.height)) | \(window.title)")
                }
            } catch {
                return fail(1, "error: could not list windows: \(error.localizedDescription)")
            }
            return 0
        }

        guard let (window, info) = try? await MeetingWindowLocator.locate(bundleIDs: options.bundleIDs) else {
            return fail(2, "error: no meeting window found for bundle IDs \(options.bundleIDs.sorted().joined(separator: ", ")); run with --list and pass --bundle <id>")
        }
        printLine("capturing \"\(info.title)\" \(Int(window.frame.width))x\(Int(window.frame.height)) window \(window.windowID)")

        if let dumpDir = options.dumpDir {
            do {
                try FileManager.default.createDirectory(at: dumpDir, withIntermediateDirectories: true)
            } catch {
                return fail(1, "error: could not create \(dumpDir.path): \(error.localizedDescription)")
            }
        }

        let stats = ProbeStats()
        let startedAt = HostClock.now()
        let frames = FrameProcessor(
            detector: ActiveTileDetector(profile: options.profile),
            reader: TileNameReader(),
            stats: stats,
            options: options,
            startedAt: startedAt
        )
        let streamState = StreamState()
        let stream = MeetingWindowStream(
            onFrame: { image, time in frames.process(image, at: time) },
            onStop: { error in streamState.die(error ?? CancellationError()) }
        )

        do {
            try await stream.start(window: window)
        } catch {
            return fail(1, "error: could not capture the meeting window: \(error.localizedDescription)")
        }

        var currentWindowID = window.windowID
        var lastSearchAt = 0.0
        var lastStaleLineAt = 0.0
        var nextRestartAt = 0.0
        var wasStale = false

        while HostClock.now() - startedAt < options.seconds {
            try? await Task.sleep(for: .milliseconds(200))
            let now = HostClock.now()
            let elapsed = now - startedAt

            let stale = stream.isStale(now: now)
            if stale, !wasStale { stats.addStaleEpisode() }
            wasStale = stale
            if stale, elapsed - lastStaleLineAt >= 1 {
                lastStaleLineAt = elapsed
                printLine("t=\(seconds(elapsed)) stale")
            }

            if elapsed >= nextRestartAt, streamState.isDead || elapsed - lastSearchAt >= 5 {
                lastSearchAt = elapsed
                if let error = streamState.drainDeath() {
                    printLine("t=\(seconds(elapsed)) stream-stopped \(error.localizedDescription)")
                }
                guard let (newWindow, _) = try? await MeetingWindowLocator.locate(bundleIDs: options.bundleIDs) else {
                    if streamState.isDead {
                        printLine("t=\(seconds(elapsed)) waiting for meeting window")
                    }
                    continue
                }
                guard newWindow.windowID != currentWindowID || streamState.isDead else { continue }
                await stream.stop()
                do {
                    try await stream.start(window: newWindow)
                    currentWindowID = newWindow.windowID
                    streamState.revive()
                    printLine("t=\(seconds(elapsed)) capturing window \(newWindow.windowID)")
                } catch {
                    streamState.die(error)
                    nextRestartAt = elapsed + 5
                    printLine("t=\(seconds(elapsed)) stream-start-failed \(error.localizedDescription)")
                }
            }
        }

        await stream.stop()

        let snapshot = stats.snapshot()
        printLine("summary: frames=\(snapshot.frames) framesWithCandidate=\(snapshot.framesWithCandidate) stale=\(snapshot.staleEpisodes)")
        let ranked = snapshot.nameCounts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        printLine(ranked.isEmpty ? "names: none" : "names: " + ranked.map { "\($0.key) x\($0.value)" }.joined(separator: ", "))
        return 0
    }

    // MARK: Frame handling

    /// Detects, reads, prints, and dumps one frame. Called only on the stream's serial queue.
    private final class FrameProcessor: @unchecked Sendable {
        private let detector: ActiveTileDetector
        private let reader: TileNameReader
        private let stats: ProbeStats
        private let options: Options
        private let startedAt: HostSeconds
        private var lastHistogramAt = 0.0

        init(
            detector: ActiveTileDetector,
            reader: TileNameReader,
            stats: ProbeStats,
            options: Options,
            startedAt: HostSeconds
        ) {
            self.detector = detector
            self.reader = reader
            self.stats = stats
            self.options = options
            self.startedAt = startedAt
        }

        func process(_ image: CGImage, at time: HostSeconds) {
            stats.addFrame()
            let elapsed = max(0, HostClock.now() - startedAt)

            guard let downscaled = RGBAImage(cgImage: image) else {
                printLine("t=\(SpeakerProbeCLI.seconds(elapsed)) none")
                return
            }

            let candidates = detector.detect(downscaled)
            if let best = candidates.first {
                stats.addCandidate()
                let reading = reader.name(in: image, for: best, at: time)
                if let text = reading?.text { stats.addName(text) }
                printLine(
                    "t=\(SpeakerProbeCLI.seconds(elapsed)) shape=\(best.shape.rawValue) rect=\(rect(best.rect))"
                        + " conf=\(String(format: "%.2f", best.confidence)) name=\"\(reading?.text ?? "")\""
                )
                if options.verbose {
                    for candidate in candidates.dropFirst() {
                        printLine("  cand shape=\(candidate.shape.rawValue) rect=\(rect(candidate.rect)) conf=\(String(format: "%.2f", candidate.confidence))")
                    }
                    if let reading {
                        for candidate in reading.candidates where candidate != reading.text {
                            printLine("  ocr \"\(candidate)\"")
                        }
                    }
                }
            } else {
                printLine("t=\(SpeakerProbeCLI.seconds(elapsed)) none")
            }

            if let dumpDir = options.dumpDir {
                dump(image: image, downscaled: downscaled, at: elapsed, to: dumpDir)
            }
        }

        private func dump(image: CGImage, downscaled: RGBAImage, at elapsed: Double, to dir: URL) {
            let url = dir.appendingPathComponent("frame_\(String(format: "%07.1f", elapsed)).png")
            if let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                CGImageDestinationFinalize(destination)
            }

            if elapsed - lastHistogramAt >= 2 {
                lastHistogramAt = elapsed
                printLine(histogram(downscaled, at: elapsed))
            }
        }

        private func histogram(_ image: RGBAImage, at elapsed: Double) -> String {
            var bins = [Int](repeating: 0, count: 36)
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let (hue, saturation, value) = image.hsv(x: x, y: y)
                    if saturation >= 0.4, value >= 0.4 {
                        bins[min(35, Int(hue / 10))] += 1
                    }
                }
            }
            let top = bins.enumerated()
                .filter { $0.element > 0 }
                .sorted { $0.element > $1.element }
                .prefix(5)
            let parts = top.map { "\($0.offset * 10)-\($0.offset * 10 + 10):\($0.element)" }
            let suffix = parts.isEmpty ? "none" : parts.joined(separator: " ")
            return "t=\(SpeakerProbeCLI.seconds(elapsed)) hue-histogram \(suffix)"
        }

        private func rect(_ rect: CGRect) -> String {
            String(format: "%.2f,%.2f,%.2f,%.2f", rect.minX, rect.minY, rect.width, rect.height)
        }
    }

    // MARK: Shared state

    private final class ProbeStats: @unchecked Sendable {
        private let lock = NSLock()
        private var frames = 0
        private var framesWithCandidate = 0
        private var staleEpisodes = 0
        private var nameCounts: [String: Int] = [:]

        func addFrame() { lock.withLock { frames += 1 } }
        func addCandidate() { lock.withLock { framesWithCandidate += 1 } }
        func addStaleEpisode() { lock.withLock { staleEpisodes += 1 } }
        func addName(_ name: String) { lock.withLock { nameCounts[name, default: 0] += 1 } }

        struct Snapshot: Sendable {
            let frames: Int
            let framesWithCandidate: Int
            let staleEpisodes: Int
            let nameCounts: [String: Int]
        }

        func snapshot() -> Snapshot {
            lock.withLock {
                Snapshot(
                    frames: frames,
                    framesWithCandidate: framesWithCandidate,
                    staleEpisodes: staleEpisodes,
                    nameCounts: nameCounts
                )
            }
        }
    }

    /// Tracks whether the window capture is alive so the run loop can restart it.
    private final class StreamState: @unchecked Sendable {
        private let lock = NSLock()
        private var error: Error?
        private var reported = false

        var isDead: Bool { lock.withLock { error != nil } }

        func die(_ error: Error) {
            lock.withLock {
                guard self.error == nil else { return }
                self.error = error
                reported = false
            }
        }

        /// Returns the death reason once, so it is printed a single time.
        func drainDeath() -> Error? {
            lock.withLock {
                guard let error, !reported else { return nil }
                reported = true
                return error
            }
        }

        func revive() {
            lock.withLock {
                error = nil
                reported = false
            }
        }
    }

    // MARK: Options

    private struct Options: Sendable {
        var list = false
        var bundleIDs: Set<String> = []
        var ringHue: Double?
        var hueTolerance: Double?
        var seconds = 120.0
        var verbose = false
        var dumpDir: URL?

        var profile: RingProfile {
            var profile = RingProfile.teams
            if let ringHue { profile.hue = ringHue }
            if let hueTolerance { profile.hueTolerance = hueTolerance }
            return profile
        }

        init(arguments: [String]) throws {
            var iterator = arguments.makeIterator()
            var bundles: [String] = []

            while let flag = iterator.next() {
                switch flag {
                case "--list":
                    list = true
                case "--verbose":
                    verbose = true
                case "--bundle":
                    bundles.append(try Self.value(of: flag, iterator: &iterator))
                case "--ring-hue":
                    ringHue = try Self.number(of: flag, iterator: &iterator, range: 0...360)
                case "--hue-tol":
                    hueTolerance = try Self.number(of: flag, iterator: &iterator, range: 0...180)
                case "--seconds":
                    seconds = try Self.number(of: flag, iterator: &iterator, range: 1...3600)
                case "--dump":
                    dumpDir = URL(fileURLWithPath: (try Self.value(of: flag, iterator: &iterator) as NSString).expandingTildeInPath)
                default:
                    throw UsageError("unknown argument \(flag); \(Self.usage)")
                }
            }

            bundleIDs = Set(bundles.isEmpty ? Array(MeetingWindowLocator.defaultBundleIDs) : bundles)
        }

        private static let usage =
            "usage: --probe-speaker [--list] [--bundle <id>] ... [--ring-hue <deg>] [--hue-tol <deg>] [--seconds <n>] [--verbose] [--dump <dir>]"

        private static func value<I: IteratorProtocol>(of flag: String, iterator: inout I) throws -> String
        where I.Element == String {
            guard let value = iterator.next() else {
                throw UsageError("\(flag) expects a value; \(usage)")
            }
            return value
        }

        private static func number<I: IteratorProtocol>(
            of flag: String, iterator: inout I, range: ClosedRange<Double>
        ) throws -> Double where I.Element == String {
            let raw = try value(of: flag, iterator: &iterator)
            guard let number = Double(raw), range.contains(number) else {
                throw UsageError("\(flag) expects a number in \(range.lowerBound)...\(range.upperBound), got \"\(raw)\"")
            }
            return number
        }
    }

    private struct UsageError: Error, CustomStringConvertible {
        let message: String
        init(_ message: String) { self.message = message }
        var description: String { message }
    }

    // MARK: Output helpers

    private static func printLine(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private static func fail(_ code: Int32, _ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return code
    }
}
