import Foundation

/// Self-test for `MeetingMarkdown`: the golden render, `clock` formats and the
/// interrupted header. Every check renders from fixtures written to a
/// throwaway folder under the system temp directory, removed afterwards.
@MainActor
enum MeetingMarkdownSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("golden render of a saved meeting", goldenCheck()),
            ("clock formats for m:ss and h:mm:ss", clockCheck()),
            ("interrupted meeting with no participants", interruptedCheck()),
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

    private static let utc = TimeZone(identifier: "UTC")!

    // MARK: - Fixtures

    private static func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingMarkdownSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Writes `meta.json` and `segments.jsonl` into `<root>/<meta.id>/`, the
    /// same layout `MeetingStorage` reads back from.
    private static func writeMeeting(_ meta: MeetingMeta, lines: [MeetingLine], root: URL) throws {
        let folder = root.appendingPathComponent(meta.id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MeetingStorage.writeMeta(meta, to: folder)
        var data = Data()
        for line in lines {
            data += try MeetingCodec.encodeLine(line)
        }
        try data.write(to: MeetingStorage.segmentsURL(in: folder))
    }

    /// Reads the meeting back from disk: a real export renders what was saved.
    private static func renderFromDisk(folder: URL) -> String? {
        guard let meta = MeetingStorage.readMeta(in: folder) else { return nil }
        return MeetingMarkdown.render(meta: meta, lines: MeetingStorage.readLines(in: folder), timeZone: utc)
    }

    // MARK: - Checks

    private static func goldenCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let start = Date(timeIntervalSince1970: 1_766_309_400)
        let meta = MeetingMeta(
            id: "2025-12-21_0930_ab12",
            title: "Weekly sync",
            startedAt: start,
            endedAt: start.addingTimeInterval(125),
            kept: true,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: "you", displayName: "You"),
                ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
            ],
            model: "tiny.en"
        )
        let lines: [MeetingLine] = [
            .segment(SegmentLine(t: 0, d: 2, ch: "them", spk: "remote-2", text: "Hello there.")),
            .segment(SegmentLine(t: 2.5, d: 1, ch: "them", spk: "remote-2", text: "How are you?")),
            .gap(GapLine(gap: 4, d: 42)),
            .segment(SegmentLine(t: 50, d: 3, ch: "me", spk: "you", text: "Fine, thanks.")),
            .segment(SegmentLine(t: 65, d: 2, ch: "them", spk: "remote-2", text: "Great.")),
        ]

        do {
            try writeMeeting(meta, lines: lines, root: root)
        } catch {
            return "fixture threw \(error)"
        }
        if MeetingStorage.readLines(in: root.appendingPathComponent(meta.id, isDirectory: true)) != lines {
            return "saved lines did not round-trip"
        }
        guard let markdown = renderFromDisk(folder: root.appendingPathComponent(meta.id, isDirectory: true)) else {
            return "saved meta.json is unreadable"
        }

        let expected = """
# Weekly sync

Sun 21 Dec 2025, 09:30 · 2 min · You, Speaker 2

**Speaker 2** (0:00): Hello there. How are you?

_— gap 0:42 —_

**You** (0:50): Fine, thanks.

**Speaker 2** (1:05): Great.
""" + "\n"

        if markdown != expected {
            return "render mismatch:\n--- expected ---\n\(expected)--- actual ---\n\(markdown)"
        }
        return nil
    }

    private static func clockCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let cases: [(seconds: Double, expected: String)] = [
            (0, "0:00"),
            (59.9, "0:59"),
            (61, "1:01"),
            (3725, "1:02:05"),
            (-3, "0:00"),
        ]
        for testCase in cases {
            let actual = MeetingMarkdown.clock(testCase.seconds)
            if actual != testCase.expected {
                return "\(testCase.seconds) -> \(actual), expected \(testCase.expected)"
            }
        }
        return nil
    }

    private static func interruptedCheck() -> String? {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let meta = MeetingMeta(
            id: "2025-12-21_0930_cd34",
            title: "Dropped call",
            startedAt: Date(timeIntervalSince1970: 1_766_309_400),
            endedAt: nil,
            kept: false,
            interrupted: true,
            participants: [],
            model: "tiny.en"
        )
        // lastOffset = 15.5 + 80 = 95.5 s, so the duration falls back to 1 min.
        let lines: [MeetingLine] = [
            .segment(SegmentLine(t: 5, d: 10, ch: "me", spk: "you", text: "Can you hear me?")),
            .gap(GapLine(gap: 15.5, d: 80)),
        ]

        do {
            try writeMeeting(meta, lines: lines, root: root)
        } catch {
            return "fixture threw \(error)"
        }
        guard let markdown = renderFromDisk(folder: root.appendingPathComponent(meta.id, isDirectory: true)) else {
            return "saved meta.json is unreadable"
        }

        let expected = """
# Dropped call

Sun 21 Dec 2025, 09:30 · 1 min

_Interrupted recording._

**You** (0:05): Can you hear me?

_— gap 1:20 —_
""" + "\n"

        if markdown != expected {
            return "render mismatch:\n--- expected ---\n\(expected)--- actual ---\n\(markdown)"
        }
        return nil
    }
}
