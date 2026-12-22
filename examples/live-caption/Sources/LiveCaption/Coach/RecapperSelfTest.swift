import Foundation

/// Checks for the recap: chunking at turn boundaries, the promise rule,
/// model-line parsing with grounding, the cross-chunk merge with dedupe, and
/// the full recap from a meeting folder on disk (rules only, no model).
enum RecapperSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("recapper: chunks cut at turn boundaries within budget", chunkCheck()),
            ("recapper: model lines parse, junk and ungrounded dropped", parseCheck()),
            ("recapper: my promise rule finds I'll sentences", promiseCheck()),
            ("recapper: merge dedupes and rules win, sorted by time", mergeCheck()),
            ("recapper: recap from a meeting folder writes the sections", folderCheck()),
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

    private static func line(_ speaker: String, _ isMe: Bool, _ start: Double, _ text: String) -> RecapSourceLine {
        RecapSourceLine(speaker: speaker, isMe: isMe, start: start, end: start + 5, text: text)
    }

    private static func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecapperSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func chunkCheck() -> String? {
        let filler = String(repeating: "word ", count: 55) // ~275 chars per line
        let lines = (0..<15).map { line("Anna", false, Double($0) * 10, "\(filler)number \($0)") }
        let chunks = Recapper.chunks(from: lines)
        if chunks.count < 2 { return "chunks \(chunks.count)" }
        for (index, chunk) in chunks.enumerated() {
            let size = chunk.reduce(0) { $0 + $1.display.count + 1 }
            if size > Recapper.chunkChars { return "chunk \(index) size \(size)" }
            if chunk.isEmpty { return "chunk \(index) is empty" }
            // A turn is never split: every chunk starts at a line boundary.
            if let first = chunk.first, !lines.contains(where: { $0.text == first.text }) {
                return "chunk \(index) does not start at a turn"
            }
        }
        // Every line appears exactly once, in order.
        let flat = chunks.flatMap { $0 }.map(\.text)
        if flat != lines.map(\.text) { return "lines lost or reordered" }
        if let last = chunks.last?.last, !last.text.contains("number 14") { return "last line lost" }
        return nil
    }

    private static func parseCheck() -> String? {
        let chunk = [
            line("Anna", false, 10, "We decided to patch the sync service now and rebuild it next quarter."),
            line("You", true, 30, "I'll send the migration plan by Friday."),
        ]
        let output = """
        Sure!
        DECISION: Patch the sync service now, rebuild next quarter.
        DECISION: The coffee machine budget is approved.
        FOLLOWUP: Anna — write the migration plan
        PROMISE: Send the migration plan
        JUNK: banana
        """
        let parsed = Recapper.parse(output, chunk: chunk)
        if parsed.count != 3 { return "lines \(parsed)" }
        if parsed[0].kind != .decision || !parsed[0].text.hasPrefix("Patch the sync service") {
            return "decision \(parsed[0])"
        }
        if parsed[0].at != 10 { return "decision at \(parsed[0].at)" }
        if parsed[1].kind != .followup || parsed[1].text != "Anna — write the migration plan" {
            return "followup \(parsed[1])"
        }
        if parsed[2].kind != .promise { return "promise \(parsed[2])" }
        if parsed.contains(where: { $0.text.contains("coffee") }) { return "ungrounded line kept" }
        return nil
    }

    private static func promiseCheck() -> String? {
        let lines = [
            line("Anna", false, 0, "I'll take the email template."),
            line("You", true, 63, "I'll update the board and share the checklist."),
            line("You", true, 90, "Let me check the numbers with finance first."),
            line("You", true, 120, "The board looks fine to me."),
        ]
        let promises = Recapper.rulePromises(lines: lines)
        if promises.count != 2 { return "count \(promises.map(\.text))" }
        if !promises[0].text.hasPrefix("I'll update the board") { return "first \(promises[0].text)" }
        if promises[0].at != 63 { return "at \(promises[0].at)" }
        if !promises[1].text.hasPrefix("Let me check the numbers") { return "second \(promises[1].text)" }
        return nil
    }

    private static func mergeCheck() -> String? {
        let rules = [RecapLine(kind: .promise, text: "I'll update the board", at: 63)]
        let model = [
            RecapLine(kind: .decision, text: "Patch now, rebuild later", at: 20),
            RecapLine(kind: .decision, text: "Patch now, rebuild later", at: 45),
            RecapLine(kind: .promise, text: "I'll update the board", at: 80),
            RecapLine(kind: .promise, text: "I'll review the docs", at: 100),
        ]
        let merged = Recapper.merge(modelLines: model, ruleLines: rules)
        if merged.count != 3 { return "count \(merged)" }
        if merged[0].at != 20 { return "first at \(merged[0].at)" }
        if merged[0].kind != .decision { return "first kind \(merged[0].kind)" }
        // The rule's timestamp wins for the shared promise.
        if merged[1].at != 63 { return "promise at \(merged[1].at)" }
        if merged.last?.text != "I'll review the docs" { return "last \(String(describing: merged.last))" }
        return nil
    }

    private static func folderCheck() -> String? {
        let folder = makeRoot()
        let meta = MeetingMeta(
            id: "test-meeting",
            title: "Sync service review",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            endedAt: Date(timeIntervalSince1970: 1_800_000_600),
            kept: true,
            interrupted: false,
            participants: [
                ParticipantSnapshot(id: ParticipantIDs.you, displayName: "You"),
                ParticipantSnapshot(id: "anna", displayName: "Anna"),
            ],
            model: "tiny.en"
        )
        do {
            try MeetingStorage.writeMeta(meta, to: folder)
            let segments: [MeetingLine] = [
                .segment(SegmentLine(t: 0, d: 6, ch: "them", spk: "anna", text: "The sync service is the main problem for next quarter.")),
                .segment(SegmentLine(t: 63, d: 5, ch: "me", spk: "you", text: "I'll update the board and share the checklist.")),
            ]
            let data = try segments.map(MeetingCodec.encodeLine).reduce(Data(), +)
            try data.write(to: MeetingStorage.segmentsURL(in: folder))
            try """
            playbook: design-review
            # Risks
            - Warm-up time doubles first requests
            # Questions to ask
            - Who owns the migration script?
            """.write(to: folder.appendingPathComponent(NoteStore.noteFileName), atomically: true, encoding: .utf8)
            let agenda = AgendaRecord(items: [
                AgendaItemRecord(
                    id: NoteParser.stableID("Warm-up time doubles first requests"),
                    text: "Warm-up time doubles first requests",
                    kind: "risk",
                    state: .likelyRaised,
                    manual: false,
                    raisedAt: 63
                ),
            ])
            try JSONEncoder().encode(agenda).write(to: folder.appendingPathComponent(AgendaTracker.fileName))
        } catch {
            return "fixture failed: \(error.localizedDescription)"
        }

        guard let inputs = Recapper.load(folder: folder) else { return "load failed" }
        if inputs.title != "Sync service review" { return "title \(inputs.title)" }
        if inputs.lines.count != 2 { return "lines \(inputs.lines.count)" }
        if inputs.lines[1].isMe != true { return "me detection" }

        guard let text = recapModelFree(inputs: inputs) else { return "no recap" }
        if !text.contains("# Recap — Sync service review") { return "title line" }
        if !text.contains("## My promises") { return "no promises section" }
        if !text.contains("1:03 — I'll update the board and share the checklist") { return "promise line \(text)" }
        if !text.contains("## Prep items raised") { return "no raised section" }
        if !text.contains("1:03 — Warm-up time doubles first requests") { return "raised line" }
        if !text.contains("## Prep items not raised") { return "no not-raised section" }
        if !text.contains("- Who owns the migration script?") { return "not-raised line" }
        if text.contains("## Decisions") { return "decisions should be absent without a model" }

        do {
            let url = try Recapper.write(text, to: folder)
            let written = try String(contentsOf: url, encoding: .utf8)
            if written != text { return "write round-trip" }
        } catch {
            return "write failed: \(error.localizedDescription)"
        }
        return nil
    }

    /// Rules-only recap from already-loaded inputs (the async entry wraps this
    /// with the model chunks).
    private static func recapModelFree(inputs: RecapInputs) -> String? {
        let lines = Recapper.merge(modelLines: [], ruleLines: Recapper.rulePromises(lines: inputs.lines))
        return Recapper.markdown(title: inputs.title, lines: lines, agenda: inputs.agenda, noteItems: inputs.noteItems)
    }
}
