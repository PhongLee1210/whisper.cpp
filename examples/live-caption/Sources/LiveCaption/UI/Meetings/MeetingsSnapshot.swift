import AppKit
import Foundation
import SwiftUI

/// Snapshot of the Meetings window. Three fixture meetings are written under a
/// throwaway temp root — a kept one from today with a full two-speaker
/// transcript, a draft from yesterday and an interrupted draft from three days
/// ago — and the kept one is selected. The `CaptionStore` reuses the fake
/// engine from `SnapshotRenderer.swift` and points its recorder at the same
/// temp root; it is never started, so no recording row appears and nothing can
/// ever reach `~/Documents/Meetings`.
@MainActor
enum MeetingsSnapshot {
    static func render(dir: String) async {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("lc-snapshot-meetings-window", isDirectory: true)
        try? fileManager.removeItem(at: root)
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try? fileManager.createDirectory(
            at: URL(fileURLWithPath: dir),
            withIntermediateDirectories: true
        )

        // The model's view state (its overlay ui) must not leak anywhere.
        let suiteName = "lc-snapshot-meetings"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? fileManager.removeItem(at: root)
        }

        // TranscriptList reads its font size through @AppStorage.
        Snapshot.defaults.set(15.0, forKey: CaptionAppearance.fontSizeKey)

        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let earlier = calendar.date(byAdding: .day, value: -3, to: today) ?? today

        // 1. Kept today: two speakers, four segments and a capture gap.
        let keptStart = today.addingTimeInterval(9 * 3600 + 32 * 60)
        let keptId = MeetingCodec.folderName(startedAt: keptStart, id4: "7c1a")
        let kept = MeetingMeta(
            id: keptId,
            title: "Roadmap review",
            startedAt: keptStart,
            endedAt: keptStart.addingTimeInterval(42 * 60),
            kept: true,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You"),
                ParticipantSnapshot(id: "remote-2", displayName: "Priya"),
            ],
            model: "tiny.en"
        )
        let keptLines: [MeetingLine] = [
            .segment(SegmentLine(
                t: 0, d: 4.2, ch: Speaker.me.rawValue, spk: ParticipantIDs.you,
                text: "Morning — quick roadmap check before QA signs off."
            )),
            .segment(SegmentLine(
                t: 6.5, d: 5, ch: Speaker.them.rawValue, spk: "remote-2",
                text: "Sure. The payments rewrite passed staging last night."
            )),
            .segment(SegmentLine(
                t: 17, d: 5.5, ch: Speaker.me.rawValue, spk: ParticipantIDs.you,
                text: "Nice. That leaves the refund flow as the only blocker."
            )),
            .gap(GapLine(gap: 26, d: 9)),
            .segment(SegmentLine(
                t: 35, d: 6.8, ch: Speaker.them.rawValue, spk: "remote-2",
                text: "I’ll take the refund flow and hand it back by Thursday."
            )),
        ]

        // 2. Draft yesterday, still inside the 7-day retention window.
        let draftStart = yesterday.addingTimeInterval(15 * 3600 + 5 * 60)
        let draft = MeetingMeta(
            id: MeetingCodec.folderName(startedAt: draftStart, id4: "0e5f"),
            title: MeetingStorage.defaultTitle(for: draftStart),
            startedAt: draftStart,
            endedAt: draftStart.addingTimeInterval(25 * 60),
            kept: false,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You"),
                ParticipantSnapshot(id: "remote-4", displayName: "Sam"),
            ],
            model: "tiny.en"
        )
        let draftLines: [MeetingLine] = [
            .segment(SegmentLine(
                t: 0, d: 4, ch: Speaker.them.rawValue, spk: "remote-4",
                text: "The onboarding screens are ready for review."
            )),
            .segment(SegmentLine(
                t: 8.5, d: 5, ch: Speaker.me.rawValue, spk: ParticipantIDs.you,
                text: "I’ll look at them right after standup."
            )),
        ]

        // 3. Interrupted draft three days ago, ending where its last line did.
        let brokenStart = earlier.addingTimeInterval(14 * 3600 + 12 * 60)
        let brokenLines: [MeetingLine] = [
            .segment(SegmentLine(
                t: 0, d: 3.5, ch: Speaker.them.rawValue, spk: "remote-2",
                text: "Okay, sharing my screen now."
            )),
            .segment(SegmentLine(
                t: 9, d: 4, ch: Speaker.me.rawValue, spk: ParticipantIDs.you,
                text: "Still loading on my end."
            )),
        ]
        let broken = MeetingMeta(
            id: MeetingCodec.folderName(startedAt: brokenStart, id4: "3b9d"),
            title: MeetingStorage.defaultTitle(for: brokenStart),
            startedAt: brokenStart,
            endedAt: brokenStart.addingTimeInterval(MeetingStorage.lastOffset(of: brokenLines)),
            kept: false,
            interrupted: true,
            participants: [ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You")],
            model: "tiny.en"
        )

        do {
            try writeMeeting(kept, lines: keptLines, root: root)
            try writeMeeting(draft, lines: draftLines, root: root)
            try writeMeeting(broken, lines: brokenLines, root: root)
        } catch {
            print("meetings snapshot: fixture error: \(error.localizedDescription)")
            return
        }

        let library = MeetingLibrary(root: root)
        library.scan()
        guard library.meetings.count == 3 else {
            print("meetings snapshot: expected 3 meetings, found \(library.meetings.count)")
            return
        }

        let model = MeetingsModel(library: library, currentMeetingId: { nil }, defaults: defaults)
        model.select(keptId)

        // Never started: no live row, and the recorder only ever writes under
        // the temp root.
        let store = CaptionStore(
            engine: FakeEngine(),
            defaults: Snapshot.defaults,
            recorder: MeetingRecorder(root: root)
        )

        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings.png")
        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings-dark.png", dark: true)
    }

    /// `<root>/<meta.id>/meta.json` and `segments.jsonl`, the layout
    /// `MeetingLibrary` reads back.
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
}
