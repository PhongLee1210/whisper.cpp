import Foundation

@MainActor
enum CoreSelfTest {
    static func run() -> Bool {
        let extraPassed = [
            MeetingRecorderSelfTest.run(),
            MeetingLibrarySelfTest.run(),
            MeetingMarkdownSelfTest.run(),
            CaptionStoreSelfTest.run(),
            MeetingsModelSelfTest.run(),
            SpeakerRelabelerSelfTest.run(),
            MeetingSpeakersSelfTest.run(),
            DiarizationQueueSelfTest.run(),
        ].allSatisfy { $0 }
        let checks: [(name: String, detail: String?)] = [
            ("same-speaker segments merge into the last turn, at any gap", mergeCheck()),
            ("a different speaker makes a new turn", differentSpeakerCheck()),
            ("an out-of-order commit is inserted sorted", outOfOrderCheck()),
            ("live text attaches to the same-speaker last row, and makes its own row for another speaker", liveAttachCheck()),
            ("the live segment clears on commit", liveClearCheck()),
            ("layouts for N = 1, 2, 3, 6, 7, 10 in both log and compact", layoutCheck()),
            ("initials", initialsCheck()),
            ("palette order and index 10 wraps to 0", paletteCheck()),
            ("syncRoster marks absent people and keeps their turns", rosterSyncCheck()),
            ("filter, query and the plainText format", filterQueryCheck()),
            ("elapsedLabel(start + 156) is 2:36", elapsedLabelCheck()),
            ("speaker resolvers", resolverCheck()),
            ("meeting meta and lines round-trip through JSON", meetingRecordRoundTripCheck()),
            ("a truncated last JSONL line is skipped", truncatedLineCheck()),
            ("merge-on-load matches the live merge", loadMergeCheck()),
            ("gaps: begin + turns + gap keeps turns", gapTurnsCheck()),
            ("a live segment never attaches to a gap row", gapLiveCheck()),
            ("load replays gap lines", gapLoadCheck()),
            ("zero-length gaps are ignored", gapZeroLengthCheck()),
            ("plainText interleaves gaps by time", gapPlainTextCheck()),
            ("folder name format", folderNameCheck()),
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
        return passed && extraPassed
    }

    private static let remote = RosterEntry(id: "remote-2", displayName: "Speaker 2")

    private static func mergeCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)

        store.applyCommit(.me, text: "Hello", segment: SegmentTime(start: 10, end: 11), speaker: .you)
        store.applyCommit(.me, text: "world", segment: SegmentTime(start: 12.2, end: 13), speaker: .you)
        if store.turns.count != 1 {
            return "expected 1 turn after a 1.2s gap, got \(store.turns.count)"
        }
        let merged = store.turns[0]
        if merged.finalText != "Hello world" { return "merged text \(merged.finalText)" }
        if merged.endTime != 13 { return "merged endTime \(merged.endTime)" }

        store.applyCommit(.me, text: "again", segment: SegmentTime(start: 15, end: 16), speaker: .you)
        if store.turns.count != 1 {
            return "expected 1 turn after a 2s gap from the same speaker, got \(store.turns.count)"
        }
        if store.turns[0].finalText != "Hello world again" { return "merged text \(store.turns[0].finalText)" }
        return nil
    }

    private static func differentSpeakerCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)

        store.applyCommit(.me, text: "Hi", segment: SegmentTime(start: 10, end: 11), speaker: .you)
        store.applyCommit(.them, text: "Hello", segment: SegmentTime(start: 10.5, end: 11.5), speaker: remote)
        if store.turns.count != 2 {
            return "expected 2 turns, got \(store.turns.count)"
        }
        if store.turns[1].speakerId != "remote-2" { return "second speaker \(store.turns[1].speakerId)" }
        if store.turns[1].finalText != "Hello" { return "second text \(store.turns[1].finalText)" }
        return nil
    }

    private static func outOfOrderCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)

        store.applyCommit(.me, text: "second", segment: SegmentTime(start: 20, end: 21), speaker: .you)
        store.applyCommit(.them, text: "first", segment: SegmentTime(start: 15, end: 16), speaker: remote)

        let starts = store.turns.map(\.startTime)
        if starts != [15, 20] { return "turn starts \(starts)" }
        if store.turns[0].finalText != "first" { return "first turn text \(store.turns[0].finalText)" }
        if store.rows(filter: nil).map(\.finalText) != ["first", "second"] { return "row order wrong" }
        return nil
    }

    private static func liveAttachCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)

        store.applyCommit(.me, text: "Hello", segment: SegmentTime(start: 10, end: 11), speaker: .you)
        store.applyPartial(.me, text: "world aga", segment: SegmentTime(start: 11.2, end: 12), speaker: .you)
        var rows = store.rows(filter: nil)
        if rows.count != 1 { return "expected 1 row, got \(rows.count)" }
        if rows[0].isLive != true { return "attached row not live" }
        if rows[0].interimText != "world aga" { return "attached interim \(rows[0].interimText)" }
        if rows[0].finalText != "Hello" { return "attached final \(rows[0].finalText)" }
        if rows[0].id != store.turns[0].id.uuidString { return "attached row id \(rows[0].id)" }

        store.applyPartial(.them, text: "Hey", segment: SegmentTime(start: 12, end: 12.4), speaker: remote)
        rows = store.rows(filter: nil)
        if rows.count != 2 { return "expected 2 rows, got \(rows.count)" }
        if rows[1].id != "live-them" { return "live row id \(rows[1].id)" }
        if rows[1].speakerId != "remote-2" { return "live row speaker \(rows[1].speakerId)" }
        if rows[1].interimText != "Hey" { return "live row interim \(rows[1].interimText)" }
        if rows[1].finalText != "" { return "live row final \(rows[1].finalText)" }
        if rows[1].isLive != true { return "live row not live" }
        return nil
    }

    private static func liveClearCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)

        store.applyPartial(.me, text: "Hello", segment: SegmentTime(start: 10, end: 11), speaker: .you)
        if store.live[.me] == nil { return "no live segment after partial" }

        store.applyCommit(.me, text: "Hello", segment: SegmentTime(start: 10, end: 11), speaker: .you)
        if store.live[.me] != nil { return "live segment survived commit" }
        let rows = store.rows(filter: nil)
        if rows.count != 1 { return "expected 1 row, got \(rows.count)" }
        if rows[0].isLive { return "row still live after commit" }
        return nil
    }

    private static func layoutCheck() -> String? {
        func makeParticipants(_ count: Int) -> [Participant] {
            (0..<count).map { index in
                Participant(id: "p\(index)", displayName: "P\(index)", initials: "P\(index)", colorIndex: index, isPresent: true)
            }
        }
        func describe(_ layout: ParticipantStackLayout) -> String {
            switch layout {
            case let .pills(list): return "pills(\(list.count))"
            case let .stack(visible, overflow): return "stack(\(visible.count)+\(overflow.count))"
            }
        }

        let log: [Int: String] = [
            1: "pills(1)", 2: "pills(2)", 3: "stack(3+0)",
            6: "stack(6+0)", 7: "stack(5+2)", 10: "stack(5+5)",
        ]
        for (count, expected) in log {
            let actual = describe(ParticipantStackLayout.make(makeParticipants(count), compact: false))
            if actual != expected { return "log N=\(count): \(actual), expected \(expected)" }
        }

        let compact: [Int: String] = [
            1: "stack(1+0)", 2: "stack(2+0)", 3: "stack(3+0)",
            6: "stack(6+0)", 7: "stack(5+2)", 10: "stack(5+5)",
        ]
        for (count, expected) in compact {
            let actual = describe(ParticipantStackLayout.make(makeParticipants(count), compact: true))
            if actual != expected { return "compact N=\(count): \(actual), expected \(expected)" }
        }

        guard case let .stack(visible, overflow) = ParticipantStackLayout.make(makeParticipants(7), compact: false) else {
            return "N=7 is not a stack"
        }
        if visible.count != 5 { return "N=7 visible count \(visible.count)" }
        if overflow.map(\.id) != ["p5", "p6"] { return "N=7 overflow ids \(overflow.map(\.id))" }
        return nil
    }

    private static func initialsCheck() -> String? {
        let cases: [(name: String, taken: Set<String>, expected: String)] = [
            ("You", [], "ME"),
            ("Others", [], "OT"),
            ("Speaker 7", [], "S7"),
            ("Alice", [], "AL"),
            ("Alice Smith", [], "AS"),
            ("Adam Stone", ["AS"], "AS2"),
            ("Amber Slate", ["AS", "AS2"], "AS3"),
        ]
        for testCase in cases {
            let actual = Initials.make(for: testCase.name, taken: testCase.taken)
            if actual != testCase.expected {
                return "\(testCase.name) -> \(actual), expected \(testCase.expected)"
            }
        }
        return nil
    }

    private static func paletteCheck() -> String? {
        if SpeakerPalette.hex != [
            0x6FDCBF, 0x7CC0FF, 0xFFB86B, 0xC9A2FF, 0xFF8FB1,
            0xE6D86A, 0x8FE38F, 0xFF9F7A, 0x9FD8FF, 0xD7B98C,
        ] {
            return "palette mismatch: \(SpeakerPalette.hex)"
        }

        let store = TranscriptStore()
        store.begin(at: 0)
        let roster = (2..<13).map { index in
            RosterEntry(id: "remote-\(index)", displayName: "Speaker \(index)")
        }
        store.syncRoster(roster)

        let indexes = store.participants.map(\.colorIndex)
        // You joins first at begin(), then 11 remotes: 12 participants, index 10 wraps to 0.
        if indexes != (0..<12).map({ $0 % 10 }) { return "color indexes \(indexes)" }
        if store.participants.first?.id != ParticipantIDs.you { return "You is not first in join order" }
        return nil
    }

    private static func rosterSyncCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)
        let alice = RosterEntry(id: "remote-alice", displayName: "Alice Smith")
        let bob = RosterEntry(id: "remote-bob", displayName: "Bob Jones")

        store.syncRoster([alice, bob])
        store.applyCommit(.me, text: "Hi", segment: SegmentTime(start: 9, end: 9.5), speaker: .you)
        store.applyCommit(.them, text: "Hello", segment: SegmentTime(start: 10, end: 11), speaker: alice)

        store.syncRoster([bob])
        if store.participants.count != 3 { return "participant count \(store.participants.count)" }
        if store.participant("remote-alice")?.isPresent != false { return "alice not marked absent" }
        if store.participant("remote-bob")?.isPresent != true { return "bob marked absent" }
        if store.participant("you")?.isPresent != true { return "you was touched" }
        if store.turns.count != 2 { return "turn count \(store.turns.count)" }
        if store.turns[1].finalText != "Hello" { return "absent speaker's turn lost" }

        store.syncRoster([alice, bob])
        if store.participant("remote-alice")?.isPresent != true { return "alice did not return" }
        return nil
    }

    private static func filterQueryCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 100)
        store.applyCommit(.me, text: "hello world", segment: SegmentTime(start: 110, end: 111), speaker: .you)
        store.applyCommit(.them, text: "greetings traveler", segment: SegmentTime(start: 115, end: 116), speaker: remote)

        let expected = "[0:10] You: hello world\n[0:15] Speaker 2: greetings traveler"
        if store.plainText() != expected { return "plainText \(store.plainText())" }

        let youRows = store.rows(filter: "you")
        if youRows.count != 1 || youRows[0].speakerId != "you" { return "filter rows \(youRows.count)" }

        if store.rows(filter: nil, query: "TRAVELER").count != 1 { return "query TRAVELER failed" }
        if store.rows(filter: nil, query: "hello").count != 1 { return "query hello failed" }
        if store.rows(filter: nil, query: "zebra").count != 0 { return "query zebra matched" }

        store.applyPartial(.me, text: "world again", segment: SegmentTime(start: 117, end: 118), speaker: .you)
        if store.rows(filter: nil, query: "AGAIN").count != 1 { return "query did not match interim text" }
        return nil
    }

    private static func elapsedLabelCheck() -> String? {
        let store = TranscriptStore()
        if store.elapsedLabel(500) != "0:00" { return "before begin: \(store.elapsedLabel(500))" }

        store.begin(at: 1000)
        if store.elapsedLabel(1156) != "2:36" { return "156s: \(store.elapsedLabel(1156))" }
        if store.elapsedLabel(1724) != "12:04" { return "724s: \(store.elapsedLabel(1724))" }
        if store.elapsedLabel(999) != "0:00" { return "negative: \(store.elapsedLabel(999))" }
        return nil
    }

    private static func resolverCheck() -> String? {
        let segment = SegmentTime(start: 0, end: 0)
        let others = RosterEntry(id: "others", displayName: "Others")

        let channel = ChannelSpeakerResolver()
        if !channel.roster.isEmpty { return "channel roster is not empty before Others is heard" }
        if channel.resolve(.me, segment: segment) != .you { return "channel .me is not You" }
        if channel.resolve(.them, segment: segment) != others { return "channel .them is not Others" }
        if channel.roster != [others] { return "channel roster does not keep Others present once heard" }

        let fake = FakeSpeakerResolver(remoteCount: 3)
        if fake.roster.map(\.id) != ["remote-2", "remote-3", "remote-4"] { return "fake roster ids \(fake.roster.map(\.id))" }
        if fake.roster.map(\.displayName) != ["Speaker 2", "Speaker 3", "Speaker 4"] { return "fake roster names wrong" }
        if fake.resolve(.me, segment: segment) != .you { return "fake .me is not You" }
        if fake.resolve(.them, segment: segment) != fake.roster[0] { return "fake default .them is not the first entry" }

        let scripted = fake.roster[2]
        fake.scriptedRemote = scripted
        if fake.resolve(.them, segment: segment) != scripted { return "fake scripted .them ignored" }
        if fake.activeRemote != scripted { return "fake activeRemote is not the scripted entry" }
        return nil
    }

    private static func meetingRecordRoundTripCheck() -> String? {
        let meta = MeetingMeta(
            id: "2026-12-21_0930_ab12",
            title: "Standup",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            endedAt: Date(timeIntervalSince1970: 1_800_003_600),
            kept: true,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: "you", displayName: "You"),
                ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
            ],
            model: "base.en"
        )
        guard let metaData = try? MeetingCodec.encoder().encode(meta),
              let decodedMeta = try? MeetingCodec.decoder().decode(MeetingMeta.self, from: metaData) else {
            return "meta encode or decode threw"
        }
        if decodedMeta != meta { return "decoded meta \(decodedMeta) != \(meta)" }

        let lines: [MeetingLine] = [
            .segment(SegmentLine(t: 10.5, d: 1.25, ch: "them", spk: "remote-2", text: "Hello")),
            .gap(GapLine(gap: 12, d: 0.5)),
        ]
        var data = Data()
        for line in lines {
            guard let encoded = try? MeetingCodec.encodeLine(line) else { return "encodeLine threw" }
            data += encoded
        }
        let decoded = MeetingCodec.decodeLines(data)
        if decoded != lines { return "decoded lines \(decoded) != \(lines)" }
        return nil
    }

    private static func truncatedLineCheck() -> String? {
        guard
            let goodSegment = try? MeetingCodec.encodeLine(
                .segment(SegmentLine(t: 1, d: 2, ch: "them", spk: "remote-2", text: "Hi"))
            ),
            let goodGap = try? MeetingCodec.encodeLine(.gap(GapLine(gap: 3.5, d: 0.5)))
        else { return "encodeLine threw" }
        let data = goodSegment + goodGap + Data("{\"t\":1.0,\"d\"".utf8)
        let lines = MeetingCodec.decodeLines(data)
        if lines.count != 2 { return "expected 2 lines, got \(lines.count)" }
        return nil
    }

    private static func loadMergeCheck() -> String? {
        let segments = [
            SegmentLine(t: 10, d: 1, ch: "me", spk: "you", text: "Hello"),
            SegmentLine(t: 12.2, d: 0.8, ch: "me", spk: "you", text: "world"),
            SegmentLine(t: 15, d: 1, ch: "them", spk: "remote-2", text: "Hey there"),
        ]
        let meta = MeetingMeta(
            id: "2026-12-21_0930_ab12",
            title: "Standup",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            endedAt: nil,
            kept: true,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: "you", displayName: "You"),
                ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
            ],
            model: "base.en"
        )

        let live = TranscriptStore()
        live.begin(at: 0)
        for segment in segments {
            live.applyCommit(
                Speaker(rawValue: segment.ch) ?? .them,
                text: segment.text,
                segment: SegmentTime(start: segment.t, end: segment.t + segment.d),
                speaker: segment.spk == ParticipantIDs.you ? .you : remote
            )
        }

        let loaded = TranscriptStore()
        loaded.load(meta: meta, lines: segments.map(MeetingLine.segment))

        let liveTexts = live.turns.map(\.finalText)
        let loadedTexts = loaded.turns.map(\.finalText)
        if loadedTexts != liveTexts { return "texts \(loadedTexts) != live \(liveTexts)" }
        if loadedTexts != ["Hello world", "Hey there"] { return "texts \(loadedTexts)" }

        let liveSpeakers = live.turns.map(\.speakerId)
        let loadedSpeakers = loaded.turns.map(\.speakerId)
        if loadedSpeakers != liveSpeakers { return "speakers \(loadedSpeakers) != live \(liveSpeakers)" }
        return nil
    }

    /// The store used by the gap checks: two turns around one 7 s gap.
    private static func makeGapStore() -> TranscriptStore {
        let store = TranscriptStore()
        store.begin(at: 100)
        store.applyCommit(.me, text: "a", segment: SegmentTime(start: 101, end: 102), speaker: .you)
        store.addGap(SegmentTime(start: 103, end: 110))
        store.applyCommit(.them, text: "b", segment: SegmentTime(start: 111, end: 112), speaker: remote)
        return store
    }

    private static func gapTurnsCheck() -> String? {
        let store = makeGapStore()
        if store.turns.count != 2 { return "turn count \(store.turns.count)" }
        if store.gaps.count != 1 { return "gap count \(store.gaps.count)" }

        var rows = store.rows(filter: nil, includeGaps: true)
        if rows.count != 3 { return "includeGaps rows \(rows.count)" }
        if rows[0].finalText != "a" || rows[0].isGap { return "first row is not turn A: \(rows[0].finalText)" }
        if rows[1].id != "gap-103000" || rows[1].gapDuration != 7 || rows[1].speakerId != "" {
            return "gap row id \(rows[1].id), duration \(String(describing: rows[1].gapDuration))"
        }
        if rows[2].finalText != "b" || rows[2].isGap { return "last row is not turn B: \(rows[2].finalText)" }

        rows = store.rows(filter: nil)
        if rows.count != 2 || rows.contains(where: \.isGap) { return "default rows \(rows.count)" }
        if store.rows(filter: "you", includeGaps: true).contains(where: \.isGap) { return "filter rows include a gap" }
        if store.rows(filter: nil, query: "a", includeGaps: true).contains(where: \.isGap) { return "query rows include a gap" }

        store.addGap(SegmentTime(start: 90, end: 92))
        if store.gaps != [SegmentTime(start: 90, end: 92), SegmentTime(start: 103, end: 110)] {
            return "gaps not sorted by start: \(store.gaps)"
        }
        return nil
    }

    private static func gapLiveCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)
        store.applyCommit(.me, text: "turn one", segment: SegmentTime(start: 10, end: 11), speaker: .you)
        store.addGap(SegmentTime(start: 12, end: 14))
        store.applyPartial(.me, text: "partial words", segment: SegmentTime(start: 15, end: 16), speaker: .you)

        let rows = store.rows(filter: nil, includeGaps: true)
        if rows.count != 3 { return "rows \(rows.count)" }
        if rows[0].isLive || rows[0].interimText != "" { return "turn row took the interim text" }
        let gapRow = rows[1]
        if gapRow.id != "gap-12000" || gapRow.gapDuration != 2 || gapRow.isLive
            || gapRow.finalText != "" || gapRow.interimText != "" {
            return "gap row changed: \(gapRow)"
        }
        let liveRow = rows[2]
        if liveRow.id != "live-me" || !liveRow.isLive { return "live row id \(liveRow.id)" }
        if liveRow.speakerId != "you" || liveRow.interimText != "partial words" || liveRow.finalText != "" {
            return "live row content wrong"
        }
        if liveRow.gapDuration != nil { return "live row is marked as a gap" }
        return nil
    }

    private static func gapLoadCheck() -> String? {
        let meta = MeetingMeta(
            id: "2026-12-21_0930_ab12",
            title: "Standup",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            endedAt: nil,
            kept: true,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: "you", displayName: "You"),
                ParticipantSnapshot(id: "remote-2", displayName: "Speaker 2"),
            ],
            model: "base.en"
        )
        let lines: [MeetingLine] = [
            .segment(SegmentLine(t: 0, d: 2, ch: "me", spk: "you", text: "one")),
            .gap(GapLine(gap: 3, d: 4)),
            .segment(SegmentLine(t: 8, d: 1, ch: "them", spk: "remote-2", text: "two")),
        ]

        let store = TranscriptStore()
        store.load(meta: meta, lines: lines)

        if store.gaps != [SegmentTime(start: 3, end: 7)] { return "gaps \(store.gaps)" }
        if store.turns.count != 2 { return "turn count \(store.turns.count)" }
        let rows = store.rows(filter: nil, includeGaps: true)
        if rows.count != 3 { return "rows \(rows.count)" }
        if rows[1].gapDuration != 4 { return "gap row duration \(String(describing: rows[1].gapDuration))" }
        return nil
    }

    private static func gapZeroLengthCheck() -> String? {
        let store = TranscriptStore()
        store.begin(at: 0)
        store.addGap(SegmentTime(start: 5, end: 5))
        store.addGap(SegmentTime(start: 6, end: 5))
        if !store.gaps.isEmpty { return "gaps \(store.gaps)" }

        store.addGap(SegmentTime(start: 7, end: 7.5))
        if store.gaps != [SegmentTime(start: 7, end: 7.5)] { return "gaps \(store.gaps)" }
        return nil
    }

    private static func gapPlainTextCheck() -> String? {
        let store = makeGapStore()
        let expected = "[0:01] You: a\n[0:03] — gap 0:07 —\n[0:11] Speaker 2: b"
        if store.plainText() != expected { return "plainText \(store.plainText())" }
        return nil
    }

    private static func folderNameCheck() -> String? {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 21
        components.hour = 9
        components.minute = 30
        components.timeZone = TimeZone.current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        guard let date = calendar.date(from: components) else { return "could not build the test date" }
        let name = MeetingCodec.folderName(startedAt: date, id4: "ab12")
        if name != "2026-12-21_0930_ab12" { return "folder name \(name)" }
        return nil
    }
}
