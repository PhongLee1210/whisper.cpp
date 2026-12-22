import Foundation

/// Self-test for `MeetingsModel`: day grouping, selection and loading, title
/// commit, delete and the export/label helpers. Fixtures are written to a
/// throwaway temp folder and the model's `UserDefaults` is a throwaway suite,
/// removed afterwards. `copyMarkdown` and `revealInFinder` touch the pasteboard
/// and Finder and are not exercised here.
@MainActor
enum MeetingsModelSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("sections group by day and exclude the current recording", sectionsCheck()),
            ("select loads the saved transcript and the title draft; nil clears it", selectCheck()),
            ("commitTitle trims, keeps and saves; an empty draft restores the old title", commitTitleCheck()),
            ("deleteSelected removes the folder but never the current recording", deleteCheck()),
            ("markdown export and the duration and expiry labels", labelCheck()),
            ("select and markdown relabel a meeting with speakers.json", relabelCheck()),
            ("separateSpeakersAgain reruns and the labels reload", separationCheck()),
        ]

        var passed = true
        for check in checks {
            if let detail = check.detail {
                print("FAIL \(check.name): \(detail)")
                passed = false
            } else {
                print("PASS \(check.name)")
            }
        }
        return passed
    }

    // MARK: - Fixtures

    private static let day: Double = 86_400

    /// Fixed "now": 21 Dec 2026, 13:00 UTC.
    private static let now: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 21
        components.hour = 13
        components.timeZone = TimeZone(identifier: "UTC")
        return utcCalendar.date(from: components)!
    }()

    /// Gregorian calendar in UTC, so the day grouping does not depend on the machine.
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// `year/month/day hour:minute` in UTC.
    private static func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.timeZone = TimeZone(identifier: "UTC")
        return utcCalendar.date(from: components)!
    }

    private static func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingsModelSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func makeMeta(
        id: String,
        startedAt: Date,
        endedAt: Date? = nil,
        kept: Bool = false,
        title: String? = nil,
        participants: [ParticipantSnapshot] = [ParticipantSnapshot(id: "you", displayName: "You")]
    ) -> MeetingMeta {
        MeetingMeta(
            id: id,
            title: title ?? "Meeting \(id)",
            startedAt: startedAt,
            endedAt: endedAt,
            kept: kept,
            interrupted: false,
            participants: participants,
            model: "tiny.en"
        )
    }

    /// Creates `<root>/<meta.id>/` holding `meta.json`, `segments.jsonl` and,
    /// when given, `speakers.json`.
    @discardableResult
    private static func writeMeeting(
        _ meta: MeetingMeta,
        lines: [MeetingLine] = [],
        speakers: MeetingSpeakers? = nil,
        root: URL
    ) throws -> URL {
        let folder = root.appendingPathComponent(meta.id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MeetingStorage.writeMeta(meta, to: folder)
        var data = Data()
        for line in lines {
            data += try MeetingCodec.encodeLine(line)
        }
        if !data.isEmpty {
            try data.write(to: MeetingStorage.segmentsURL(in: folder))
        }
        if let speakers {
            try MeetingStorage.writeSpeakers(speakers, to: folder)
        }
        return folder
    }

    /// Runs `body` with a model over a fresh temp root and a throwaway defaults
    /// suite, both cleaned up afterwards. `current` decides what the model
    /// treats as the meeting being recorded right now;
    /// `makeDiarization` builds the queue the model runs with.
    private static func withModel(
        current: @escaping () -> String? = { nil },
        makeDiarization: (MeetingLibrary) -> DiarizationQueue? = { _ in nil },
        _ body: (MeetingsModel, URL) throws -> String?
    ) -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "MeetingsModelSelfTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let library = MeetingLibrary(root: root)
        let model = MeetingsModel(
            library: library,
            currentMeetingId: current,
            defaults: defaults,
            diarization: makeDiarization(library)
        )
        do {
            return try body(model, root)
        } catch {
            return "fixture threw \(error)"
        }
    }

    /// Spins the main run loop until `condition` holds or `seconds` pass, so
    /// the diarization queue's main-actor tasks can advance.
    private static func waitUntil(_ condition: () -> Bool, seconds: Double = 2) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    private static func folderExists(root: URL, id: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: root.appendingPathComponent(id, isDirectory: true).path,
            isDirectory: &isDirectory
        )
        return exists && isDirectory.boolValue
    }

    private static func metaOnDisk(root: URL, id: String) -> MeetingMeta? {
        MeetingStorage.readMeta(in: root.appendingPathComponent(id, isDirectory: true))
    }

    // MARK: - sections

    private static func sectionsCheck() -> String? {
        withModel(current: { "current-meeting" }) { model, root in
            try writeMeeting(
                makeMeta(id: "today-9", startedAt: utcDate(2026, 12, 21, 9), endedAt: utcDate(2026, 12, 21, 9, 30)),
                root: root
            )
            try writeMeeting(
                makeMeta(id: "today-8", startedAt: utcDate(2026, 12, 21, 8), endedAt: utcDate(2026, 12, 21, 8, 45)),
                root: root
            )
            try writeMeeting(
                makeMeta(id: "yesterday-15", startedAt: utcDate(2026, 12, 20, 15), endedAt: utcDate(2026, 12, 20, 15, 40)),
                root: root
            )
            try writeMeeting(
                makeMeta(id: "older-10d", startedAt: now.addingTimeInterval(-10 * day), endedAt: now.addingTimeInterval(-10 * day + 600)),
                root: root
            )
            // Newest of all (today 12:00) but the live recording, so it must not appear.
            try writeMeeting(makeMeta(id: "current-meeting", startedAt: utcDate(2026, 12, 21, 12)), root: root)
            model.refresh()

            let sections = model.sections(now: now, calendar: utcCalendar)
            if sections.map(\.title) != ["Today", "Yesterday", "Earlier"] {
                return "sections \(sections.map(\.title))"
            }
            if sections[0].meetings.map(\.id) != ["today-9", "today-8"] {
                return "Today order \(sections[0].meetings.map(\.id))"
            }
            if sections[1].meetings.map(\.id) != ["yesterday-15"] {
                return "Yesterday \(sections[1].meetings.map(\.id))"
            }
            if sections[2].meetings.map(\.id) != ["older-10d"] {
                return "Earlier \(sections[2].meetings.map(\.id))"
            }
            return nil
        }
    }

    // MARK: - select

    private static func selectCheck() -> String? {
        withModel { model, root in
            let meta = makeMeta(
                id: "two-speakers",
                startedAt: utcDate(2026, 12, 21, 9),
                endedAt: utcDate(2026, 12, 21, 9, 5),
                participants: [
                    ParticipantSnapshot(id: "you", displayName: "You"),
                    ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
                ]
            )
            try writeMeeting(meta, lines: [
                .segment(SegmentLine(t: 0, d: 2, ch: "me", spk: "you", text: "Hello there")),
                .segment(SegmentLine(t: 5, d: 2, ch: "them", spk: "remote-2", text: "Hi yourself")),
            ], root: root)
            model.refresh()

            model.select("two-speakers")
            if model.selectedId != "two-speakers" { return "selectedId \(String(describing: model.selectedId))" }
            if model.selectedMeta?.title != meta.title { return "selectedMeta \(String(describing: model.selectedMeta))" }
            if model.lines.count != 2 { return "lines \(model.lines.count)" }
            if model.transcript?.turns.count != 2 {
                return "turns \(String(describing: model.transcript?.turns.count))"
            }
            if model.titleDraft != meta.title { return "titleDraft \(model.titleDraft)" }

            model.ui.filter = "you"
            model.ui.searchQuery = "hello"
            model.select("two-speakers")
            if model.ui.filter != nil { return "filter survived a reselect" }
            if !model.ui.searchQuery.isEmpty { return "query survived a reselect" }

            model.select(nil)
            if model.selectedId != nil { return "selectedId survived deselect" }
            if model.selectedMeta != nil { return "selectedMeta survived deselect" }
            if model.transcript != nil { return "transcript survived deselect" }
            if !model.lines.isEmpty { return "lines survived deselect" }
            return nil
        }
    }

    // MARK: - commitTitle

    private static func commitTitleCheck() -> String? {
        withModel { model, root in
            try writeMeeting(
                makeMeta(id: "rename-me", startedAt: utcDate(2026, 12, 21, 9), endedAt: utcDate(2026, 12, 21, 9, 2), title: "Old title"),
                root: root
            )
            model.refresh()
            model.select("rename-me")

            model.titleDraft = "  Planning "
            model.commitTitle()
            guard let saved = metaOnDisk(root: root, id: "rename-me") else { return "meta unreadable after commit" }
            if saved.title != "Planning" { return "disk title \(saved.title)" }
            if saved.kept != true { return "kept \(saved.kept) after commit" }
            if model.library.meetings.first(where: { $0.id == "rename-me" })?.title != "Planning" {
                return "library title was not updated"
            }
            if model.selectedMeta?.title != "Planning" { return "selectedMeta title was not updated" }

            model.titleDraft = "   "
            model.commitTitle()
            guard let unchanged = metaOnDisk(root: root, id: "rename-me") else { return "meta unreadable after empty commit" }
            if unchanged.title != "Planning" { return "empty draft changed the title to \(unchanged.title)" }
            if unchanged.kept != true { return "empty draft reset kept" }
            if model.titleDraft != "Planning" { return "titleDraft not restored: \(model.titleDraft)" }
            return nil
        }
    }

    // MARK: - deleteSelected

    private static func deleteCheck() -> String? {
        var currentId: String?
        return withModel(current: { currentId }) { model, root in
            try writeMeeting(
                makeMeta(id: "delete-me", startedAt: utcDate(2026, 12, 21, 9), endedAt: utcDate(2026, 12, 21, 9, 12)),
                root: root
            )
            try writeMeeting(makeMeta(id: "live-one", startedAt: utcDate(2026, 12, 21, 10)), root: root)
            model.refresh()

            model.select("delete-me")
            if model.selectedId != "delete-me" { return "selection did not take" }
            if model.transcript == nil { return "no transcript loaded for the selection" }
            model.confirmingDelete = true

            model.deleteSelected()
            if folderExists(root: root, id: "delete-me") { return "delete left the folder behind" }
            if model.library.meetings.map(\.id) != ["live-one"] {
                return "delete left the entry behind: \(model.library.meetings.map(\.id))"
            }
            if model.selectedId != nil || model.transcript != nil { return "delete did not clear the selection" }
            if model.confirmingDelete { return "delete did not clear the confirmation" }

            currentId = "live-one"
            model.select("live-one")
            if model.selectedId != "live-one" { return "the current recording did not select" }
            if model.transcript != nil { return "the current recording loaded a saved transcript" }

            model.deleteSelected()
            if !folderExists(root: root, id: "live-one") { return "the current recording was deleted" }
            if model.library.meetings.map(\.id) != ["live-one"] {
                return "the current recording vanished from the list"
            }
            if model.selectedId != "live-one" { return "the current selection was cleared" }
            return nil
        }
    }

    // MARK: - labels and markdown

    private static func labelCheck() -> String? {
        withModel { model, root in
            let started = utcDate(2026, 12, 21, 9)
            try writeMeeting(
                makeMeta(id: "label-me", startedAt: started, endedAt: started.addingTimeInterval(125), title: "Label check"),
                root: root
            )
            model.refresh()
            model.select("label-me")

            guard let markdown = model.markdown() else { return "markdown is nil" }
            if !markdown.hasPrefix("# Label check\n") {
                return "markdown prefix \(String(markdown.prefix(40)))"
            }

            let twoMinutes = makeMeta(id: "d-125", startedAt: started, endedAt: started.addingTimeInterval(125))
            if MeetingsModel.durationLabel(twoMinutes) != "2 min" {
                return "125s -> \(MeetingsModel.durationLabel(twoMinutes))"
            }
            let halfMinute = makeMeta(id: "d-30", startedAt: started, endedAt: started.addingTimeInterval(30))
            if MeetingsModel.durationLabel(halfMinute) != "<1 min" {
                return "30s -> \(MeetingsModel.durationLabel(halfMinute))"
            }
            let overHour = makeMeta(id: "d-3900", startedAt: started, endedAt: started.addingTimeInterval(3900))
            if MeetingsModel.durationLabel(overHour) != "1 h 5 min" {
                return "3900s -> \(MeetingsModel.durationLabel(overHour))"
            }
            let neverClosed = makeMeta(id: "d-open", startedAt: started)
            if MeetingsModel.durationLabel(neverClosed) != "—" {
                return "open meeting -> \(MeetingsModel.durationLabel(neverClosed))"
            }

            let draft5d = makeMeta(id: "draft-5d", startedAt: now.addingTimeInterval(-5 * day))
            if model.expiryLabel(draft5d, now: now) != "Expires in 2d" {
                return "5-day draft -> \(String(describing: model.expiryLabel(draft5d, now: now)))"
            }
            let kept5d = makeMeta(id: "kept-5d", startedAt: now.addingTimeInterval(-5 * day), kept: true)
            if model.expiryLabel(kept5d, now: now) != nil { return "kept meeting has an expiry label" }
            let draft8d = makeMeta(id: "draft-8d", startedAt: now.addingTimeInterval(-8 * day))
            if model.expiryLabel(draft8d, now: now) != "Expires today" {
                return "8-day draft -> \(String(describing: model.expiryLabel(draft8d, now: now)))"
            }
            return nil
        }
    }

    // MARK: - diarized loading

    private static func relabelCheck() -> String? {
        withModel { model, root in
            let meta = makeMeta(
                id: "diarized",
                startedAt: utcDate(2026, 12, 21, 9),
                endedAt: utcDate(2026, 12, 21, 9, 5),
                participants: [
                    ParticipantSnapshot(id: "you", displayName: "You"),
                    ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
                ]
            )
            // Saved the live way: every remote line "remote-2". The sidecar
            // says two different voices spoke them.
            try writeMeeting(meta, lines: [
                .segment(SegmentLine(t: 0, d: 3, ch: "me", spk: "you", text: "Hello there")),
                .segment(SegmentLine(t: 5, d: 3, ch: "them", spk: "remote-2", text: "Hi yourself")),
                .segment(SegmentLine(t: 10, d: 3, ch: "them", spk: "remote-2", text: "Second voice here")),
            ], speakers: MeetingSpeakers(
                engine: "fluidaudio-0.18.8-offline",
                ranAt: utcDate(2026, 12, 21, 9, 6),
                turns: [
                    VoiceTurn(s: 5, e: 8, v: "S1"),
                    VoiceTurn(s: 10, e: 13, v: "S2"),
                ]
            ), root: root)
            model.refresh()

            model.select("diarized")
            let spks = model.lines.compactMap { line -> String? in
                if case .segment(let segment) = line, segment.ch == "them" { return segment.spk }
                return nil
            }
            if spks != ["remote-2", "remote-3"] { return "loaded remote spks \(spks)" }

            guard let transcript = model.transcript else { return "no transcript loaded" }
            if transcript.turns.map(\.speakerId) != ["you", "remote-2", "remote-3"] {
                return "turn speakers \(transcript.turns.map(\.speakerId))"
            }
            if transcript.participant("remote-3")?.displayName != "Speaker 3" {
                return "remote-3 name \(String(describing: transcript.participant("remote-3")?.displayName))"
            }

            guard let markdown = model.markdown() else { return "markdown is nil" }
            if !markdown.contains("**Speaker 3**") { return "markdown lacks Speaker 3 turns" }
            if !markdown.contains("You, Speaker 2, Speaker 3") {
                return "markdown summary names missing: \(markdown.prefix(120))"
            }
            return nil
        }
    }

    // MARK: - speaker separation

    private static func separationCheck() -> String? {
        let fake = DiarizationQueueSelfTest.FakeDiarizer()
        var queueBox: DiarizationQueue?
        let result = withModel(
            makeDiarization: { library in
                let queue = DiarizationQueue(
                    diarizer: fake,
                    library: library,
                    isCapturing: { false },
                    pollInterval: 0.01
                )
                queueBox = queue
                return queue
            }
        ) { model, root in
            // A finished meeting: diarized to two voices on disk.
            var meta = makeMeta(
                id: "separate-me",
                startedAt: utcDate(2026, 12, 21, 9),
                endedAt: utcDate(2026, 12, 21, 9, 5),
                participants: [
                    ParticipantSnapshot(id: "you", displayName: "You"),
                    ParticipantSnapshot(id: "remote-2", displayName: "Others"),
                ]
            )
            meta.diarization = .done
            try writeMeeting(meta, lines: [
                .segment(SegmentLine(t: 0, d: 3, ch: "me", spk: "you", text: "Hello there")),
                .segment(SegmentLine(t: 5, d: 3, ch: "them", spk: "others", text: "Hi yourself")),
                .segment(SegmentLine(t: 10, d: 3, ch: "them", spk: "others", text: "Second voice here")),
            ], speakers: MeetingSpeakers(
                engine: "fluidaudio-0.18.8-offline",
                ranAt: utcDate(2026, 12, 21, 9, 6),
                turns: [
                    VoiceTurn(s: 5, e: 8, v: "S1"),
                    VoiceTurn(s: 10, e: 13, v: "S2"),
                ]
            ), root: root)
            // Reruns need saved audio to exist.
            try Data([0x00]).write(
                to: root.appendingPathComponent("separate-me/\(MeetingAudioRecorder.systemFileName)"))

            queueBox?.onDiarized = { [weak model] id in
                model?.diarizationDidChange(id: id)
            }

            model.refresh()
            model.select("separate-me")

            // Statuses of meetings that are not the selected one.
            var pending = makeMeta(id: "pending-x", startedAt: utcDate(2026, 12, 21, 8))
            pending.diarization = .pending
            if model.diarizationSuffix(pending) != " · Separating speakers…" {
                return "pending suffix \(String(describing: model.diarizationSuffix(pending)))"
            }
            var running = makeMeta(id: "running-x", startedAt: utcDate(2026, 12, 21, 8))
            running.diarization = .running
            if model.diarizationSuffix(running) != " · Separating speakers…" {
                return "running suffix \(String(describing: model.diarizationSuffix(running)))"
            }
            var failed = makeMeta(id: "failed-x", startedAt: utcDate(2026, 12, 21, 8))
            failed.diarization = .failed
            if model.diarizationSuffix(failed) != " · ⚠︎" {
                return "failed suffix \(String(describing: model.diarizationSuffix(failed)))"
            }
            if model.diarizationSuffix(meta) != nil {
                return "done suffix \(String(describing: model.diarizationSuffix(meta)))"
            }
            if let banner = model.diarizationBanner {
                return "done banner \(banner)"
            }
            if let banner = model.diarizationBanner(for: failed) {
                if !banner.showRetry || banner.text != "Couldn't separate speakers" {
                    return "failed banner \(banner)"
                }
            }

            if !model.canSeparateSpeakers { return "canSeparateSpeakers is false while idle" }

            // Rerun with a single voice covering both lines.
            fake.stub([VoiceTurn(s: 5, e: 13, v: "S9")])
            model.separateSpeakersAgain()

            let collapsed = {
                model.speakerParticipants?.map(\.displayName) == ["You", "Speaker 2"]
                    && model.transcript?.participant("remote-3") == nil
            }
            if !waitUntil(collapsed) {
                return "labels did not reload after the rerun: "
                    + "\(String(describing: model.speakerParticipants?.map(\.displayName)))"
            }
            let spks = model.lines.compactMap { line -> String? in
                if case .segment(let segment) = line, segment.ch == "them" { return segment.spk }
                return nil
            }
            if spks != ["remote-2", "remote-2"] { return "rerun spks \(spks)" }
            return nil
        }
        return result
    }
}
