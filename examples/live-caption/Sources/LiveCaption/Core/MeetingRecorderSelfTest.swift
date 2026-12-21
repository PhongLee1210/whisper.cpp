import Foundation

/// Self-test for `MeetingRecorder`: one full meeting lifecycle on a temp
/// root, checking that lines are readable before `end(at:)` (incremental
/// writes), that meta updates reach disk, and that folders are unique.
@MainActor
enum MeetingRecorderSelfTest {
    static func run() -> Bool {
        var passed = true

        func report(_ name: String, _ detail: String?) {
            if let detail {
                print("FAIL \(name): \(detail)")
                passed = false
            } else {
                print("PASS \(name)")
            }
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingRecorderSelfTest-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

            let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
            let recorder = MeetingRecorder(root: root)

            report("recorder begin creates the folder, meta and empty segments file", try beginCheck(recorder, startedAt))
            report("appended segments and gaps are readable before end", try appendCheck(recorder))
            report("end stamps endedAt, writes participants and stops recording", try endCheck(recorder, startedAt))
            report("rename after end sets the title and kept, and keep is idempotent", try renameKeepCheck(recorder))
            report("two begins with the same startedAt make two folders", try distinctFoldersCheck(root, startedAt))
        } catch {
            print("FAIL meeting recorder lifecycle threw: \(error)")
            passed = false
        }

        try? FileManager.default.removeItem(at: root)
        return passed
    }

    /// Check 1: begin creates the folder, meta decodes with the expected
    /// defaults, and the folder name is a `yyyy-MM-dd_HHmm_` + 4 hex chars.
    private static func beginCheck(_ recorder: MeetingRecorder, _ startedAt: Date) throws -> String? {
        try recorder.begin(startedAt: startedAt, sessionStartHost: 1000, model: "ggml-small")

        guard let folder = recorder.folder else { return "recorder.folder is nil" }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "folder \(folder.lastPathComponent) does not exist"
        }
        guard let meta = MeetingStorage.readMeta(in: folder) else { return "meta.json does not decode" }
        if let endedAt = meta.endedAt { return "endedAt is \(endedAt)" }
        if meta.kept { return "kept is true" }
        if meta.interrupted { return "interrupted is true" }
        if meta.title != MeetingStorage.defaultTitle(for: startedAt) { return "title \(meta.title)" }
        if meta.model != "ggml-small" { return "model \(meta.model)" }
        if !meta.participants.isEmpty { return "participants \(meta.participants)" }
        if meta.id != folder.lastPathComponent { return "meta.id \(meta.id) != folder name" }

        let prefix = MeetingCodec.folderName(startedAt: startedAt, id4: "")
        let name = folder.lastPathComponent
        guard name.hasPrefix(prefix), name.count == prefix.count + 4 else {
            return "folder name \(name) is not \(prefix) + 4 chars"
        }
        let id4 = name.suffix(4)
        if !id4.allSatisfy({ "0123456789abcdef".contains($0) }) {
            return "id4 \(id4) is not lowercase hex"
        }

        let segmentsURL = MeetingStorage.segmentsURL(in: folder)
        guard let data = try? Data(contentsOf: segmentsURL), data.isEmpty else {
            return "segments.jsonl is not an empty file"
        }

        if !recorder.isRecording { return "isRecording is false" }
        if recorder.lineCount != 0 { return "lineCount \(recorder.lineCount)" }
        if recorder.meta != meta { return "in-memory meta does not match meta.json" }
        return nil
    }

    /// Check 2: three appends are on disk (and readable) before end().
    private static func appendCheck(_ recorder: MeetingRecorder) throws -> String? {
        try recorder.appendSegment(SegmentTime(start: 1001, end: 1003), channel: .them, speakerId: "remote-2", text: "Hello there")
        try recorder.appendSegment(SegmentTime(start: 1004, end: 1005), channel: .me, speakerId: "you", text: "Hi right back")
        try recorder.appendGap(start: 1006, end: 1010)

        guard let folder = recorder.folder else { return "folder is nil" }
        let lines = MeetingStorage.readLines(in: folder)
        if lines.count != 3 { return "expected 3 lines before end, got \(lines.count)" }

        guard case let .segment(first) = lines[0] else { return "line 0 is not a segment" }
        if first.t != 1.0 { return "first t \(first.t)" }
        if first.d != 2.0 { return "first d \(first.d)" }
        if first.ch != "them" { return "first ch \(first.ch)" }
        if first.spk != "remote-2" { return "first spk \(first.spk)" }
        if first.text != "Hello there" { return "first text \(first.text)" }

        guard case let .segment(second) = lines[1] else { return "line 1 is not a segment" }
        if second.t != 4.0 { return "second t \(second.t)" }
        if second.d != 1.0 { return "second d \(second.d)" }
        if second.ch != "me" { return "second ch \(second.ch)" }
        if second.spk != "you" { return "second spk \(second.spk)" }
        if second.text != "Hi right back" { return "second text \(second.text)" }

        guard case let .gap(gap) = lines[2] else { return "line 2 is not a gap" }
        if gap.gap != 6.0 { return "gap \(gap.gap)" }
        if gap.d != 4.0 { return "gap d \(gap.d)" }

        if recorder.lineCount != 3 { return "lineCount \(recorder.lineCount)" }
        return nil
    }

    /// Check 3: updateParticipants + end write endedAt and participants;
    /// appends after end are no-ops.
    private static func endCheck(_ recorder: MeetingRecorder, _ startedAt: Date) throws -> String? {
        recorder.updateParticipants([
            ParticipantSnapshot(id: "you", displayName: "You"),
            ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
        ])

        let endedAt = startedAt.addingTimeInterval(60)
        try recorder.end(at: endedAt)

        if recorder.isRecording { return "isRecording is still true" }
        if recorder.meta == nil { return "meta was dropped on end" }
        guard let folder = recorder.folder else { return "folder is nil" }
        guard let meta = MeetingStorage.readMeta(in: folder) else { return "meta.json does not decode after end" }
        if meta.endedAt != endedAt { return "endedAt \(String(describing: meta.endedAt))" }
        if meta.participants != [
            ParticipantSnapshot(id: "you", displayName: "You"),
            ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
        ] {
            return "participants \(meta.participants)"
        }

        try recorder.appendSegment(SegmentTime(start: 1010, end: 1011), channel: .them, speakerId: "remote-2", text: "ignored")
        try recorder.appendGap(start: 1012, end: 1014)
        let lines = MeetingStorage.readLines(in: folder)
        if lines.count != 3 { return "expected 3 lines after end, got \(lines.count)" }
        if recorder.lineCount != 3 { return "lineCount \(recorder.lineCount) after end" }
        return nil
    }

    /// Check 4: rename after end trims the title and sets kept; keep() twice
    /// changes nothing.
    private static func renameKeepCheck(_ recorder: MeetingRecorder) throws -> String? {
        try recorder.rename("  Weekly sync ")

        guard let folder = recorder.folder else { return "folder is nil" }
        guard let meta = MeetingStorage.readMeta(in: folder) else { return "meta.json does not decode after rename" }
        if meta.title != "Weekly sync" { return "title \(meta.title)" }
        if !meta.kept { return "kept is false after rename" }

        try recorder.keep()
        try recorder.keep()
        guard let afterKeeps = MeetingStorage.readMeta(in: folder) else { return "meta.json does not decode after keep" }
        if afterKeeps != meta { return "keep was not idempotent: \(afterKeeps)" }
        if recorder.meta?.title != "Weekly sync" { return "in-memory title \(recorder.meta?.title ?? "nil")" }
        return nil
    }

    /// Check 5: two begins with the same startedAt land in two different
    /// folders, each with its own meta.json.
    private static func distinctFoldersCheck(_ root: URL, _ startedAt: Date) throws -> String? {
        let first = MeetingRecorder(root: root)
        try first.begin(startedAt: startedAt, sessionStartHost: 0, model: "ggml-small")
        let second = MeetingRecorder(root: root)
        try second.begin(startedAt: startedAt, sessionStartHost: 0, model: "ggml-small")

        guard let folderA = first.folder, let folderB = second.folder else { return "a folder is nil" }
        if folderA == folderB { return "both begins used \(folderA.lastPathComponent)" }
        if MeetingStorage.readMeta(in: folderA) == nil { return "\(folderA.lastPathComponent) has no meta.json" }
        if MeetingStorage.readMeta(in: folderB) == nil { return "\(folderB.lastPathComponent) has no meta.json" }
        if MeetingStorage.readMeta(in: folderA)?.id == MeetingStorage.readMeta(in: folderB)?.id {
            return "the two meta ids match"
        }

        try first.end(at: startedAt)
        try second.end(at: startedAt)
        return nil
    }
}
