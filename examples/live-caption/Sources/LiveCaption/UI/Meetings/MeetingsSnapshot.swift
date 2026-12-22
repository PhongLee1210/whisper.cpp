import AppKit
import Foundation
import SwiftUI

/// Snapshot of the Meetings window. Five fixture meetings are written under
/// a throwaway temp root — a kept one from today diarized into three voices,
/// one mid separation (a real queue holds a fake job on it, so the row shows
/// live progress), one whose separation failed, a draft from yesterday and
/// an interrupted draft from three days ago — and the kept one is selected.
/// The `CaptionStore` reuses the fake engine from `SnapshotRenderer.swift`
/// and points its recorder at the same temp root; it is never started, so
/// no recording row appears and nothing can ever reach
/// `~/Documents/Meetings`.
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

        // 1. Kept today: three voices after diarization, four segments and a
        // capture gap. The sidecar relabels the remote lines to Speaker 2/3/4.
        let keptStart = today.addingTimeInterval(9 * 3600 + 32 * 60)
        let keptId = MeetingCodec.folderName(startedAt: keptStart, id4: "7c1a")
        var kept = MeetingMeta(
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
        kept.diarization = .done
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
            .segment(SegmentLine(
                t: 48, d: 5.5, ch: Speaker.them.rawValue, spk: "remote-2",
                text: "Same here — call it a plan then."
            )),
        ]
        let keptSpeakers = MeetingSpeakers(
            engine: "fluidaudio-0.18.8-offline",
            ranAt: keptStart.addingTimeInterval(42 * 60),
            turns: [
                VoiceTurn(s: 6.5, e: 11.5, v: "S1"),
                VoiceTurn(s: 35, e: 41.8, v: "S2"),
                VoiceTurn(s: 48, e: 53.5, v: "S3"),
            ]
        )

        // 2. Draft today, mid separation: the queue below holds a fake job on
        // it, so the sidebar row shows live progress.
        let runningStart = today.addingTimeInterval(11 * 3600 + 14 * 60)
        let runningId = MeetingCodec.folderName(startedAt: runningStart, id4: "52e7")
        let running = MeetingMeta(
            id: runningId,
            title: MeetingStorage.defaultTitle(for: runningStart),
            startedAt: runningStart,
            endedAt: runningStart.addingTimeInterval(9 * 60),
            kept: false,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You"),
                ParticipantSnapshot(id: "others", displayName: "Others"),
            ],
            model: "tiny.en"
        )
        let runningLines: [MeetingLine] = [
            .segment(SegmentLine(
                t: 0, d: 3.5, ch: Speaker.them.rawValue, spk: "others",
                text: "Okay, sharing my screen now."
            )),
            .segment(SegmentLine(
                t: 9, d: 4, ch: Speaker.me.rawValue, spk: ParticipantIDs.you,
                text: "Still loading on my end."
            )),
        ]

        // 3. Draft today, separation failed: warning mark in the row, banner
        // with Retry when selected.
        let failedStart = today.addingTimeInterval(13 * 3600 + 2 * 60)
        var failed = MeetingMeta(
            id: MeetingCodec.folderName(startedAt: failedStart, id4: "91c4"),
            title: MeetingStorage.defaultTitle(for: failedStart),
            startedAt: failedStart,
            endedAt: failedStart.addingTimeInterval(18 * 60),
            kept: false,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You"),
                ParticipantSnapshot(id: "others", displayName: "Others"),
            ],
            model: "tiny.en"
        )
        failed.diarization = .failed

        // 4. Draft yesterday, still inside the 7-day retention window.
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

        // 5. Interrupted draft three days ago, ending where its last line did.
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
            try writeMeeting(kept, lines: keptLines, speakers: keptSpeakers, root: root)
            try writeMeeting(running, lines: runningLines, root: root)
            // The running fixture needs saved audio for the queue to accept it.
            try Data([0x00]).write(
                to: root.appendingPathComponent("\(runningId)/\(MeetingAudioRecorder.systemFileName)"))
            try writeMeeting(failed, lines: runningLines, root: root)
            try writeMeeting(draft, lines: draftLines, root: root)
            try writeMeeting(broken, lines: brokenLines, root: root)
        } catch {
            print("meetings snapshot: fixture error: \(error.localizedDescription)")
            return
        }

        let library = MeetingLibrary(root: root)
        library.scan()
        guard library.meetings.count == 5 else {
            print("meetings snapshot: expected 5 meetings, found \(library.meetings.count)")
            return
        }

        // A real queue over a fake diarizer, held mid-job on the running
        // fixture so its row and banner stay live while rendering.
        let fakeDiarizer = DiarizationQueueSelfTest.FakeDiarizer()
        fakeDiarizer.hold()
        let queue = DiarizationQueue(
            diarizer: fakeDiarizer,
            library: library,
            isCapturing: { false },
            pollInterval: 0.05
        )
        let model = MeetingsModel(
            library: library,
            currentMeetingId: { nil },
            defaults: defaults,
            diarization: queue
        )
        model.select(keptId)
        queue.enqueue(id: runningId)
        // Let the queue mark the meeting running and publish progress.
        let runningDeadline = Date().addingTimeInterval(2)
        while Date() < runningDeadline {
            if library.meetings.first(where: { $0.id == runningId })?.diarization == .running { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        // Never started: no live row, and the recorder only ever writes under
        // the temp root.
        let store = CaptionStore(
            engine: FakeEngine(),
            defaults: Snapshot.defaults,
            recorder: MeetingRecorder(root: root)
        )

        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings.png")
        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings-dark.png", dark: true)

        // Separation in progress, selected: banner under the header.
        model.select(runningId)
        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings-separating.png")

        // Failed separation, selected: warning banner with Retry.
        model.select(failed.id)
        await Snapshot.windowPNG(MeetingsView(model: model, store: store), "\(dir)/meetings-failed.png")
    }

    /// `<root>/<meta.id>/meta.json` and `segments.jsonl`, the layout
    /// `MeetingLibrary` reads back, plus an optional `speakers.json`.
    private static func writeMeeting(
        _ meta: MeetingMeta,
        lines: [MeetingLine],
        speakers: MeetingSpeakers? = nil,
        root: URL
    ) throws {
        let folder = root.appendingPathComponent(meta.id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MeetingStorage.writeMeta(meta, to: folder)
        var data = Data()
        for line in lines {
            data += try MeetingCodec.encodeLine(line)
        }
        try data.write(to: MeetingStorage.segmentsURL(in: folder))
        if let speakers {
            try MeetingStorage.writeSpeakers(speakers, to: folder)
        }
    }
}
