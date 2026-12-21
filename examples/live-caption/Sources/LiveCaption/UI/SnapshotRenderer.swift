import AppKit
import SwiftUI

final class FakeEngine: CaptionEngine, @unchecked Sendable {
    var emit: (@Sendable (CaptionEvent) -> Void)?
    func start(sources: Set<Speaker>, onEvent: @escaping @Sendable (CaptionEvent) -> Void) async throws { emit = onEvent }
    func setSource(_ speaker: Speaker, enabled: Bool) async {}
    func requestCommit(_ speaker: Speaker) async {}
    func stop() async {}
}

@MainActor
enum Snapshot {
    static let defaults: UserDefaults = {
        let d = UserDefaults(suiteName: "snapshot")!
        d.removePersistentDomain(forName: "snapshot")
        return d
    }()

    static func png<V: View>(_ view: V, _ size: NSSize, _ path: String, dark: Bool = false, fixedHeight: Bool = false) {
        let host = NSHostingView(
            rootView: view
                .environment(\.colorScheme, dark ? .dark : .light)
                .defaultAppStorage(defaults)
        )
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        if !fixedHeight {
            let fit = host.fittingSize
            host.frame.size.height = max(fit.height, 10)
            win.setContentSize(host.frame.size)
            host.layoutSubtreeIfNeeded()
        }
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        print("wrote \(path) \(host.frame.size)")
    }

    /// The conversation from the spec's script: (speaker index, m:ss, text, interim).
    private static let conversation: [(Int, String, String, String?)] = [
        (1, "0:12", "Quick recap before we start: the checkout fix went to staging last night, and the Japan build is waiting on QA.", nil),
        (0, "0:31", "I saw that. Is the discount bug still blocking, or did the patch cover it?", nil),
        (2, "0:47", "The patch covers the cart page. The confirmation email still shows the old price, so I opened a ticket for it.", nil),
        (1, "1:05", "Okay. Add me to that ticket and I’ll take the email template.", nil),
        (3, "1:18", "One more thing: the payment sandbox credentials expire Friday. We need someone from the platform team to rotate them.", nil),
        (4, "1:42", "I can ping them after this call.", nil),
        (4, "1:49", "Do we have a fallback if they can’t get to it before Friday?", nil),
        (2, "2:03", "We can extend the old key by a week. Not ideal, but it keeps QA unblocked.", nil),
        (5, "2:20", "Then let’s plan the Japan release for Tuesday and keep Monday for refinement.", nil),
        (1, "2:36", "Works for me. I’ll update the board and share the checklist", "with everyone once the"),
    ]

    /// A store with N people (You + N-1 remotes) holding the spec conversation.
    static func speakerStore(people: Int) -> CaptionStore {
        let resolver = FakeSpeakerResolver(remoteCount: people - 1)
        let store = CaptionStore(engine: FakeEngine(), resolver: resolver, defaults: defaults)
        let transcript = store.transcript
        transcript.begin(at: 0)
        transcript.syncRoster(resolver.roster)
        for (index, time, text, interim) in conversation {
            let parts = time.split(separator: ":").compactMap { Double($0) }
            let start = parts[0] * 60 + parts[1]
            let who = index % people
            let channel: Speaker = who == 0 ? .me : .them
            let entry = who == 0 ? RosterEntry.you : resolver.roster[who - 1]
            let segment = SegmentTime(start: start, end: start + 5)
            transcript.applyCommit(channel, text: text, segment: segment, speaker: entry)
            if let interim {
                transcript.applyPartial(channel, text: interim, segment: SegmentTime(start: start + 5, end: start + 7), speaker: entry)
                transcript.applyLevel(0.08, for: entry.id)
            }
        }
        return store
    }

    static func speakerSnapshots(dir: String) {
        defaults.set(15.0, forKey: CaptionAppearance.fontSizeKey)
        defaults.set(0.9, forKey: CaptionAppearance.backgroundOpacityKey)
        let backdrop = LinearGradient(
            colors: [Color(hex: 0x2B4C7E), Color(hex: 0xD9A05B), Color(hex: 0xE9EEF3)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )

        func render(_ name: String, _ store: CaptionStore) {
            let isLog = store.ui.mode == .log
            let width = (isLog ? SpeakerTokens.logWidth : SpeakerTokens.compactWidth) + 40
            let view = SpeakerOverlayRoot(store: store)
                .environment(\.forcesGlassFallback, true)
                .frame(height: isLog ? 620 : nil)
                .fixedSize(horizontal: false, vertical: !isLog)
                .padding(20)
                .background(backdrop)
            png(view, NSSize(width: width, height: isLog ? 660 : 10), "\(dir)/\(name).png", dark: true, fixedHeight: isLog)
        }

        for people in [2, 6, 9] {
            let store = speakerStore(people: people)
            store.ui.mode = .log
            render("speaker-log-n\(people)", store)
        }

        let filtered = speakerStore(people: 9)
        filtered.ui.mode = .log
        filtered.ui.filter = "remote-8"
        render("speaker-log-filter-empty", filtered)

        let unlocked = speakerStore(people: 1)
        unlocked.ui.mode = .log
        unlocked.overlayLocked = false
        render("speaker-log-unlocked-n1", unlocked)

        let locked = speakerStore(people: 6)
        locked.ui.mode = .log
        locked.overlayLocked = true
        render("speaker-log-locked", locked)

        for people in [2, 6, 9] {
            let store = speakerStore(people: people)
            store.ui.mode = .compact
            render("speaker-compact-n\(people)", store)
        }
    }

    /// Coach card over a short decision talk, rules only (no model in snapshots).
    static func coachSnapshot(dir: String) {
        let transcript = TranscriptStore()
        transcript.begin(at: 0)
        let anna = RosterEntry(id: "remote-anna", displayName: "Anna")
        let lines = [
            "The main problem is the sync service. It was built for ten thousand users and we now have sixty thousand.",
            "We can patch the current service, about three weeks, or rebuild it on the new queue, about two months.",
            "So I need a recommendation from the platform side. Should we patch now or go with the rebuild?",
        ]
        for (index, line) in lines.enumerated() {
            let start = Double(index) * 20
            transcript.applyCommit(.them, text: line, segment: SegmentTime(start: start, end: start + 18), speaker: anna)
        }
        let coach = CoachState(transcript: transcript, modelFactory: { .failure(.message("snapshot")) })
        coach.refresh()
        png(CoachCardView(coach: coach, hotKeyLabel: "⌃⌥K"), NSSize(width: CoachCardView.width, height: 200), "\(dir)/coach-card.png", dark: true)
    }

    static func run(dir: String) async {
        _ = NSApplication.shared
        let d = defaults
        let engine = FakeEngine()
        let store = CaptionStore(engine: engine, defaults: d)
        let popover = NSSize(width: DesignTokens.Popover.width, height: 300)

        func popoverPNG(_ name: String, dark: Bool = false) {
            png(
                ControlPopoverView(store: store)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.forcesGlassFallback, true),
                popover,
                "\(dir)/\(name)",
                dark: dark
            )
        }

        popoverPNG("popover-stopped.png")
        await store.start()
        popoverPNG("popover-running.png")
        popoverPNG("popover-running-dark.png", dark: true)

        speakerSnapshots(dir: dir)

        store.themEnabled = false; store.meEnabled = false
        await store.stop()
        popoverPNG("popover-nosource.png")
        coachSnapshot(dir: dir)
        exit(0)
    }
}
