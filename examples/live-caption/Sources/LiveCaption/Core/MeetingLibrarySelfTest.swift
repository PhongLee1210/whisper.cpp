import Foundation

/// Self-test for `MeetingLibrary`: purge, recover, scan, save/delete and daysUntilPurge.
/// Every check builds its fixtures in a throwaway folder under the system temp directory.
@MainActor
enum MeetingLibrarySelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("purge deletes only old drafts, keeping kept and recent meetings", purgeCheck()),
            ("purge never deletes the excluded current meeting", purgeExcludedCheck()),
            ("recover closes open meetings at the last line", recoverCheck()),
            ("scan sorts newest first and skips unreadable metas", scanCheck()),
            ("save updates disk and the list; delete removes both", saveDeleteCheck()),
            ("daysUntilPurge rounds up and is nil for kept meetings", daysUntilPurgeCheck()),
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

    /// Fixed "now" so the day arithmetic in every check is exact.
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static let day: Double = 86_400

    // MARK: - Fixtures

    private static func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingLibrarySelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func makeMeta(
        id: String,
        startedAt: Date,
        endedAt: Date? = nil,
        kept: Bool = false
    ) -> MeetingMeta {
        MeetingMeta(
            id: id,
            title: "Meeting \(id)",
            startedAt: startedAt,
            endedAt: endedAt,
            kept: kept,
            interrupted: false,
            participants: [ParticipantSnapshot(id: "you", displayName: "You")],
            model: "tiny.en"
        )
    }

    /// Creates `<root>/<meta.id>/` holding `meta.json` and `segments.jsonl`.
    @discardableResult
    private static func writeMeeting(
        _ meta: MeetingMeta,
        lines: [MeetingLine] = [],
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
        return folder
    }

    private static func folderExists(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    private static func metaOnDisk(id: String, root: URL) -> MeetingMeta? {
        MeetingStorage.readMeta(in: root.appendingPathComponent(id, isDirectory: true))
    }

    // MARK: - purge

    private static func purgeCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let old = now.addingTimeInterval(-8 * day)
        let recent = now.addingTimeInterval(-day)
        do {
            try writeMeeting(makeMeta(id: "a-draft-old", startedAt: old, endedAt: old.addingTimeInterval(60)), root: root)
            try writeMeeting(makeMeta(id: "b-kept-old", startedAt: old, endedAt: old.addingTimeInterval(60), kept: true), root: root)
            try writeMeeting(makeMeta(id: "c-draft-new", startedAt: recent, endedAt: recent.addingTimeInterval(60)), root: root)
        } catch {
            return "fixture threw \(error)"
        }

        MeetingLibrary(root: root).purge(now: now, excluding: nil)

        if folderExists(root.appendingPathComponent("a-draft-old", isDirectory: true)) {
            return "the 8-day-old draft survived the purge"
        }
        if !folderExists(root.appendingPathComponent("b-kept-old", isDirectory: true)) {
            return "the kept 8-day-old meeting was purged"
        }
        if !folderExists(root.appendingPathComponent("c-draft-new", isDirectory: true)) {
            return "the 1-day-old draft was purged"
        }
        return nil
    }

    private static func purgeExcludedCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let old = now.addingTimeInterval(-8 * day)
        do {
            try writeMeeting(makeMeta(id: "x-current", startedAt: old), root: root)
            try writeMeeting(makeMeta(id: "y-other", startedAt: old), root: root)
        } catch {
            return "fixture threw \(error)"
        }

        MeetingLibrary(root: root).purge(now: now, excluding: "x-current")

        if !folderExists(root.appendingPathComponent("x-current", isDirectory: true)) {
            return "the excluded current meeting was purged"
        }
        if folderExists(root.appendingPathComponent("y-other", isDirectory: true)) {
            return "the other old draft survived the purge"
        }
        return nil
    }

    // MARK: - recover

    private static func recoverCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let start = now.addingTimeInterval(-3_600)
        do {
            try writeMeeting(
                makeMeta(id: "d-open", startedAt: start),
                lines: [
                    .segment(SegmentLine(t: 10, d: 5, ch: "them", spk: "remote-2", text: "Hello")),
                    .gap(GapLine(gap: 20, d: 3)),
                ],
                root: root
            )
            try writeMeeting(makeMeta(id: "e-current", startedAt: start), root: root)
            try writeMeeting(makeMeta(id: "f-closed", startedAt: start, endedAt: start.addingTimeInterval(90)), root: root)
            try writeMeeting(makeMeta(id: "g-empty", startedAt: start), root: root)
        } catch {
            return "fixture threw \(error)"
        }

        MeetingLibrary(root: root).recover(excluding: "e-current")

        guard let d = metaOnDisk(id: "d-open", root: root) else { return "d-open meta unreadable after recover" }
        if d.endedAt?.timeIntervalSince(start) != 23 { return "d-open endedAt \(String(describing: d.endedAt)), expected start + 23s" }
        if d.interrupted != true { return "d-open was not marked interrupted" }

        guard let e = metaOnDisk(id: "e-current", root: root) else { return "e-current meta unreadable after recover" }
        if e.endedAt != nil { return "e-current endedAt was set" }
        if e.interrupted { return "e-current was marked interrupted" }

        guard let f = metaOnDisk(id: "f-closed", root: root) else { return "f-closed meta unreadable after recover" }
        if f.endedAt != start.addingTimeInterval(90) { return "f-closed endedAt \(String(describing: f.endedAt)) was modified" }
        if f.interrupted { return "f-closed was marked interrupted" }

        guard let g = metaOnDisk(id: "g-empty", root: root) else { return "g-empty meta unreadable after recover" }
        if g.endedAt != start { return "g-empty endedAt \(String(describing: g.endedAt)), expected start + 0s" }
        if g.interrupted != true { return "g-empty was not marked interrupted" }
        return nil
    }

    // MARK: - scan

    private static func scanCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            try writeMeeting(makeMeta(id: "old-meeting", startedAt: now.addingTimeInterval(-2 * day)), root: root)
            try writeMeeting(makeMeta(id: "newest-meeting", startedAt: now), root: root)
            try writeMeeting(makeMeta(id: "mid-meeting", startedAt: now.addingTimeInterval(-day)), root: root)

            let garbage = root.appendingPathComponent("garbage", isDirectory: true)
            try FileManager.default.createDirectory(at: garbage, withIntermediateDirectories: true)
            try Data("{not json".utf8).write(to: MeetingStorage.metaURL(in: garbage))

            try Data("loose".utf8).write(to: root.appendingPathComponent("loose-file.txt"))
        } catch {
            return "fixture threw \(error)"
        }

        let library = MeetingLibrary(root: root)
        library.scan()
        if library.meetings.map(\.id) != ["newest-meeting", "mid-meeting", "old-meeting"] {
            return "scan order \(library.meetings.map(\.id))"
        }

        let empty = MeetingLibrary(root: root.appendingPathComponent("missing-root", isDirectory: true))
        empty.scan()
        if !empty.meetings.isEmpty { return "missing root produced \(empty.meetings.count) meetings" }
        return nil
    }

    // MARK: - save and delete

    private static func saveDeleteCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        var first = makeMeta(id: "save-me", startedAt: now.addingTimeInterval(-day), endedAt: now, kept: true)
        let second = makeMeta(id: "save-new", startedAt: now)
        do {
            try writeMeeting(first, root: root)
            try writeMeeting(second, root: root)
        } catch {
            return "fixture threw \(error)"
        }

        let library = MeetingLibrary(root: root)
        library.scan()
        if library.meetings.map(\.id) != ["save-new", "save-me"] {
            return "initial scan order \(library.meetings.map(\.id))"
        }

        first.title = "Renamed"
        do {
            try library.save(first)
        } catch {
            return "save threw \(error)"
        }
        if library.meetings.map(\.id) != ["save-new", "save-me"] {
            return "save changed the list to \(library.meetings.map(\.id))"
        }
        if library.meetings.first(where: { $0.id == "save-me" })?.title != "Renamed" {
            return "meetings still has the old title"
        }
        if metaOnDisk(id: "save-me", root: root)?.title != "Renamed" {
            return "disk meta still has the old title"
        }

        let third = makeMeta(id: "save-third", startedAt: now.addingTimeInterval(-2 * day))
        do {
            try library.save(third)
        } catch {
            return "save threw \(error)"
        }
        if library.meetings.map(\.id) != ["save-new", "save-me", "save-third"] {
            return "insert order \(library.meetings.map(\.id))"
        }
        if !folderExists(root.appendingPathComponent("save-third", isDirectory: true)) {
            return "save did not create the meeting folder"
        }

        // Diarization sidecars and saved audio must go with the folder.
        let doomed = root.appendingPathComponent("save-me", isDirectory: true)
        do {
            try Data("{\"schema\":1}".utf8).write(to: MeetingStorage.speakersURL(in: doomed))
            try Data([0x00]).write(to: doomed.appendingPathComponent(MeetingAudioRecorder.systemFileName))
        } catch {
            return "fixture threw \(error)"
        }

        do {
            try library.delete(id: "save-me")
        } catch {
            return "delete threw \(error)"
        }
        if folderExists(doomed) {
            return "delete left the folder behind"
        }
        if FileManager.default.fileExists(atPath: MeetingStorage.speakersURL(in: doomed).path) {
            return "delete left speakers.json behind"
        }
        if FileManager.default.fileExists(atPath: doomed.appendingPathComponent(MeetingAudioRecorder.systemFileName).path) {
            return "delete left system.m4a behind"
        }
        if library.meetings.map(\.id) != ["save-new", "save-third"] {
            return "delete left the entry behind: \(library.meetings.map(\.id))"
        }
        return nil
    }

    // MARK: - daysUntilPurge

    private static func daysUntilPurgeCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let cases: [(age: Double, kept: Bool, expected: Int?)] = [
            (5 * day, false, 2),
            (6.5 * day, false, 1),
            (5 * day, true, nil),
            (8 * day, false, 0),
        ]
        let library = MeetingLibrary(root: root)
        for testCase in cases {
            let meta = makeMeta(
                id: "d-\(Int(testCase.age))-\(testCase.kept)",
                startedAt: now.addingTimeInterval(-testCase.age),
                kept: testCase.kept
            )
            let actual = library.daysUntilPurge(meta, now: now)
            if actual != testCase.expected {
                return "age \(testCase.age / day)d kept \(testCase.kept): \(String(describing: actual)), expected \(String(describing: testCase.expected))"
            }
        }
        return nil
    }
}
