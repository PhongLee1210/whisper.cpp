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
        let fontSize = CaptionAppearance.fontSize(in: defaults)

        /// Renders the one-window overlay at its real geometry for a state.
        func render(_ name: String, _ store: CaptionStore, coach: CoachState? = nil) {
            let size = OverlayGeometry.contentSize(
                showsTranscript: store.ui.showsTranscript,
                showsCoach: store.ui.showsCoach,
                fontSize: fontSize,
                visibleWidth: 1400,
                hasLiveContent: store.transcript.hasLiveContent
            )
            let view = SpeakerOverlayRoot(store: store, coach: coach ?? CoachState(transcript: store.transcript))
                .environment(\.forcesGlassFallback, true)
                .frame(width: size.width, height: size.height)
                .padding(20)
                .background(backdrop)
            png(view, NSSize(width: size.width + 40, height: size.height + 40), "\(dir)/\(name).png", dark: true, fixedHeight: true)
        }

        // Waiting for the first words: icon-only listening cue, compact slot.
        let waiting = speakerStore(people: 2)
        waiting.transcript.begin(at: 0)
        waiting.ui.showsTranscript = false
        waiting.ui.showsCoach = false
        render("overlay-bar-empty", waiting)

        // The bar: previous line above the live text.
        let bar = speakerStore(people: 2)
        bar.ui.showsTranscript = false
        bar.ui.showsCoach = false
        render("overlay-bar", bar)

        // More speakers in the call: the header key grows.
        let barMany = speakerStore(people: 6)
        barMany.ui.showsTranscript = false
        barMany.ui.showsCoach = false
        render("overlay-bar-n6", barMany)

        // Transcript open: color-rule rows, no previous line in the slot.
        let transcript = speakerStore(people: 6)
        transcript.ui.showsTranscript = true
        transcript.ui.showsCoach = false
        render("overlay-transcript", transcript)

        // Coach drawer alone: full window width.
        let coachAlone = speakerStore(people: 2)
        coachAlone.ui.showsTranscript = false
        coachAlone.ui.showsCoach = true
        render("overlay-coach", coachAlone, coach: snapshotCoach(transcript: coachAlone.transcript))

        // Transcript and coach side by side: coach fixed at 290 pt.
        let both = speakerStore(people: 2)
        both.ui.showsTranscript = true
        both.ui.showsCoach = true
        render("overlay-both", both, coach: snapshotCoach(transcript: both.transcript))

        // After Stop: "Stopped" header, "Open in Meetings" controls.
        let stopped = speakerStore(people: 2)
        stopped.ui.showsTranscript = false
        stopped.ui.showsCoach = false
        render("overlay-stopped", stopped)

        // Filtered to one speaker.
        let filtered = speakerStore(people: 9)
        filtered.ui.showsTranscript = true
        filtered.ui.showsCoach = false
        filtered.ui.filter = "remote-8"
        render("overlay-filtered", filtered)

        // Searching: field open with a query.
        let searching = speakerStore(people: 6)
        searching.ui.showsTranscript = true
        searching.ui.showsCoach = false
        searching.ui.isSearching = true
        searching.ui.searchQuery = "QA"
        render("overlay-searching", searching)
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

    /// A coach state over a transcript and the sample note, with a built
    /// rules-only card (no model in snapshots).
    static func snapshotCoach(transcript: TranscriptStore) -> CoachState {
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
        return coach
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

        let coach = snapshotCoach(transcript: transcript)
        png(
            CoachCardView(coach: coach, hotKeyLabel: "⌃⌥K")
                .frame(width: OverlayGeometry.coachWidth)
                .speakerSurface(cornerRadius: SpeakerTokens.overlayRadius)
                .environment(\.forcesGlassFallback, true),
            NSSize(width: OverlayGeometry.coachWidth + 40, height: 200),
            "\(dir)/coach-card.png",
            dark: true
        )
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

    /// `--overlay-probe`: measures the real overlay layout without showing a
    /// window or touching audio. Part A drives the actual panel through
    /// `applyFrame` (panel hidden); Part B reads the SwiftUI root's natural
    /// size per state and font, on the real OS (Liquid Glass path included).
    static func overlayProbe() -> Never {
        _ = NSApplication.shared
        let realFontSize = CaptionAppearance.fontSize(in: .standard)
        print("== part A: controller path (font \(realFontSize), real defaults) ==")
        for (t, c, empty) in [(false, false, false), (true, false, false), (false, false, true), (true, true, false)] {
            let store = speakerStore(people: 2)
            if empty { store.transcript.begin(at: 0) }
            store.ui.showsTranscript = t
            store.ui.showsCoach = c
            store.overlayVisible = false
            let controller = OverlayPanelController(store: store, coach: CoachState(transcript: store.transcript))
            controller.applyFrame()
            let layout = controller.debugLayout
            let want = OverlayGeometry.contentSize(
                showsTranscript: t, showsCoach: c, fontSize: realFontSize, visibleWidth: 1400,
                hasLiveContent: !empty
            )
            print(
                "state (\(t),\(c)) empty=\(empty): panel \(Int(layout.panelFrame.width))x\(Int(layout.panelFrame.height))"
                + " hosting \(Int(layout.hostingFrame.width))x\(Int(layout.hostingFrame.height))"
                + " hostingFitting \(Int(layout.hostingFitting.width))x\(Int(layout.hostingFitting.height))"
                + " expected \(Int(want.width))x\(Int(want.height))"
            )
        }

        print("== part B: SwiftUI natural size (snapshot defaults, real glass path) ==")
        for fontSize in [14.0, 16.0, 20.0] {
            defaults.set(fontSize, forKey: CaptionAppearance.fontSizeKey)
            for (t, c, empty, fallback) in [
                (false, false, false, false), (false, false, true, false), (true, false, false, false),
                (true, true, false, false), (true, false, false, true),
            ] {
                let store = speakerStore(people: 2)
                if empty { store.transcript.begin(at: 0) }
                store.ui.showsTranscript = t
                store.ui.showsCoach = c
                let root = SpeakerOverlayRoot(store: store, coach: CoachState(transcript: store.transcript))
                    .environment(\.forcesGlassFallback, fallback)
                    .defaultAppStorage(defaults)
                let host = NSHostingView(rootView: root)
                host.appearance = NSAppearance(named: .darkAqua)
                host.layoutSubtreeIfNeeded()
                let fit = host.fittingSize
                let want = OverlayGeometry.contentSize(
                    showsTranscript: t, showsCoach: c, fontSize: fontSize, visibleWidth: 1400,
                    hasLiveContent: !empty
                )
                // Width is intrinsic here (text given infinite space); only
                // the height must match, since the window drives width.
                let verdict = abs(fit.height - want.height) < 1.5 ? "ok" : "MISMATCH"
                print(
                    "font \(Int(fontSize)) state (\(t),\(c)) empty=\(empty) fallback=\(fallback):"
                    + " fitting \(Int(fit.width))x\(Int(fit.height)) expected \(Int(want.width))x\(Int(want.height)) \(verdict)"
                )
            }
        }
        exit(0)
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
