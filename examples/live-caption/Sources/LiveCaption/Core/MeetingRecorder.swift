import Foundation

enum MeetingRecorderError: Error {
    case cannotCreateSegmentsFile(URL)
}

/// Appends one meeting to disk incrementally, so a crash loses at most the
/// last line: `meta.json` describes the meeting and `segments.jsonl` grows
/// one JSON line at a time through an open `FileHandle`.
///
/// Callers must call `end(at:)` when the meeting stops. There is no `deinit`
/// on purpose: it cannot touch MainActor state in Swift 6.
@MainActor
final class MeetingRecorder {
    /// Where meeting folders live, e.g. `~/Documents/Meetings`.
    private let root: URL
    private let fileManager: FileManager

    /// Current or last-ended meeting; kept after `end(at:)` so `rename(_:)`
    /// and `keep()` still work.
    private(set) var meta: MeetingMeta?
    private(set) var folder: URL?
    private(set) var isRecording = false
    /// Lines appended in this meeting.
    private(set) var lineCount = 0

    /// Write handle into `segments.jsonl`, open between begin and end.
    private var handle: FileHandle?
    /// Host-clock value that maps to "0 seconds into the meeting".
    private var sessionStartHost: HostSeconds = 0

    init(root: URL = MeetingStorage.defaultRoot, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    /// Creates `<root>/<MeetingCodec.folderName(startedAt:id4:)>/`, writes meta
    /// (kept = false, interrupted = false, endedAt = nil, default title,
    /// participants = []), creates an empty `segments.jsonl` and opens a
    /// FileHandle for appending. `id4` is 4 random lowercase hex chars; if the
    /// folder already exists, another `id4` is picked.
    /// If already recording, ends the current meeting at `startedAt` first.
    func begin(startedAt: Date, sessionStartHost: HostSeconds, model: String) throws {
        if isRecording {
            try end(at: startedAt)
        }

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let name = unusedFolderName(startedAt: startedAt)
        let newFolder = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: newFolder, withIntermediateDirectories: false)

        let newMeta = MeetingMeta(
            id: name,
            title: MeetingStorage.defaultTitle(for: startedAt),
            startedAt: startedAt,
            endedAt: nil,
            kept: false,
            interrupted: false,
            participants: [],
            model: model
        )
        try MeetingStorage.writeMeta(newMeta, to: newFolder)

        let segmentsURL = MeetingStorage.segmentsURL(in: newFolder)
        guard fileManager.createFile(atPath: segmentsURL.path, contents: nil) else {
            throw MeetingRecorderError.cannotCreateSegmentsFile(segmentsURL)
        }
        let newHandle = try FileHandle(forWritingTo: segmentsURL)
        _ = try newHandle.seekToEnd()

        meta = newMeta
        folder = newFolder
        handle = newHandle
        self.sessionStartHost = sessionStartHost
        isRecording = true
        lineCount = 0
    }

    /// Appends one finalized caption: `t` is seconds since the meeting start
    /// (clamped >= 0), `d` the segment duration. No-op when not recording.
    func appendSegment(_ segment: SegmentTime, channel: Speaker, speakerId: String, text: String) throws {
        guard isRecording, let handle else { return }
        let line = SegmentLine(
            t: max(0, segment.start - sessionStartHost),
            d: segment.duration,
            ch: channel.rawValue,
            spk: speakerId,
            text: text
        )
        try handle.write(contentsOf: try MeetingCodec.encodeLine(.segment(line)))
        lineCount += 1
    }

    /// Appends one stretch of silence: `gap` is seconds since the meeting
    /// start (clamped >= 0), `d` is `max(0, end - start)`. No-op when not recording.
    func appendGap(start: HostSeconds, end: HostSeconds) throws {
        guard isRecording, let handle else { return }
        let line = GapLine(
            gap: max(0, start - sessionStartHost),
            d: max(0, end - start)
        )
        try handle.write(contentsOf: try MeetingCodec.encodeLine(.gap(line)))
        lineCount += 1
    }

    /// Replaces `meta.participants` in memory only; it reaches disk with the
    /// next `end(at:)`, `rename(_:)` or `keep()`. Safe when not recording.
    func updateParticipants(_ participants: [ParticipantSnapshot]) {
        meta?.participants = participants
    }

    /// `synchronize()`s and closes the handle, sets `endedAt` and writes meta
    /// atomically. `isRecording` becomes false. No-op when not recording.
    func end(at date: Date) throws {
        guard isRecording else { return }
        if let handle {
            try handle.synchronize()
            try handle.close()
        }
        handle = nil
        isRecording = false
        meta?.endedAt = date
        if let meta, let folder {
            try MeetingStorage.writeMeta(meta, to: folder)
        }
    }

    /// Sets the title (trimmed; the whole call is ignored when the trimmed
    /// title is empty) and `kept = true`, then rewrites meta. Works during
    /// and after recording.
    func rename(_ title: String) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var updated = meta, let folder else { return }
        updated.title = trimmed
        updated.kept = true
        meta = updated
        try MeetingStorage.writeMeta(updated, to: folder)
    }

    /// `kept = true`, rewrites meta. Idempotent.
    func keep() throws {
        guard var updated = meta, let folder else { return }
        updated.kept = true
        meta = updated
        try MeetingStorage.writeMeta(updated, to: folder)
    }

    /// `yyyy-MM-dd_HHmm_<id4>` that does not exist yet, with a random
    /// 4-lowercase-hex-char `id4`.
    private func unusedFolderName(startedAt: Date) -> String {
        while true {
            let id4 = String(format: "%04x", UInt16.random(in: .min ... .max))
            let name = MeetingCodec.folderName(startedAt: startedAt, id4: id4)
            if !fileManager.fileExists(atPath: root.appendingPathComponent(name).path) {
                return name
            }
        }
    }
}
