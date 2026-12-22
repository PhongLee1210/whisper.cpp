import Foundation
import Observation

/// Lists saved meetings and does the launch-time housekeeping: recover interrupted
/// meetings, purge expired drafts, then scan. Listing reads only `meta.json` files;
/// no timers run here.
@MainActor
@Observable
final class MeetingLibrary {
    /// All saved meetings under `root`, sorted by `startedAt`, newest first.
    private(set) var meetings: [MeetingMeta] = []

    /// Folder that holds one subfolder per saved meeting.
    let root: URL

    private let fileManager: FileManager

    init(root: URL = MeetingStorage.defaultRoot, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    /// Reads `<root>/*/meta.json` (direct subfolders only), skipping folders without a
    /// readable meta. A missing root yields an empty list without throwing.
    func scan() {
        meetings = subfolders()
            .compactMap { MeetingStorage.readMeta(in: $0) }
            .sorted(by: Self.sortsBefore)
    }

    /// Closes every open meeting except `currentId`: `interrupted = true` and
    /// `endedAt = startedAt + end of the last recorded line` (0 when there are no lines).
    /// Writes each updated meta back to disk.
    func recover(excluding currentId: String?) {
        for folder in subfolders() {
            guard var meta = MeetingStorage.readMeta(in: folder),
                  meta.endedAt == nil,
                  meta.id != currentId
            else { continue }
            meta.interrupted = true
            meta.endedAt = meta.startedAt.addingTimeInterval(
                MeetingStorage.lastOffset(of: MeetingStorage.readLines(in: folder))
            )
            try? MeetingStorage.writeMeta(meta, to: folder)
        }
    }

    /// Deletes folders whose meta has `kept == false` and `startedAt` older than
    /// `MeetingStorage.draftRetention`. Kept meetings, the folder whose id is
    /// `currentId`, and folders without a readable meta are never touched.
    func purge(now: Date, excluding currentId: String?) {
        let cutoff = now.addingTimeInterval(-MeetingStorage.draftRetention)
        for folder in subfolders() {
            guard let meta = MeetingStorage.readMeta(in: folder) else { continue }
            if meta.kept || meta.startedAt >= cutoff { continue }
            if meta.id == currentId || folder.lastPathComponent == currentId { continue }
            try? fileManager.removeItem(at: folder)
        }
    }

    /// `recover(excluding: nil)`, `purge(now:, excluding: nil)`, `scan()`.
    /// Called once at app launch.
    func runLaunchTasks(now: Date = Date()) {
        recover(excluding: nil)
        purge(now: now, excluding: nil)
        scan()
    }

    /// `<root>/<id>`.
    func folder(for id: String) -> URL {
        root.appendingPathComponent(id, isDirectory: true)
    }

    /// Lines of one saved meeting, relabelled when its `speakers.json` sidecar
    /// exists, plus the participants those labels imply. This is the single
    /// load choke point: `segments.jsonl` is never rewritten, and every
    /// display path (`TranscriptStore.load`, the Meetings window, Copy as
    /// Markdown) relabels through here, so the relabel can be undone and
    /// rerun by deleting the sidecar. `participants` is nil when there is no
    /// sidecar, meaning callers keep `meta.participants` as saved.
    func load(id: String) -> (lines: [MeetingLine], participants: [ParticipantSnapshot]?) {
        let folder = folder(for: id)
        let lines = MeetingStorage.readLines(in: folder)
        guard let speakers = MeetingStorage.readSpeakers(in: folder) else {
            return (lines, nil)
        }
        let relabelled = SpeakerRelabeler.apply(lines: lines, turns: speakers.turns)
        return (relabelled.lines, relabelled.participants)
    }

    /// `load(id:).lines`: all lines of the meeting's `segments.jsonl`
    /// (relabelled when diarized); a missing file reads as empty.
    func loadLines(id: String) -> [MeetingLine] {
        load(id: id).lines
    }

    /// Writes the meta atomically and updates or inserts it in `meetings`,
    /// keeping the `startedAt`-descending sort order.
    func save(_ meta: MeetingMeta) throws {
        let folder = folder(for: meta.id)
        if !fileManager.fileExists(atPath: folder.path) {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try MeetingStorage.writeMeta(meta, to: folder)

        meetings.removeAll { $0.id == meta.id }
        let index = meetings.firstIndex(where: { !Self.sortsBefore($0, meta) }) ?? meetings.endIndex
        meetings.insert(meta, at: index)
    }

    /// Removes the folder and drops the meeting from `meetings`.
    func delete(id: String) throws {
        let folder = folder(for: id)
        if fileManager.fileExists(atPath: folder.path) {
            try fileManager.removeItem(at: folder)
        }
        meetings.removeAll { $0.id == id }
    }

    /// Days until a draft is purged (rounded up, at least 0); nil for kept meetings.
    func daysUntilPurge(_ meta: MeetingMeta, now: Date) -> Int? {
        guard !meta.kept else { return nil }
        let remaining = MeetingStorage.draftRetention - now.timeIntervalSince(meta.startedAt)
        return max(0, Int(ceil(remaining / 86_400)))
    }

    /// Sort order of `meetings`: `startedAt` descending, folder id as the tie-break.
    private nonisolated static func sortsBefore(_ a: MeetingMeta, _ b: MeetingMeta) -> Bool {
        if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
        return a.id < b.id
    }

    /// Direct subfolders of `root`; a missing or unreadable root reads as empty.
    private func subfolders() -> [URL] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
    }
}
