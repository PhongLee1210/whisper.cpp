import AppKit
import Foundation

/// `--ui-fixture`: the real overlay window and coach hotkey on a fake engine,
/// for `scripts/ui-e2e.swift` to drive with real mouse and key events.
/// Uses its own defaults suite and a temp meetings folder, so it never
/// touches the user's settings, window position or saved meetings. Streams
/// fake captions so clicks are tested while the window is updating, and
/// logs main-thread hitches (stalls over 50 ms) to stdout.
@MainActor
enum UIFixture {
    private static var keep: [AnyObject] = []

    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let suite = "local.livecaption.uifixture"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "meeting.saveAudio")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lc-uifixture-meetings", isDirectory: true)
        try? FileManager.default.removeItem(at: root)

        let resolver = FakeSpeakerResolver(remoteCount: 2)
        let store = CaptionStore(
            engine: FakeEngine(),
            resolver: resolver,
            defaults: defaults,
            recorder: MeetingRecorder(root: root)
        )
        let coach = CoachState(transcript: store.transcript)
        let toggleCoach: @MainActor () -> Void = { [weak store, weak coach] in
            guard let store, let coach else { return }
            let opening = !store.ui.showsCoach
            store.ui.showsCoach = opening
            if opening { coach.refresh() }
            store.overlayVisible = true
            print("EVENT coach \(opening ? "open" : "close")"); fflush(stdout)
        }
        let controller = OverlayPanelController(
            store: store, coach: coach, onToggleCoach: toggleCoach, defaults: defaults
        )
        let hotKey = GlobalHotKey(
            keyCode: GlobalHotKey.coach.keyCode, modifiers: GlobalHotKey.coach.modifiers, action: toggleCoach
        )
        MeetingsWindowBridge.open = { print("EVENT open-meetings"); fflush(stdout) }
        keep = [store, coach, controller, resolver]
        if let hotKey { keep.append(hotKey) } else { print("EVENT hotkey-registration-failed") }

        Task { @MainActor in
            await store.start()
            store.transcript.syncRoster(resolver.roster)
            print("READY pid=\(ProcessInfo.processInfo.processIdentifier)")
            fflush(stdout)
            await stream(store, resolver)
        }
        startHitchMonitor()
        app.run()
        exit(0)
    }

    private static let lines: [(Int, String)] = [
        (1, "Quick recap before we start: the checkout fix went to staging last night."),
        (0, "Is the discount bug still blocking, or did the patch cover it?"),
        (2, "The patch covers the cart page. The confirmation email still shows the old price."),
        (1, "Add me to that ticket and I'll take the email template."),
        (2, "The payment sandbox credentials expire Friday, someone needs to rotate them."),
        (0, "I can ping the platform team after this call."),
    ]

    /// Word-by-word partials then a commit, looping until stopped, roughly
    /// the update rate of real captions.
    private static func stream(_ store: CaptionStore, _ resolver: FakeSpeakerResolver) async {
        var index = 0
        while true {
            let (who, text) = lines[index % lines.count]
            index += 1
            let channel: Speaker = who == 0 ? .me : .them
            let entry = who == 0 ? RosterEntry.you : resolver.roster[who - 1]
            let words = text.split(separator: " ")
            let start = HostClock.now()
            for count in 1...words.count {
                guard store.isRunning else { return }
                if store.isPaused { try? await Task.sleep(for: .milliseconds(120)); continue }
                let partial = words.prefix(count).joined(separator: " ")
                let segment = SegmentTime(start: start, end: HostClock.now())
                store.transcript.applyPartial(channel, text: partial, segment: segment, speaker: entry)
                store.transcript.applyLevel(0.08, for: entry.id)
                try? await Task.sleep(for: .milliseconds(120))
            }
            guard store.isRunning else { return }
            store.transcript.applyCommit(
                channel, text: text, segment: SegmentTime(start: start, end: HostClock.now()), speaker: entry
            )
        }
    }

    /// A 10 ms main-queue timer; a late fire means the main thread was busy.
    private static func startHitchMonitor() {
        var last = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
            let now = CFAbsoluteTimeGetCurrent()
            let gap = (now - last) * 1000
            last = now
            if gap > 50 {
                print("HITCH \(Int(gap)) at \(String(format: "%.2f", now))")
                fflush(stdout)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        startStallSampler()
    }

    /// Off-main watchdog: when the main thread has not answered for 500 ms,
    /// runs `sample` on this process once per stall (LC_STALL_DIR set), so
    /// the stuck stack is caught while it is stuck.
    nonisolated private static func startStallSampler() {
        guard let dir = ProcessInfo.processInfo.environment["LC_STALL_DIR"] else { return }
        let thread = Thread {
            let pid = ProcessInfo.processInfo.processIdentifier
            var count = 0
            while true {
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + 0.5) == .timedOut {
                    count += 1
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                    p.arguments = ["\(pid)", "1", "1", "-file", "\(dir)/stall-\(count).txt"]
                    p.standardOutput = FileHandle.nullDevice
                    p.standardError = FileHandle.nullDevice
                    try? p.run()
                    p.waitUntilExit()
                    answered.wait()
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        thread.start()
    }
}
