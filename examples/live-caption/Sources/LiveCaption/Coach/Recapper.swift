import Foundation

/// One line the recap found, with the time it was said so it can be verified
/// against the transcript.
struct RecapLine: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case decision
        case followup
        case promise
    }

    let kind: Kind
    /// The line as shown, e.g. "Anna: own the email template".
    let text: String
    /// Seconds since the meeting start.
    let at: Double
}

/// One transcript line the recap reads, with its speaker and time.
struct RecapSourceLine: Equatable, Sendable {
    let speaker: String
    let isMe: Bool
    let start: Double
    let end: Double
    let text: String

    var display: String { "\(speaker): \(text)" }
}

/// Everything a recap is built from, read from one meeting folder.
struct RecapInputs: Sendable {
    let title: String
    let lines: [RecapSourceLine]
    let agenda: AgendaRecord?
    /// Note items when `note.md` exists; used when there is no agenda.
    let noteItems: [NoteItem]
}

/// Writes `<meeting>/recap.md`: decisions, follow-ups with owners, your
/// promises, and the prep items you raised or did not raise. The model
/// summarizes one chunk at a time (no second pass); rules find your own
/// promises and the agenda state, and the Guard drops made-up lines.
enum Recapper {
    /// Chunks are cut at turn boundaries near this size.
    static let chunkChars = 2000

    static let instructions = """
    You summarize one part of a meeting transcript for the listener's recap. \
    The listener's own lines are marked "You". \
    Reply with only these lines; omit a kind that does not appear in this part:
    DECISION: <what was decided, under 16 words>
    FOLLOWUP: <owner> — <task, under 14 words>
    PROMISE: <what the listener promised to do, under 14 words>
    Use only what the transcript says.
    """

    // MARK: - Input

    /// Reads meta.json, segments.jsonl, note.md and agenda.json from `folder`.
    static func load(folder: URL) -> RecapInputs? {
        guard let meta = MeetingStorage.readMeta(in: folder) else { return nil }
        let names = Dictionary(
            meta.participants.map { ($0.id, $0.displayName) },
            uniquingKeysWith: { first, _ in first }
        )
        let lines = MeetingStorage.readLines(in: folder).compactMap { line -> RecapSourceLine? in
            guard case let .segment(segment) = line else { return nil }
            let isMe = segment.spk == ParticipantIDs.you || segment.ch == Speaker.me.rawValue
            let speaker = isMe ? "You" : (names[segment.spk] ?? segment.spk)
            return RecapSourceLine(
                speaker: speaker,
                isMe: isMe,
                start: segment.t,
                end: segment.t + segment.d,
                text: segment.text
            )
        }
        let noteText = try? String(contentsOf: folder.appendingPathComponent(NoteStore.noteFileName), encoding: .utf8)
        return RecapInputs(
            title: meta.title,
            lines: lines,
            agenda: AgendaTracker.load(from: folder),
            noteItems: noteText.map { NoteParser.parse($0).items } ?? []
        )
    }

    /// Chunks of about `chunkChars` characters, never splitting a turn.
    static func chunks(from lines: [RecapSourceLine]) -> [[RecapSourceLine]] {
        var result: [[RecapSourceLine]] = []
        var current: [RecapSourceLine] = []
        var used = 0
        for line in lines {
            let cost = line.display.count + 1
            if used + cost > chunkChars, !current.isEmpty {
                result.append(current)
                current = []
                used = 0
            }
            current.append(line)
            used += cost
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // MARK: - Model output

    /// The prompt for one chunk.
    static func prompt(_ chunk: [RecapSourceLine]) -> String {
        "Transcript part:\n" + chunk.map(\.display).joined(separator: "\n")
    }

    /// Parses the model's lines; drops junk and anything not grounded in the
    /// chunk. `PROMISE` lines must be the listener's own.
    static func parse(_ output: String, chunk: [RecapSourceLine]) -> [RecapLine] {
        let source = chunk.map(\.display).joined(separator: "\n")
        let start = chunk.first?.start ?? 0
        var result: [RecapLine] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = Guard.stripListMarker(String(raw))
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard let text = Guard.keyPoint(value) else { continue }
            switch key {
            case "DECISION":
                if Guard.isGrounded(text, in: source) {
                    result.append(RecapLine(kind: .decision, text: text, at: start))
                }
            case "FOLLOWUP":
                if Guard.isGrounded(text, in: source) {
                    result.append(RecapLine(kind: .followup, text: text, at: start))
                }
            case "PROMISE":
                if Guard.isGrounded(text, in: source) {
                    result.append(RecapLine(kind: .promise, text: text, at: start))
                }
            default:
                continue
            }
        }
        return result
    }

    // MARK: - Rules

    /// Your own promises by rule: a sentence of yours with "I'll", "I will",
    /// "let me", "I can" or "I'm going to".
    static let promiseCues = ["i'll", "i will", "let me", "i can", "i'm going to"]

    static func rulePromises(lines: [RecapSourceLine]) -> [RecapLine] {
        var result: [RecapLine] = []
        for line in lines where line.isMe {
            for sentence in Analyst.sentences(line.text) {
                let padded = Analyst.wordPadded(sentence)
                guard promiseCues.contains(where: { padded.contains(" \($0) ") }) else { continue }
                guard let text = Guard.keyPoint(sentence) else { continue }
                result.append(RecapLine(kind: .promise, text: text, at: line.start))
            }
        }
        return result
    }

    // MARK: - Merge and markdown

    /// One line per (kind, text) pair, rules winning over the model, sorted by
    /// time.
    static func merge(modelLines: [RecapLine], ruleLines: [RecapLine]) -> [RecapLine] {
        var seen: Set<String> = []
        var result: [RecapLine] = []
        for line in ruleLines + modelLines where seen.insert("\(line.kind.rawValue)|\(line.text.lowercased())").inserted {
            result.append(line)
        }
        return result.sorted { $0.at < $1.at }
    }

    /// m:ss, like the transcript's timestamps.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    /// Builds the recap markdown.
    static func markdown(title: String, lines: [RecapLine], agenda: AgendaRecord?, noteItems: [NoteItem]) -> String {
        func section(_ heading: String, _ items: [String]) -> [String] {
            guard !items.isEmpty else { return [] }
            return ["", "## \(heading)"] + items.map { "- \($0)" }
        }

        let decisions = lines.filter { $0.kind == .decision }.map { "\(clock($0.at)) — \($0.text)" }
        let followups = lines.filter { $0.kind == .followup }.map { "\(clock($0.at)) — \($0.text)" }
        let promises = lines.filter { $0.kind == .promise }.map { "\(clock($0.at)) — \($0.text)" }

        var items: [(raised: Bool, at: Double?, text: String)] = []
        if let agenda {
            items = agenda.items.map { ($0.state.isRaised, $0.raisedAt, $0.text) }
            // Items added to the note after the agenda was built were never
            // tracked: they count as not raised.
            let tracked = Set(agenda.items.map(\.id))
            items += noteItems.filter { !tracked.contains($0.id) }.map { (false, nil, $0.text) }
        } else {
            items = noteItems.map { (false, nil, $0.text) }
        }
        let raised = items.filter(\.raised).compactMap { item -> String? in
            guard let at = item.at else { return nil }
            return "\(clock(at)) — \(item.text)"
        }
        let notRaised = items.filter { !$0.raised }.map(\.text)

        var parts = ["# Recap — \(title)"]
        parts += section("Decisions", decisions)
        parts += section("Follow-ups", followups)
        parts += section("My promises", promises)
        parts += section("Prep items raised", raised)
        parts += section("Prep items not raised", notRaised)
        parts += ["", "Times are m:ss from the meeting start."]
        return parts.joined(separator: "\n")
    }

    /// Runs the recap over one meeting folder. The model summarizes each
    /// chunk (progress is reported per chunk); its errors are logged and skip
    /// that chunk, so the rules' part always lands. The result is returned,
    /// not written.
    static func recap(
        folder: URL,
        model: CoachModel?,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> String? {
        guard let inputs = load(folder: folder) else { return nil }
        let chunks = chunks(from: inputs.lines)
        var modelLines: [RecapLine] = []
        if let model {
            for (index, chunk) in chunks.enumerated() {
                progress?(index + 1, max(chunks.count, 1))
                do {
                    let output = try await model.respond(instructions: instructions, prompt: prompt(chunk))
                    Log.coach.debug("recapper: \(output, privacy: .private)")
                    modelLines += parse(output, chunk: chunk)
                } catch {
                    Log.coach.error("recapper chunk failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
        let lines = merge(modelLines: modelLines, ruleLines: rulePromises(lines: inputs.lines))
        return markdown(title: inputs.title, lines: lines, agenda: inputs.agenda, noteItems: inputs.noteItems)
    }

    /// Writes `recap.md` next to the transcript; re-running overwrites it.
    @discardableResult
    static func write(_ recap: String, to folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("recap.md")
        try recap.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
