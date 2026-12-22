import Foundation

/// Self-test for `SpeakerRelabeler`: overlap matching, the 30% threshold,
/// speaker numbering by first assigned line, and the participant output.
/// Pure fixtures; no files, no MainActor.
enum SpeakerRelabelerSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("two alternating voices map to Speaker 2 and 3", alternatingCheck()),
            ("a 60/40 line takes the majority voice", majorityCheck()),
            ("a 20% overlap keeps the saved speaker", lowOverlapCheck()),
            ("me lines are untouched even when turns overlap them", meUntouchedCheck()),
            ("a voice heard only during me lines gets no participant", unassignedVoiceCheck()),
            ("empty turns return the input lines unchanged", emptyTurnsCheck()),
            ("gap lines pass through", gapCheck()),
            ("exactly 30% overlap relabels, 29% does not", thresholdCheck()),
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

    private static func them(_ t: Double, _ d: Double, spk: String = "others", text: String = "text") -> MeetingLine {
        .segment(SegmentLine(t: t, d: d, ch: Speaker.them.rawValue, spk: spk, text: text))
    }

    private static func me(_ t: Double, _ d: Double) -> MeetingLine {
        .segment(SegmentLine(t: t, d: d, ch: Speaker.me.rawValue, spk: "you", text: "text"))
    }

    private static func gap(_ t: Double, _ d: Double) -> MeetingLine {
        .gap(GapLine(gap: t, d: d))
    }

    private static func turn(_ s: Double, _ e: Double, _ v: String) -> VoiceTurn {
        VoiceTurn(s: s, e: e, v: v)
    }

    /// The `spk` of a them line, for compact assertions.
    private static func remoteSpk(_ line: MeetingLine) -> String? {
        if case .segment(let segment) = line, segment.ch == Speaker.them.rawValue { return segment.spk }
        return nil
    }

    private static let you = ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You")

    private static func remote(_ number: Int) -> ParticipantSnapshot {
        ParticipantSnapshot(id: "remote-\(number)", displayName: "Speaker \(number)")
    }

    // MARK: - Checks

    private static func alternatingCheck() -> String? {
        let lines = [them(0, 5), me(7, 3), them(10, 5), them(20, 5)]
        let turns = [turn(0, 5, "S1"), turn(10, 15, "S2"), turn(20, 25, "S1")]

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)

        let spks = out.lines.compactMap(remoteSpk)
        if spks != ["remote-2", "remote-3", "remote-2"] { return "remote spks became \(spks)" }
        if case .segment(let meLine) = out.lines[1], meLine.spk != "you" {
            return "me line spk became \(meLine.spk)"
        }
        if out.participants != [you, remote(2), remote(3)] {
            return "participants \(out.participants)"
        }
        return nil
    }

    private static func majorityCheck() -> String? {
        let lines = [them(0, 10)]
        let turns = [turn(0, 6, "S1"), turn(6, 10, "S2")]

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)

        if remoteSpk(out.lines[0]) != "remote-2" {
            return "60% line spk \(String(describing: remoteSpk(out.lines[0]))), expected remote-2"
        }
        if out.participants != [remote(2)] { return "participants \(out.participants)" }
        return nil
    }

    private static func lowOverlapCheck() -> String? {
        let lines = [them(0, 10, spk: "others"), them(20, 10, spk: "remote-2")]
        let turns = [turn(0, 2, "S1"), turn(20, 22, "S2")]

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)

        if remoteSpk(out.lines[0]) != "others" {
            return "20% line relabelled to \(String(describing: remoteSpk(out.lines[0])))"
        }
        if remoteSpk(out.lines[1]) != "remote-2" {
            return "20% old-meeting line relabelled to \(String(describing: remoteSpk(out.lines[1])))"
        }
        if !out.participants.isEmpty { return "participants \(out.participants), expected empty" }
        return nil
    }

    private static func meUntouchedCheck() -> String? {
        let lines = [me(0, 5)]
        let turns = [turn(0, 5, "S1")]

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)

        if out.lines != lines { return "me line changed" }
        if out.participants != [you] { return "participants \(out.participants)" }
        return nil
    }

    private static func unassignedVoiceCheck() -> String? {
        // S1 is heard first, but only while You speak; S2 takes the only them
        // line and therefore gets the first number, remote-2.
        let lines = [me(0, 5), them(10, 5)]
        let turns = [turn(0, 5, "S1"), turn(10, 15, "S2")]

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)

        if remoteSpk(out.lines[1]) != "remote-2" {
            return "them line spk \(String(describing: remoteSpk(out.lines[1]))), expected remote-2"
        }
        if out.participants != [you, remote(2)] {
            return "participants \(out.participants), expected You + Speaker 2 only"
        }
        return nil
    }

    private static func emptyTurnsCheck() -> String? {
        let lines = [them(0, 5), me(6, 4)]

        let out = SpeakerRelabeler.apply(lines: lines, turns: [])

        if out.lines != lines { return "lines changed" }
        if out.participants != [you] { return "participants \(out.participants)" }
        return nil
    }

    private static func gapCheck() -> String? {
        let lines = [gap(0, 3), them(5, 5), gap(12, 2)]
        let turns = [turn(5, 10, "S1")]

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)

        if out.lines[0] != gap(0, 3) || out.lines[2] != gap(12, 2) { return "gap lines changed" }
        if remoteSpk(out.lines[1]) != "remote-2" {
            return "them line spk \(String(describing: remoteSpk(out.lines[1])))"
        }
        if out.participants != [remote(2)] { return "participants \(out.participants)" }
        return nil
    }

    private static func thresholdCheck() -> String? {
        let lines = [them(0, 10), them(20, 10)]
        let turns = [turn(0, 3, "S1"), turn(20, 2.9, "S2")]

        let out = SpeakerRelabeler.apply(lines: lines, turns: turns)

        if remoteSpk(out.lines[0]) != "remote-2" { return "exactly 30% overlap was not relabelled" }
        if remoteSpk(out.lines[1]) != "others" { return "29% overlap was relabelled" }
        return nil
    }
}
