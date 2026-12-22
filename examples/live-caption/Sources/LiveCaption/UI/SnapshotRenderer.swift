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

    /// Snapshot stores record meetings into a throwaway folder, never
    /// `~/Documents/Meetings`; `run(dir:)` wipes it before and after.
    static let meetingsRoot: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("lc-snapshot-meetings", isDirectory: true)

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

    /// Renders `view` in a real titled window so the title bar and the SwiftUI
    /// toolbar are drawn too. The window is fully transparent (alpha 0), so it
    /// never appears on screen; this draws the window's own views and does not
    /// capture the screen.
    static func windowPNG<V: View>(_ view: V, _ path: String, size: NSSize = NSSize(width: 1000, height: 620), dark: Bool = false) async {
        NSApplication.shared.setActivationPolicy(.accessory)  // harness only: no Dock icon
        let controller = NSHostingController(
            rootView: view
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.forcesGlassFallback, true)
                .defaultAppStorage(Snapshot.defaults)
        )
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "Meetings"
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.alphaValue = 0
        window.setContentSize(size)
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(800))
        guard let frameView = window.contentView?.superview else { return }
        frameView.layoutSubtreeIfNeeded()
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("wrote \(path) \(frameView.bounds.size)")
        window.orderOut(nil)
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
        let store = CaptionStore(
            engine: FakeEngine(),
            resolver: resolver,
            defaults: defaults,
            recorder: MeetingRecorder(root: meetingsRoot)
        )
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

    /// The sample meeting note: a design review with one risk the user's own
    /// speech already covered.
    static let noteText = """
    playbook: design-review
    # Goals
    - Recommend one option for the sync service
    # Risks
    - Warm-up time doubles first requests
    # Questions to ask
    - Who owns the migration script?
    """

    /// A note store in the throwaway snapshot folder, never the user's.
    static func snapshotNotes() -> NoteStore {
        NoteStore(root: meetingsRoot, text: noteText)
    }

    /// Playbooks without any user overrides, for popover and window snapshots.
    static func snapshotPlaybooks() -> [Playbook] {
        PlaybookLibrary(userRoot: meetingsRoot.appendingPathComponent("no-playbooks")).all()
    }

    /// Coach card over a short decision talk with a meeting note: chip row,
    /// open items (one auto-marked by the user's own speech), rules only (no
    /// model in snapshots).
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
        // One of the user's own turns, so the agenda auto-marks a covered item.
        transcript.applyCommit(
            .me,
            text: "On the warm-up side, the first requests already double after a deploy.",
            segment: SegmentTime(start: 70, end: 78),
            speaker: RosterEntry.you
        )

        let notes = snapshotNotes()
        let agenda = AgendaTracker()
        agenda.reset(items: notes.parsed.items, sessionStart: 0)
        agenda.autoMark(myUtterances: CoachState.utterances(from: transcript), items: notes.parsed.items)

        let coach = CoachState(
            transcript: transcript,
            notes: notes,
            agenda: agenda,
            playbooks: PlaybookLibrary(userRoot: meetingsRoot.appendingPathComponent("no-playbooks")),
            modelFactory: { .failure(.message("snapshot")) }
        )
        coach.refresh()
        png(CoachCardView(coach: coach, hotKeyLabel: "⌃⌥K"), NSSize(width: CoachCardView.width, height: 200), "\(dir)/coach-card.png", dark: true)
    }

    /// The note window: playbook picked, template inserted, one item typed.
    static func noteSnapshot(dir: String) {
        let notes = snapshotNotes()
        let playbooks = PlaybookLibrary(userRoot: meetingsRoot.appendingPathComponent("no-playbooks")).all()
        png(
            NoteWindowView(notes: notes, playbooks: playbooks)
                .background(Color(nsColor: .windowBackgroundColor)),
            NSSize(width: 560, height: 660),
            "\(dir)/note-window.png",
            fixedHeight: true
        )
    }

    static func run(dir: String) async {
        _ = NSApplication.shared
        try? FileManager.default.removeItem(at: meetingsRoot)
        let d = defaults
        let engine = FakeEngine()
        let store = CaptionStore(engine: engine, defaults: d, recorder: MeetingRecorder(root: meetingsRoot))
        let popover = NSSize(width: DesignTokens.Popover.width, height: 300)

        let notes = snapshotNotes()
        let playbooks = PlaybookLibrary(userRoot: meetingsRoot.appendingPathComponent("no-playbooks")).all()
        func popoverPNG(_ name: String, dark: Bool = false) {
            png(
                ControlPopoverView(store: store, notes: notes, playbooks: playbooks)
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
        noteSnapshot(dir: dir)

        // The meeting just saved by Stop: say one line, stop, show the row.
        store.themEnabled = true; store.meEnabled = true
        await store.start()
        engine.emit?(
            .commit(.them, "Snapshot line", SegmentTime(start: HostClock.now(), end: HostClock.now() + 2))
        )
        try? await Task.sleep(for: .milliseconds(100))
        await store.stop()
        popoverPNG("popover-saved.png")
        popoverPNG("popover-saved-dark.png", dark: true)
        await MeetingsSnapshot.render(dir: dir)

        try? FileManager.default.removeItem(at: meetingsRoot)
        exit(0)
    }
}
