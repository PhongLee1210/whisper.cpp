import Foundation

// The coach is a short pipeline of small agents. Only Analyst and Rephraser may call
// the language model; Planner and Guard are rules, so the output always stays a
// scaffold (stems with "…" and hints), never a finished answer.
//
//   transcript ─► Listener (CoachContext) ─► Analyst ─► Planner ─┐
//                                        └─► Rephraser ──────────┴─► Guard ─► CoachCard

// MARK: - Analyst

enum Analyst {
    static let instructions = """
    You help a listener in a live meeting get ready to reply in English. \
    You read what the other people said and describe it. \
    You may also read the listener's own meeting note and use it for POINT lines when it fits the talk. \
    You never write the reply and never say what the listener should answer.
    Reply with only these lines:
    QUESTION: <the main question put to the listener, or none>
    SHAPE: <one word: opinion, explain, compare, decide, status, or clarify>
    POINT: <one fact the listener needs to answer, under 14 words>
    OPTION: <one choice the speakers named, with its cost, under 14 words>
    Write 2 to 4 POINT lines, the most needed first. \
    Write one OPTION line per choice named; none if no choices were named. \
    Use only facts the speakers said or the listener's note.
    """

    /// The prompt, optionally with a note excerpt (at most 600 chars) so the
    /// total stays within the on-device model's context.
    static func prompt(_ context: CoachContext, noteExcerpt: String? = nil) -> String {
        var prompt = "What the other people said:\n\(context.promptText)"
        if let noteExcerpt, !noteExcerpt.isEmpty {
            prompt += "\n\nThe listener's meeting note:\n\(noteExcerpt)"
        }
        return prompt
    }

    /// Reads the model's line format. Unknown lines are ignored; a missing or unknown
    /// SHAPE falls back to the rules' guess. Lines whose words are mostly not in
    /// the `sources` (transcript, note) are dropped as made up. A question the rules found verbatim wins over
    /// the model's paraphrase.
    static func parse(_ output: String, fallback: CoachAnalysis, sources: [String]) -> CoachAnalysis {
        var question: String?
        var shape: AnswerShape?
        var points: [String] = []
        var options: [String] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = Guard.stripListMarker(String(raw))
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "QUESTION":
                let lowered = value.lowercased().trimmingCharacters(in: .punctuationCharacters)
                if !value.isEmpty, lowered != "none", lowered != "n/a" { question = Guard.keyPoint(value) }
            case "SHAPE":
                let word = value.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                shape = AnswerShape(rawValue: word)
            case "POINT":
                if let point = Guard.keyPoint(value), Guard.isGrounded(point, sources: sources) { points.append(point) }
            case "OPTION":
                if let option = Guard.keyPoint(value), Guard.isGrounded(option, sources: sources) { options.append(option) }
            default:
                continue
            }
        }
        if let found = question, !Guard.isGrounded(found, sources: sources) { question = nil }
        return CoachAnalysis(
            question: fallback.question ?? question,
            shape: shape ?? fallback.shape,
            keyPoints: points.isEmpty ? fallback.keyPoints : Array(Guard.dedupe(points).prefix(5)),
            options: Array(Guard.dedupe(options).prefix(3))
        )
    }

    // MARK: Rules

    static func rules(_ context: CoachContext) -> CoachAnalysis {
        let sentences = Self.sentences(context.othersText)
        let question = findQuestion(sentences)
        return CoachAnalysis(
            question: question.flatMap(Guard.keyPoint),
            shape: guessShape(question: question, text: context.othersText),
            keyPoints: keyPoints(sentences, excluding: question)
        )
    }

    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if ".?!".contains(character) {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result
    }

    private static let invitePhrases = [
        "what do you think", "any thoughts", "your thoughts", "how do you see", "can you", "could you",
        "would you", "do you", "what's your", "what is your", "how about you",
    ]

    /// Last sentence ending in "?"; otherwise the last one that invites a reply.
    static func findQuestion(_ sentences: [String]) -> String? {
        if let asked = sentences.last(where: { $0.hasSuffix("?") }) { return asked }
        return sentences.last { sentence in
            let lowered = sentence.lowercased()
            return invitePhrases.contains { lowered.contains($0) }
        }
    }

    private static let shapeCues: [(AnswerShape, [String])] = [
        (.compare, ["compare", "versus", "vs", "better", "difference", "which one", "trade-off", "tradeoff", "pros and cons"]),
        (.decide, ["should we", "what should", "decide", "recommend", "next step", "how do we", "go with", "propose", "plan"]),
        (.status, ["status", "update", "progress", "where are we", "going", "timeline", "eta", "on track", "done yet", "finished"]),
        (.explain, ["how does", "why", "explain", "walk us", "what is", "how do you", "what happened"]),
        (.opinion, ["what do you think", "thoughts", "opinion", "feel", "agree", "how do you see", "your take"]),
    ]

    /// Cue phrases score once in the whole talk and twice in the question. Matches
    /// whole words only ("or" must not match inside "for").
    static func guessShape(question: String?, text: String) -> AnswerShape {
        let body = wordPadded(text)
        let asked = wordPadded(question ?? "")
        var best: (AnswerShape, Int) = (.opinion, 0)
        for (shape, cues) in shapeCues {
            let score = cues.reduce(0) { total, cue in
                let needle = " \(cue) "
                return total + (body.contains(needle) ? 1 : 0) + (asked.contains(needle) ? 2 : 0)
            }
            if score > best.1 { best = (shape, score) }
        }
        if best.1 == 0, question == nil, text.split(separator: " ").count < 12 { return .clarify }
        return best.0
    }

    /// " word word " with punctuation dropped, for whole-word phrase matching.
    static func wordPadded(_ text: String) -> String {
        " " + PhraseCatalog.tokenize(text).joined(separator: " ") + " "
    }

    private static let pointCues = [
        "need", "must", "important", "problem", "issue", "goal", "plan", "because", "risk", "deadline",
        "cost", "budget", "customer", "users", "decide", "should", "main", "key", "percent", "%",
    ]

    /// Up to 3 sentences with the most cue words, in the order they were said.
    static func keyPoints(_ sentences: [String], excluding question: String?) -> [String] {
        let candidates = sentences.enumerated().filter {
            $0.element != question && !$0.element.hasSuffix("?") && $0.element.split(separator: " ").count >= 4
        }
        let scored = candidates.map { entry -> (index: Int, score: Int) in
            let lowered = entry.element.lowercased()
            let hits = pointCues.filter { lowered.contains($0) }.count
            return (entry.offset, hits * 10 + min(entry.element.count, 120) / 30)
        }
        let chosen = scored.sorted { $0.score > $1.score }.prefix(3).map(\.index).sorted()
        return chosen.compactMap { Guard.keyPoint(sentences[$0]) }
    }
}

// MARK: - Planner

enum Planner {
    private struct Step {
        let label: String
        let hint: String
        let role: PhraseRole
    }

    private static func steps(_ shape: AnswerShape) -> [Step] {
        switch shape {
        case .opinion:
            [Step(label: "Position", hint: "your view in one line", role: .open),
             Step(label: "Reason", hint: "the main reason behind it", role: .organize),
             Step(label: "Example", hint: "one fact or case that shows it", role: .organize),
             Step(label: "Close", hint: "restate the view, hand back", role: .close)]
        case .explain:
            [Step(label: "Restate", hint: "the question, in your words", role: .restate),
             Step(label: "Main point", hint: "the one thing to know first", role: .open),
             Step(label: "Detail", hint: "how or why, in one step", role: .organize),
             Step(label: "Close", hint: "check it answered them", role: .close)]
        case .compare:
            [Step(label: "Frame", hint: "what you are comparing and on what", role: .open),
             Step(label: "Both sides", hint: "one plus of each option", role: .organize),
             Step(label: "Lean", hint: "which you prefer and why", role: .propose),
             Step(label: "Close", hint: "what would change your mind", role: .close)]
        case .decide:
            [Step(label: "Goal", hint: "what the decision must achieve", role: .restate),
             Step(label: "Proposal", hint: "the option you suggest", role: .propose),
             Step(label: "Trade-off", hint: "the cost or risk, honestly", role: .soften),
             Step(label: "Next step", hint: "who does what, by when", role: .close)]
        case .status:
            [Step(label: "Done", hint: "what is finished", role: .open),
             Step(label: "Next", hint: "what comes next", role: .organize),
             Step(label: "Risk", hint: "any blocker or delay", role: .soften),
             Step(label: "Follow-up", hint: "when they hear from you", role: .close)]
        case .clarify:
            [Step(label: "Restate", hint: "what you heard", role: .restate),
             Step(label: "Ask", hint: "the one part that is unclear", role: .clarify),
             Step(label: "Partial", hint: "what you can say already", role: .soften)]
        }
    }

    /// Outline for `shape`, two stems per step, no stem used twice; cue words in the
    /// others' talk rank the stems.
    static func outline(_ shape: AnswerShape, talk: String) -> [OutlineStep] {
        var used: Set<String> = []
        return steps(shape).map { step in
            let stems = PhraseCatalog.pick(step.role, for: talk, limit: 2, excluding: used).map(\.stem)
            used.formUnion(stems)
            return OutlineStep(label: step.label, hint: step.hint, stems: stems)
        }
    }

    /// Outline for a move. `answer` keeps the v1 shapes; every other move uses
    /// its `Move` steps, and the step that quotes the note item shows the item
    /// text instead of the static hint ("Your risk: cache warm-up time"), so
    /// the card never invents content. Playbook stems lead the first step.
    static func outline(
        move: MoveID,
        item: NoteItem?,
        shape: AnswerShape,
        talk: String,
        playbookStems: [String] = []
    ) -> [OutlineStep] {
        guard move != .answer else { return outline(shape, talk: talk) }
        var used: Set<String> = []
        var result: [OutlineStep] = []
        for (index, step) in Move.of(move).steps.enumerated() {
            var stems: [String]
            if index == 0, !playbookStems.isEmpty {
                let picked = PhraseCatalog.pick(step.role, for: talk, limit: 2, excluding: used.union(playbookStems))
                    .map(\.stem)
                stems = Array(Guard.dedupe(playbookStems + picked).prefix(3))
            } else {
                stems = PhraseCatalog.pick(step.role, for: talk, limit: 2, excluding: used).map(\.stem)
            }
            used.formUnion(stems)
            let hint = step.quotesItem && item != nil ? "your \(item!.kind.noteLabel): \(item!.text)" : step.hint
            result.append(OutlineStep(label: step.label, hint: hint, stems: stems))
        }
        return result
    }
}

// MARK: - Rephraser

enum Rephraser {
    static let instructions = """
    You help a non-native English speaker say their own idea again, more clearly. \
    Give 3 different sentence openings for the idea. \
    Each opening is a clear start of a sentence, at most 8 words, and ends with "…". \
    Leave the rest for the speaker: do not finish the idea and do not add new ideas. \
    Reply with only 3 lines, each starting with "- ".
    Example.
    What they said: so the tests are, they keep failing on CI because of the, I think timeouts
    - The main reason the tests fail is …
    - Put simply, on CI we keep seeing …
    - What I think is happening is …
    """

    static func prompt(_ myLast: String) -> String {
        "What they said:\n\(CoachContext.tail(of: myLast, maxChars: 600))"
    }

    static func parse(_ output: String) -> [String] {
        let stems = output.split(whereSeparator: \.isNewline).compactMap { Guard.stem(String($0), singleSlot: true) }
        return Array(Guard.dedupe(stems).prefix(3))
    }

    /// No model: catalog rephrase stems for the user's own turn, or restate stems for
    /// the others' question when the user has not spoken yet.
    static func rules(_ context: CoachContext) -> (stems: [String], isRestate: Bool) {
        if let myLast = context.myLast {
            return (PhraseCatalog.pick(.rephrase, for: myLast, limit: 3).map(\.stem), false)
        }
        let restate = PhraseCatalog.pick(.restate, for: context.othersText, limit: 2)
        let check = PhraseCatalog.pick(.clarify, for: context.othersText, limit: 1, excluding: Set(restate.map(\.stem)))
        return ((restate + check).map(\.stem), true)
    }
}

// MARK: - Guard

/// Keeps model output a scaffold: short openings with a slot, short key points.
enum Guard {
    static let maxStemWords = 10
    /// Model openings: shorter, so they stay a start and not the answer.
    static let maxOpeningWords = 8
    static let maxPointWords = 16

    static func stripListMarker(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        while let first = text.first, "-*•–".contains(first) {
            text = text.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        if let dot = text.firstIndex(where: { $0 == "." || $0 == ")" }),
           text.distance(from: text.startIndex, to: dot) <= 2,
           text[..<dot].allSatisfy(\.isNumber),
           !text[..<dot].isEmpty {
            text = text[text.index(after: dot)...].trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    /// A sentence opening with an open slot, or nil. Finished sentences (no "…" and
    /// ending in . ! ?) and long lines are rejected; a short opening gets a "…".
    /// `singleSlot`: the only "…" must be at the end (model openings; catalog stems can
    /// have more slots).
    static func stem(_ raw: String, singleSlot: Bool = false) -> String? {
        var text = stripListMarker(raw).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
        text = text.replacingOccurrences(of: "...", with: "…").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let words = text.replacingOccurrences(of: "…", with: " ").split(separator: " ")
        guard words.count >= 2, words.count <= (singleSlot ? maxOpeningWords : maxStemWords) else { return nil }
        if !text.contains("…") {
            if let last = text.last, ".!?".contains(last) { return nil }
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: ",;: ")) + " …"
        }
        if singleSlot {
            let slots = text.filter { $0 == "…" }.count
            guard slots == 1, text.hasSuffix("…") else { return nil }
            let head = text.dropLast().trimmingCharacters(in: CharacterSet(charactersIn: ",;: "))
            text = head + " …"
        }
        return text
    }

    static func keyPoint(_ raw: String) -> String? {
        let text = stripListMarker(raw).trimmingCharacters(in: CharacterSet(charactersIn: "\"“” "))
        let words = text.split(separator: " ")
        guard words.count >= 2 else { return nil }
        if words.count <= maxPointWords { return text }
        return words.prefix(maxPointWords).joined(separator: " ") + " …"
    }

    /// Content-word stopwords, shared with the agenda tracker and selector.
    static let stopwords: Set<String> = [
        "the", "and", "that", "this", "with", "from", "have", "were", "they", "their", "about",
        "will", "would", "could", "should", "what", "when", "which", "there", "been", "into", "than",
        "more", "some", "very", "also", "just", "your", "ours", "them", "then", "does",
    ]

    /// At least 60 % of the line's content words (4+ letters, not stopwords) appear in
    /// `source`, compared on their first 5 letters so "doubled" matches "double".
    static func isGrounded(_ line: String, in source: String) -> Bool {
        func key(_ word: String) -> String { String(word.prefix(5)) }
        let content = PhraseCatalog.tokenize(line).filter { $0.count >= 4 && !stopwords.contains($0) }
        guard !content.isEmpty else { return true }
        let known = Set(PhraseCatalog.tokenize(source).map(key))
        let hits = content.filter { known.contains(key($0)) }.count
        return Double(hits) / Double(content.count) >= 0.6
    }

    /// Content words of `text`: tokens of 4+ letters that are not stopwords.
    static func contentWords(_ text: String) -> [String] {
        PhraseCatalog.tokenize(text).filter { $0.count >= 4 && !stopwords.contains($0) }
    }

    /// Grounding against several sources (transcript, note): the line must be
    /// grounded in one of them.
    static func isGrounded(_ line: String, sources: [String]) -> Bool {
        sources.contains { isGrounded(line, in: $0) }
    }

    static func dedupe(_ lines: [String]) -> [String] {
        var seen: Set<String> = []
        return lines.filter { seen.insert($0.lowercased()).inserted }
    }
}

// MARK: - Pipeline

protocol CoachModel: Sendable {
    func respond(instructions: String, prompt: String) async throws -> String
}

enum CoachPipeline {
    /// Rules only: instant, works without Apple Intelligence.
        /// Note context for one card build: the parsed note, the items that are
    /// still open (not raised, risks first), and up to 3 items for the card's
    /// strip with their auto-mark state.
    struct NoteInput: Sendable, Equatable {
        let parsed: ParsedNote
        let openItems: [NoteItem]
        let stripItems: [CardNoteItem]
    }

    /// The note as the model reads it: the chosen item first, then the other
    /// open items. Capped so the 4k context keeps room for the transcript.
    static let noteExcerptLimit = 600

    static func noteExcerpt(item: NoteItem?, openItems: [NoteItem]) -> String? {
        var lines: [String] = []
        if let item {
            lines.append("\(item.kind.noteLabel): \(item.text)")
        }
        for open in openItems where open.id != item?.id {
            lines.append("\(open.kind.noteLabel): \(open.text)")
        }
        guard !lines.isEmpty else { return nil }
        var text = lines.joined(separator: "\n")
        if text.count > noteExcerptLimit {
            var kept: [String] = []
            var used = 0
            for line in lines {
                if used + line.count + 1 > noteExcerptLimit { break }
                kept.append(line)
                used += line.count + 1
            }
            text = kept.isEmpty ? String(lines[0].prefix(noteExcerptLimit)) : kept.joined(separator: "\n")
        }
        return text
    }

    /// Rules only: instant, works without Apple Intelligence.
    static func rulesCard(
        _ context: CoachContext,
        note: NoteInput,
        playbook: Playbook,
        move: MoveID,
        suggested: MoveSelector.Suggestion
    ) -> CoachCard {
        let analysis = Analyst.rules(context)
        let rephrase = Rephraser.rules(context)
        let item = MoveSelector.item(for: move, in: note.openItems, suggested: suggested)
        return finalize(CoachCard(
            analysis: analysis,
            outline: Planner.outline(
                move: move,
                item: item,
                shape: analysis.shape,
                talk: context.othersText,
                playbookStems: playbook.stems[move] ?? []
            ),
            rephrase: rephrase.stems,
            rephraseIsRestate: rephrase.isRestate,
            coveredSeconds: context.coveredSeconds,
            source: .rules,
            moves: playbook.moves,
            move: move,
            suggested: suggested.move,
            item: item,
            openItems: note.stripItems
        ))
    }

    /// Drops rephrase stems the outline already shows.
    static func finalize(_ card: CoachCard) -> CoachCard {
        var card = card
        let shown = Set(card.outline.flatMap(\.stems))
        card.rephrase.removeAll { shown.contains($0) }
        return card
    }

    /// Rules card refined by the model. A model error keeps the rules' part.
        /// Rules card refined by the model. A model error keeps the rules' part.
    static func modelCard(
        _ context: CoachContext,
        note: NoteInput,
        playbook: Playbook,
        move: MoveID,
        suggested: MoveSelector.Suggestion,
        model: CoachModel
    ) async -> CoachCard {
        var card = rulesCard(context, note: note, playbook: playbook, move: move, suggested: suggested)
        let excerpt = noteExcerpt(item: card.item, openItems: note.openItems)
        let sources = [context.othersText, excerpt ?? ""]
        do {
            let output = try await model.respond(
                instructions: Analyst.instructions,
                prompt: Analyst.prompt(context, noteExcerpt: excerpt)
            )
            Log.coach.debug("analyst: \(output, privacy: .private)")
            card.analysis = Analyst.parse(output, fallback: card.analysis, sources: sources)
            card.outline = Planner.outline(
                move: move,
                item: card.item,
                shape: card.analysis.shape,
                talk: context.othersText,
                playbookStems: playbook.stems[move] ?? []
            )
            card.rephrase = Rephraser.rules(context).stems
            card.source = .onDevice
        } catch {
            Log.coach.error("analyst failed: \(String(describing: error), privacy: .public)")
            return finalize(card)
        }
        if let myLast = context.myLast {
            do {
                let output = try await model.respond(instructions: Rephraser.instructions, prompt: Rephraser.prompt(myLast))
                let stems = Rephraser.parse(output)
                if !stems.isEmpty {
                    card.rephrase = stems
                    card.rephraseIsRestate = false
                }
            } catch {
                Log.coach.error("rephraser failed: \(String(describing: error), privacy: .public)")
            }
        }
        return finalize(card)
    }
}
